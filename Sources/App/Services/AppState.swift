import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
final class AppState: ObservableObject {
    @Published var plugins: [PluginItem] = []
    @Published var presets: [PresetItem] = []
    @Published var preferences: UserPreferences
    @Published var isBootstrapping = false
    @Published var bootstrapMessage: String?
    @Published var lastImportError: String?
    @Published var selectedPluginIDs: Set<String> = []
    @Published var pluginSearch = ""
    @Published var pluginFilter: PluginFilter = .all

    enum PluginFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case selfContained = "可直注"
        case risky = "依赖风险"
        case builtin = "内置"
        var id: String { rawValue }
    }

    private let pluginIndexURL = AppPaths.pluginIndex
    private let presetIndexURL = AppPaths.presets.appendingPathComponent("index.json")
    private let defaultsKey = "WhaleCompat.UserPreferences.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let value = try? JSONCodec.decode(UserPreferences.self, from: data) {
            preferences = value
        } else {
            preferences = UserPreferences.standard(forHostOS: UIDevice.current.systemVersion)
        }
    }

    func bootstrap() {
        guard !isBootstrapping else { return }
        isBootstrapping = true
        Task {
            loadPersistedPlugins()
            loadPresets()
            await scanBuiltinPlugins()
            isBootstrapping = false
        }
    }

    func savePreferences() {
        if let data = try? JSONCodec.encode(preferences) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
        UserDefaults.standard.set(preferences.preferDirectInstall, forKey: "WhaleCompat.preferDirectInstall")
    }

    // MARK: - Built-in plugins

    private func scanBuiltinPlugins() async {
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("BuiltinPlugins"),
            Bundle.main.resourceURL?.appendingPathComponent("BuiltinPlugins")
        ].compactMap { $0 }

        for directory in candidates {
            guard FileManager.default.fileExists(atPath: directory.path) else { continue }
            guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
                guard values?.isDirectory == false else { continue }
                let ext = url.pathExtension.lowercased()
                guard ["dylib", "framework", "deb", "zip"].contains(ext) else { continue }
                do {
                    try await importPlugin(from: url, isBuiltin: true, copySource: false)
                } catch {
                    await MainActor.run {
                        bootstrapMessage = "内置插件 \(url.lastPathComponent) 初始化失败：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    // MARK: - Plugin import

    @discardableResult
    func importPlugin(from source: URL, isBuiltin: Bool = false, copySource: Bool = true) async throws -> PluginItem {
        let staging = AppPaths.temp.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        AppPaths.ensure(staging)
        let workingURL: URL
        if copySource {
            workingURL = try FileSecurity.copyImportedItem(from: source, into: staging)
        } else {
            workingURL = source
        }

        let ext = workingURL.pathExtension.lowercased()
        if ext == "deb" {
            return try await importDebPlugin(workingURL, isBuiltin: isBuiltin, staging: staging)
        }
        if ext == "zip" {
            if let package = try importOpenPluginPackage(workingURL, isBuiltin: isBuiltin) {
                return package
            }
        }
        return try await importSinglePlugin(workingURL, isBuiltin: isBuiltin)
    }

    private func importDebPlugin(_ debURL: URL, isBuiltin: Bool, staging: URL) async throws -> PluginItem {
        let extractDir = staging.appendingPathComponent("extracted", isDirectory: true)
        AppPaths.ensure(extractDir)
        let result = WhaleCoreJSON.stringDictionary(WhaleCore.extractDebPlugin(debURL.path, toDirectory: extractDir.path))
        guard (result["ok"] as? Bool) == true else {
            throw WhaleError((result["error"] as? String) ?? "deb 解包失败，未找到可注入的 dylib/framework。")
        }
        let items = (result["items"] as? [Any]) ?? []
        let paths = items.compactMap { item -> String? in
            if let path = item as? String { return path }
            if let dict = item as? [String: Any] {
                return dict["path"] as? String ?? dict["filePath"] as? String ?? dict["pluginPath"] as? String
            }
            return nil
        }
        guard let first = paths.first else {
            throw WhaleError("deb 中没有提取出插件二进制。")
        }
        let itemURL = URL(fileURLWithPath: first)
        return try await importSinglePlugin(itemURL, isBuiltin: isBuiltin, sourceAlreadyCopied: true)
    }

    private func importOpenPluginPackage(_ zipURL: URL, isBuiltin: Bool) throws -> PluginItem? {
        let outDir = AppPaths.pluginLibrary.appendingPathComponent("packages-\(UUID().uuidString)", isDirectory: true)
        AppPaths.ensure(outDir)
        let result = WhaleCoreJSON.stringDictionary(WhaleCore.importPluginPackage(zipURL.path, toDirectory: outDir.path))
        guard (result["ok"] as? Bool) == true else { return nil }
        let pluginDir = (result["pluginDir"] as? String).map { URL(fileURLWithPath: $0) } ?? outDir
        guard let binary = findFirstPluginBinary(in: pluginDir) else { return nil }
        let item = try inspectAndStore(binary, isBuiltin: isBuiltin)
        return item
    }

    private func importSinglePlugin(_ url: URL, isBuiltin: Bool, sourceAlreadyCopied: Bool = false) async throws -> PluginItem {
        let probe = WhaleCoreJSON.stringDictionary(WhaleCore.inspectPlugin(url.path))
        guard (probe["ok"] as? Bool) == true else {
            throw WhaleError((probe["error"] as? String) ?? "插件检查失败：\(url.lastPathComponent)")
        }
        let sha = (probe["sha256"] as? String) ?? FileSecurity.sha256(of: url)
        if let existing = plugins.first(where: { $0.sha256 == sha }) {
            var updated = existing
            updated.isBuiltin = updated.isBuiltin || isBuiltin
            if !updated.filePath.isEmpty && !FileManager.default.fileExists(atPath: updated.filePath) {
                updated.filePath = url.path
            }
            replace(updated)
            return updated
        }

        let entityDir = AppPaths.pluginLibrary.appendingPathComponent("entities/\(String(sha.prefix(16)))", isDirectory: true)
        AppPaths.ensure(entityDir)
        let destination = entityDir.appendingPathComponent(url.lastPathComponent)
        if sourceAlreadyCopied {
            if !FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.copyItem(at: url, to: destination)
            }
        } else {
            try FileSecurity.copySecurityScopedURL(url, to: destination)
        }

        let storedProbe = WhaleCoreJSON.stringDictionary(WhaleCore.inspectPlugin(destination.path))
        let item = PluginItem(
            fromPluginProbeDict: storedProbe.isEmpty ? probe : storedProbe,
            filePath: destination.path,
            id: UUID().uuidString
        )
        var mutable = item
        mutable.isBuiltin = isBuiltin
        if mutable.name.isEmpty { mutable.name = destination.deletingPathExtension().lastPathComponent }
        plugins.append(mutable)
        persistPlugins()
        return mutable
    }

    private func inspectAndStore(_ url: URL, isBuiltin: Bool) throws -> PluginItem {
        let probe = WhaleCoreJSON.stringDictionary(WhaleCore.inspectPlugin(url.path))
        guard (probe["ok"] as? Bool) == true else { throw WhaleError("插件检查失败：\(url.lastPathComponent)") }
        let sha = (probe["sha256"] as? String) ?? FileSecurity.sha256(of: url)
        let entityDir = AppPaths.pluginLibrary.appendingPathComponent("entities/\(String(sha.prefix(16)))", isDirectory: true)
        AppPaths.ensure(entityDir)
        let destination = entityDir.appendingPathComponent(url.lastPathComponent)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.copyItem(at: url, to: destination)
        }
        let item = PluginItem(fromPluginProbeDict: probe, filePath: destination.path, id: UUID().uuidString)
        var mutable = item
        mutable.isBuiltin = isBuiltin
        plugins.append(mutable)
        persistPlugins()
        return mutable
    }

    private func findFirstPluginBinary(in directory: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey]) else { return nil }
        var candidates: [URL] = []
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            if ["dylib", "framework"].contains(ext) || url.lastPathComponent.hasSuffix(".framework") {
                candidates.append(url)
            }
        }
        return candidates.sorted { $0.path.count < $1.path.count }.first
    }

    func removePlugin(_ id: String) {
        guard let index = plugins.firstIndex(where: { $0.id == id }) else { return }
        let item = plugins[index]
        if !item.isBuiltin, FileManager.default.fileExists(atPath: item.filePath) {
            try? FileManager.default.removeItem(atPath: item.filePath)
        }
        plugins.remove(at: index)
        selectedPluginIDs.remove(id)
        persistPlugins()
    }

    func updateNotes(_ id: String, notes: String) {
        guard let index = plugins.firstIndex(where: { $0.id == id }) else { return }
        plugins[index].notes = notes
        persistPlugins()
    }

    func replace(_ item: PluginItem) {
        if let index = plugins.firstIndex(where: { $0.id == item.id }) {
            plugins[index] = item
        } else {
            plugins.append(item)
        }
        persistPlugins()
    }

    var filteredPlugins: [PluginItem] {
        plugins.filter { item in
            let matchesSearch = pluginSearch.isEmpty ||
                item.name.localizedCaseInsensitiveContains(pluginSearch) ||
                item.sha256.localizedCaseInsensitiveContains(pluginSearch) ||
                item.behaviorTags.contains { $0.localizedCaseInsensitiveContains(pluginSearch) }
            guard matchesSearch else { return false }
            switch pluginFilter {
            case .all: return true
            case .selfContained: return !item.requiresJailbreak && !item.usesSubstrate && !item.usesElleKit
            case .risky: return item.requiresJailbreak || item.usesSubstrate || item.usesElleKit
            case .builtin: return item.isBuiltin
            }
        }
    }

    func conflicts(for item: PluginItem) -> [PluginConflict] {
        var result: [PluginConflict] = []
        for other in plugins where other.id != item.id {
            let commonMethods = Set(item.methodTargets).intersection(other.methodTargets)
            for method in commonMethods.prefix(4) {
                result.append(PluginConflict(
                    pluginA: item.name,
                    pluginB: other.name,
                    method: method,
                    explanation: "两个插件都可能替换 \(method)，加载顺序会影响最终行为；建议只保留一个实现，或把更精确的兼容层放在更高优先级。"
                ))
            }
            let commonTags = Set(item.behaviorTags).intersection(other.behaviorTags)
            for tag in commonTags where tag == "versionSimulation" || tag == "hoverStyle" {
                result.append(PluginConflict(
                    pluginA: item.name,
                    pluginB: other.name,
                    method: humanReadableBehavior(tag),
                    explanation: "两个插件都声明了相同的兼容能力，可能重复 hook。小鲸已在推荐计划中保留顺序与强加载策略，若闪退可先移除其中一个。"
                ))
            }
        }
        return result
    }

    // MARK: - Persistence

    private func loadPersistedPlugins() {
        guard let data = try? Data(contentsOf: pluginIndexURL),
              let decoded = try? JSONCodec.decode([PluginItem].self, from: data) else { return }
        plugins = decoded
    }

    private func persistPlugins() {
        try? JSONCodec.write(plugins, to: pluginIndexURL)
    }

    // MARK: - Presets

    func savePreset(_ preset: PresetItem) {
        if let index = presets.firstIndex(where: { $0.id == preset.id }) {
            presets[index] = preset
        } else {
            presets.insert(preset, at: 0)
        }
        persistPresets()
    }

    func deletePreset(_ id: String) {
        presets.removeAll { $0.id == id }
        persistPresets()
    }

    private func persistPresets() {
        try? JSONCodec.write(presets, to: presetIndexURL)
    }

    private func loadPresets() {
        guard let data = try? Data(contentsOf: presetIndexURL),
              let decoded = try? JSONCodec.decode([PresetItem].self, from: data) else { return }
        presets = decoded
    }

    func exportPreset(_ preset: PresetItem) throws -> URL {
        let exportDir = AppPaths.temp.appendingPathComponent("preset-\(preset.id)", isDirectory: true)
        AppPaths.ensure(exportDir)
        let configURL = exportDir.appendingPathComponent("\(preset.name).whalepreset.json")
        try JSONCodec.write(preset, to: configURL)

        var manifest: [String: Any] = [
            "schemaVersion": 1,
            "id": preset.id,
            "name": preset.name,
            "version": "1.0.0",
            "author": "WhaleCompat",
            "license": "GPL-3.0",
            "preset": preset
        ]
        var items: [[String: Any]] = []
        for (index, pluginID) in preset.order.enumerated() {
            guard let plugin = plugins.first(where: { $0.id == pluginID }) else { continue }
            let relative = "plugins/\(String(plugin.sha256.prefix(16)))/\((plugin.filePath as NSString).lastPathComponent)"
            let entityURL = URL(fileURLWithPath: plugin.filePath)
            if FileManager.default.fileExists(atPath: entityURL.path) {
                let destination = exportDir.appendingPathComponent(relative)
                AppPaths.ensure(destination.deletingLastPathComponent())
                if !FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.copyItem(at: entityURL, to: destination)
                }
            }
            items.append([
                "path": relative,
                "kind": plugin.kind,
                "targets": preset.targets[pluginID] ?? ["main"],
                "weak": preset.weakIDs.contains(pluginID),
                "order": index,
                "behaviorTags": plugin.behaviorTags
            ])
        }
        manifest["items"] = items
        let manifestData = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes])
        try manifestData.write(to: exportDir.appendingPathComponent("plugin.json"), options: .atomic)

        let zipURL = AppPaths.uniqueURL(in: AppPaths.documents, named: "\(preset.name).whalepreset.zip")
        try SimpleZip.archive(directory: exportDir, to: zipURL)
        return zipURL
    }

    func importPresetConfig(from url: URL) throws -> PresetItem {
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let preset = try JSONCodec.decode(PresetItem.self, from: data)
        savePreset(preset)
        return preset
    }
}
