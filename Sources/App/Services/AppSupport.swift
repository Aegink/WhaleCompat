import Foundation
import SwiftUI
import UIKit

enum AppPaths {
    static let fileManager = FileManager.default

    static var documents: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var applicationSupport: URL {
        let url = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        ensure(url)
        return url
    }

    static var pluginLibrary: URL {
        let url = documents.appendingPathComponent("PluginLibrary", isDirectory: true)
        ensure(url)
        return url
    }

    static var pluginIndex: URL { pluginLibrary.appendingPathComponent("index.json") }

    static var engines: URL {
        let url = applicationSupport.appendingPathComponent("Engines", isDirectory: true)
        ensure(url)
        return url
    }

    static var workspaces: URL {
        let url = applicationSupport.appendingPathComponent("Workspaces", isDirectory: true)
        ensure(url)
        return url
    }

    static var archives: URL {
        let url = applicationSupport.appendingPathComponent("Archive", isDirectory: true)
        ensure(url)
        return url
    }

    static var history: URL {
        let url = applicationSupport.appendingPathComponent("History", isDirectory: true)
        ensure(url)
        return url
    }

    static var temp: URL {
        let url = applicationSupport.appendingPathComponent("Temp", isDirectory: true)
        ensure(url)
        return url
    }

    static var logs: URL {
        let url = applicationSupport.appendingPathComponent("Logs", isDirectory: true)
        ensure(url)
        return url
    }

    static var presets: URL {
        let url = documents.appendingPathComponent("Presets", isDirectory: true)
        ensure(url)
        return url
    }

    static func ensure(_ url: URL) {
        try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
    }

    static func clearTemp() {
        let contents = (try? FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)) ?? []
        for url in contents {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func workspace(_ id: String) -> URL {
        let url = workspaces.appendingPathComponent(id, isDirectory: true)
        ensure(url)
        return url
    }

    static func workspaceJSON(_ id: String) -> URL {
        workspace(id).appendingPathComponent("workspace.json")
    }

    static func taskLog(_ taskID: String) -> URL {
        logs.appendingPathComponent("\(taskID).log")
    }

    static func uniqueURL(in directory: URL, named name: String) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = directory.appendingPathComponent(name)
        var index = 1
        while fileManager.fileExists(atPath: candidate.path) {
            let suffix = ext.isEmpty ? " (\(index))" : " (\(index)).\(ext)"
            candidate = directory.appendingPathComponent(base + suffix)
            index += 1
        }
        return candidate
    }
}

enum Formatters {
    static let date: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static let shortDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: value)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return String(format: "%.0f 秒", seconds) }
        let minutes = Int(seconds / 60)
        let rest = Int(seconds.truncatingRemainder(dividingBy: 60))
        if minutes < 60 { return "\(minutes) 分 \(rest) 秒" }
        let hours = minutes / 60
        return "\(hours) 时 \(minutes % 60) 分"
    }

    static func shaPrefix(_ sha: String?, length: Int = 12) -> String {
        guard let sha, sha.count > length else { return sha ?? "未知" }
        return String(sha.prefix(length))
    }
}

struct WhaleError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }
}

enum JSONCodec {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try encode(value)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).tmp")
        try data.write(to: temporary, options: .atomic)
        try FileManager.default.replaceItemAt(url, withItemAt: temporary)
    }
}

enum WhaleCoreJSON {
    /// CoreBridge 的 Objective-C 字典未标注泛型，Swift 可能导入为
    /// `[AnyHashable: Any]`；Engine 模型初始化要求 `[String: Any]`。
    static func stringDictionary(_ value: Any) -> [String: Any] {
        if let typed = value as? [String: Any] {
            return typed
        }
        guard let nsDictionary = value as? NSDictionary else { return [:] }
        var result: [String: Any] = [:]
        for (key, value) in nsDictionary {
            if let stringKey = key as? String {
                result[stringKey] = value
            }
        }
        return result
    }
}

enum FileSecurity {
    static func copyImportedItem(from source: URL, into directory: URL, preferredName: String? = nil) throws -> URL {
        let didStart = source.startAccessingSecurityScopedResource()
        defer { if didStart { source.stopAccessingSecurityScopedResource() } }

        AppPaths.ensure(directory)
        let name = preferredName ?? source.lastPathComponent
        let destination = AppPaths.uniqueURL(in: directory, named: name)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    static func copySecurityScopedURL(_ source: URL, to destination: URL) throws {
        let didStart = source.startAccessingSecurityScopedResource()
        defer { if didStart { source.stopAccessingSecurityScopedResource() } }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    static func sha256(of url: URL) -> String {
        let core = type(of: WhaleCore)
        return core.sha256(ofFile: url.path)
    }

    static func availableBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let capacity = values?.volumeAvailableCapacityForImportantUsage else { return nil }
        return (capacity as NSNumber).int64Value
    }
}

extension UserPreferences {
    /// 契约只说明“目标 minOS 覆盖”，未冻结 Swift 属性名。UI 层同时兼容两个常见命名，
    /// 并通过 Codable 往返写入，避免修改 Engine 独占文件。
    var whaleTargetMinOS: String? {
        get {
            guard let data = try? JSONCodec.encoder.encode(self),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            for key in ["targetMinOSOverride", "targetMinOS", "targetMinimumOSVersion"] {
                if let value = dict[key] as? String, !value.isEmpty { return value }
            }
            return nil
        }
        set {
            guard let data = try? JSONCodec.encoder.encode(self),
                  var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            for key in ["targetMinOSOverride", "targetMinOS", "targetMinimumOSVersion"] {
                dict[key] = newValue
            }
            guard let updatedData = try? JSONSerialization.data(withJSONObject: dict),
                  let decoded = try? JSONCodec.decoder.decode(Self.self, from: updatedData) else { return }
            self = decoded
        }
    }
}

extension Color {
    static let whalePrimary = Color(red: 0.122, green: 0.478, blue: 0.549)
    static let whalePrimaryDark = Color(red: 0.078, green: 0.275, blue: 0.333)
    static let whaleMint = Color(red: 0.72, green: 0.91, blue: 0.94)
    static let whaleWarn = Color(red: 0.86, green: 0.55, blue: 0.16)
    static let whaleRisk = Color(red: 0.78, green: 0.23, blue: 0.20)
    static let whaleGood = Color(red: 0.20, green: 0.58, blue: 0.36)
    static let whaleBackground = Color(.systemGroupedBackground)
}

struct WhaleCard<Content: View>: View {
    let title: String?
    let systemImage: String?
    let content: Content

    init(title: String? = nil, systemImage: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 8) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .foregroundColor(.whalePrimary)
                    }
                    Text(title)
                        .font(.headline)
                    Spacer()
                }
            }
            content
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(18)
    }
}

struct StatusPill: View {
    let text: String
    let color: Color
    let icon: String?

    init(_ text: String, color: Color = .whalePrimary, icon: String? = nil) {
        self.text = text
        self.color = color
        self.icon = icon
    }

    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.caption2) }
            Text(text).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(color.opacity(0.13))
        .foregroundColor(color)
        .cornerRadius(999)
    }
}

struct PrimaryButton: View {
    let title: String
    let systemImage: String?
    let action: () -> Void
    var enabled: Bool = true

    init(_ title: String, systemImage: String? = nil, enabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack {
                if let systemImage { Image(systemName: systemImage) }
                Text(title).font(.headline.weight(.bold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(enabled ? Color.whalePrimary : Color.gray.opacity(0.35))
            .foregroundColor(.white)
            .cornerRadius(14)
        }
        .disabled(!enabled)
    }
}

struct SecondaryButton: View {
    let title: String
    let systemImage: String?
    let action: () -> Void
    var enabled: Bool = true

    init(_ title: String, systemImage: String? = nil, enabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack {
                if let systemImage { Image(systemName: systemImage) }
                Text(title).font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(Color.whalePrimary.opacity(0.10))
            .foregroundColor(.whalePrimaryDark)
            .cornerRadius(12)
        }
        .disabled(!enabled)
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 42))
                .foregroundColor(.whalePrimary.opacity(0.55))
            Text(title).font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}

struct LabeledRow: View {
    let title: String
    let value: String
    var copyable: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .frame(width: 86, alignment: .leading)
            Text(value)
                .font(.subheadline)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if copyable {
                Button {
                    UIPasteboard.general.string = value
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                }
            }
        }
    }
}

func humanReadableFeature(_ key: String) -> String {
    switch key {
    case "observation": return "Observation 新观察框架"
    case "synchronization": return "Synchronization 同步框架"
    case "concurrency": return "并发与 Swift Concurrency"
    case "swiftui": return "SwiftUI 新 API"
    case "storeKit": return "StoreKit 交易能力"
    case "eventKit": return "EventKit 日历提醒"
    case "appIntents": return "App Intents 快捷指令"
    case "activityKit": return "ActivityKit 实时活动"
    case "hoverStyle": return "hoverStyle 悬停效果"
    case "liquidGlass": return "Liquid Glass 新界面材质"
    default: return key
    }
}

func humanReadableBehavior(_ tag: String) -> String {
    switch tag {
    case "versionSimulation": return "系统版本模拟"
    case "hoverStyle": return "悬停效果兼容"
    case "eventKit": return "日历/提醒事项兼容"
    case "swiftCompat": return "Swift 运行时兼容"
    case "storeKit": return "内购相关兼容"
    case "networking": return "网络栈兼容"
    case "filesystem": return "文件系统兼容"
    case "jailbreakDependency": return "依赖越狱运行时"
    default: return tag
    }
}
