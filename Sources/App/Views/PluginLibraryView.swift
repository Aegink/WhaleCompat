import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct PluginLibraryView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var store: WorkspaceStore
    @State private var showingImporter = false
    @State private var showingPresetImporter = false
    @State private var showingNewPreset = false
    @State private var selectedPlugin: PluginItem?
    @State private var selectedPreset: PresetItem?
    @State private var importError: String?
    @State private var showingError = false
    @State private var presetName = ""
    @State private var selectedWorkspaceForPreset: String?

    var body: some View {
        NavigationView {
            ZStack {
                Color.whaleBackground.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        importCard
                        whaleSimCard
                        filterBar
                        pluginList
                        presetSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 30)
                }
            }
            .navigationTitle("插件库")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $appState.pluginSearch, prompt: "搜索插件、SHA 或能力标签")
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.data, .archive, UTType(filenameExtension: "deb") ?? .data, UTType(filenameExtension: "dylib") ?? .data, UTType(filenameExtension: "framework") ?? .data],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    Task { await importURLs(urls) }
                }
            }
            .fileImporter(
                isPresented: $showingPresetImporter,
                allowedContentTypes: [.json, .archive],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    do { _ = try appState.importPresetConfig(from: url) }
                    catch { importError = error.localizedDescription; showingError = true }
                }
            }
            .sheet(item: $selectedPlugin) { plugin in
                PluginDetailSheet(plugin: plugin)
            }
            .sheet(item: $selectedPreset) { preset in
                PresetDetailSheet(preset: preset)
            }
            .sheet(isPresented: $showingNewPreset) {
                NewPresetSheet(name: $presetName) {
                    let preset = PresetItem(
                        name: presetName.isEmpty ? "新组合 \(Date().formatted(date: .abbreviated, time: .shortened))" : presetName,
                        pluginIDs: appState.plugins.map(\.id),
                        order: appState.plugins.map(\.id),
                        targets: Dictionary(uniqueKeysWithValues: appState.plugins.map { ($0.id, ["main"]) })
                    )
                    appState.savePreset(preset)
                    presetName = ""
                    showingNewPreset = false
                }
            }
            .alert("导入失败", isPresented: $showingError) {
                Button("知道了", role: .cancel) {}
            } message: { Text(importError ?? "") }
        }
    }

    private var importCard: some View {
        WhaleCard {
            VStack(spacing: 10) {
                Button { showingImporter = true } label: {
                    Label("导入插件文件（可多选）", systemImage: "plus.circle.fill")
                        .frame(maxWidth: .infinity).padding(13)
                        .background(Color.whalePrimary).foregroundColor(.white).cornerRadius(14)
                }
                HStack(spacing: 10) {
                    SecondaryButton("新建预设", systemImage: "bookmark.plus") { showingNewPreset = true }
                    SecondaryButton("导入预设", systemImage: "square.and.arrow.down") { showingPresetImporter = true }
                }
                Text("deb 会在沙盒内解包，不会执行其中的维护脚本；开放插件包会按 plugin.json 安全解压并校验。")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private var whaleSimCard: some View {
        WhaleCard(title: "WhaleSim 版本模拟器", systemImage: "fish") {
            VStack(alignment: .leading, spacing: 7) {
                Text("小鲸自研、开源、无越狱依赖的版本模拟插件。")
                    .font(.subheadline.weight(.semibold))
                Text("它只修改 App 能看到的系统版本号、Build、机型等信息，不能替代缺失的系统框架。遇到 Observation、Synchronization、EventKit 等真实框架缺口时，通常需要与 Encore 兼容引擎或其他兼容库搭配。")
                    .font(.caption).foregroundColor(.secondary)
                if let whale = appState.plugins.first(where: { $0.isBuiltin || $0.name.localizedCaseInsensitiveContains("WhaleSim") }) {
                    Button("查看 WhaleSim 详情") { selectedPlugin = whale }
                        .font(.caption.bold()).foregroundColor(.whalePrimary)
                } else {
                    Text("首次启动会从 App Bundle 的 BuiltinPlugins 目录自动注册。")
                        .font(.caption2).foregroundColor(.whaleWarn)
                }
            }
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(AppState.PluginFilter.allCases) { filter in
                    Button { appState.pluginFilter = filter } label: {
                        Text(filter.rawValue)
                            .font(.caption.bold())
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(appState.pluginFilter == filter ? Color.whalePrimary : Color(.secondarySystemGroupedBackground))
                            .foregroundColor(appState.pluginFilter == filter ? .white : .secondary)
                            .cornerRadius(999)
                    }
                }
            }
        }
    }

    private var pluginList: some View {
        VStack(spacing: 10) {
            if appState.filteredPlugins.isEmpty {
                WhaleCard {
                    EmptyState(icon: "shippingbox", title: "插件库为空", message: "导入自包含插件、deb 或开放插件包。依赖 Substrate/ElleKit 的插件会被明确标红。")
                }
            } else {
                ForEach(appState.filteredPlugins) { plugin in
                    Button { selectedPlugin = plugin } label: {
                        PluginRow(plugin: plugin)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("组合预设").font(.headline)
            if appState.presets.isEmpty {
                WhaleCard {
                    Text("保存常用插件组合、注入目标和模式；导出的 zip 会包含插件实体与标准 plugin.json。")
                        .font(.caption).foregroundColor(.secondary)
                }
            } else {
                ForEach(appState.presets) { preset in
                    Button { selectedPreset = preset } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(preset.name).font(.subheadline.weight(.bold))
                                Text("\(preset.pluginIDs.count) 个插件 · \(preset.mode)")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                        }
                        .padding(14).background(Color(.secondarySystemGroupedBackground)).cornerRadius(16)
                    }
                }
            }
        }
    }

    private func importURLs(_ urls: [URL]) async {
        for url in urls {
            do {
                _ = try await appState.importPlugin(from: url)
            } catch {
                importError = error.localizedDescription
                showingError = true
            }
        }
    }
}

struct PluginRow: View {
    let plugin: PluginItem

    var risk: Bool { plugin.requiresJailbreak || plugin.usesSubstrate || plugin.usesElleKit }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13).fill((risk ? Color.whaleRisk : Color.whaleGood).opacity(0.13)).frame(width: 48, height: 48)
                Image(systemName: plugin.isBuiltin ? "fish" : "puzzlepiece.extension")
                    .foregroundColor(risk ? .whaleRisk : .whaleGood)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(plugin.name).font(.subheadline.weight(.bold)).lineLimit(1)
                    if plugin.isBuiltin { StatusPill("内置", color: .whalePrimary) }
                }
                Text("\(plugin.kind) · \(Formatters.bytes(plugin.sizeBytes)) · minOS \(plugin.minOS)")
                    .font(.caption2).foregroundColor(.secondary)
                HStack(spacing: 6) {
                    if risk {
                        StatusPill("依赖越狱运行时", color: .whaleRisk, icon: "exclamationmark.triangle")
                    } else {
                        StatusPill("自包含·可直注", color: .whaleGood, icon: "checkmark.shield")
                    }
                    Text(Formatters.shaPrefix(plugin.sha256, length: 10))
                        .font(.caption2).foregroundColor(.secondary)
                }
            }
            Spacer()
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(16)
    }
}

struct PluginDetailSheet: View {
    let plugin: PluginItem
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var notes: String
    @State private var defaultTargets: [String]
    @State private var showingDelete = false

    init(plugin: PluginItem) {
        self.plugin = plugin
        _notes = State(initialValue: plugin.notes)
        _defaultTargets = State(initialValue: PluginTargetDefaults.targets(for: plugin.id))
    }

    var conflicts: [PluginConflict] { appState.conflicts(for: plugin) }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    WhaleCard {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(plugin.name).font(.title3.bold())
                                Text(plugin.kind.uppercased()).font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            if plugin.isBuiltin { StatusPill("内置", color: .whalePrimary) }
                        }
                        LabeledRow(title: "SHA-256", value: plugin.sha256, copyable: true)
                        LabeledRow(title: "大小", value: Formatters.bytes(plugin.sizeBytes))
                        LabeledRow(title: "架构", value: plugin.archs.joined(separator: ", "))
                        LabeledRow(title: "minOS", value: plugin.minOS)
                        LabeledRow(title: "路径", value: plugin.filePath, copyable: true)
                    }

                    WhaleCard(title: "运行时依赖", systemImage: "link") {
                        if plugin.linkedLibs.isEmpty {
                            Text("未检测到额外动态库依赖。").font(.caption).foregroundColor(.secondary)
                        } else {
                            ForEach(plugin.linkedLibs, id: \.self) { lib in
                                Text(lib).font(.system(.caption, design: .monospaced))
                            }
                        }
                        HStack {
                            if plugin.usesSubstrate { StatusPill("Substrate", color: .whaleRisk) }
                            if plugin.usesElleKit { StatusPill("ElleKit", color: .whaleRisk) }
                            if plugin.requiresJailbreak { StatusPill("需要越狱", color: .whaleRisk) }
                            if !plugin.usesSubstrate && !plugin.usesElleKit && !plugin.requiresJailbreak {
                                StatusPill("无越狱依赖", color: .whaleGood)
                            }
                        }
                    }

                    WhaleCard(title: "行为与方法特征", systemImage: "wand.and.stars") {
                        FlowTags(tags: plugin.behaviorTags.map(humanReadableBehavior))
                        if !plugin.methodTargets.isEmpty {
                            ForEach(plugin.methodTargets, id: \.self) { method in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(method).font(.system(.caption, design: .monospaced))
                                    Text(humanMethod(method)).font(.caption2).foregroundColor(.secondary)
                                }
                            }
                        }
                    }

                    if !conflicts.isEmpty {
                        WhaleCard(title: "方法/能力冲突", systemImage: "exclamationmark.triangle") {
                            ForEach(conflicts) { conflict in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(conflict.pluginA) ↔ \(conflict.pluginB)").font(.caption.bold())
                                    Text(conflict.method).font(.system(.caption2, design: .monospaced))
                                    Text(conflict.explanation).font(.caption2).foregroundColor(.secondary)
                                }
                            }
                        }
                    }

                    WhaleCard(title: "默认注入目标", systemImage: "target") {
                        ForEach(["main", "appex:PlugIns/Note.appex", "framework:Frameworks/Foo.framework/Foo"], id: \.self) { target in
                            Toggle(targetLabel(target), isOn: targetBinding(target))
                        }
                        Text("实际工作区会按每个 App 的扩展与内嵌框架生成完整目标列表；这里保存的是新工作区的默认偏好。")
                            .font(.caption2).foregroundColor(.secondary)
                    }

                    WhaleCard(title: "备注", systemImage: "note.text") {
                        TextEditor(text: $notes)
                            .frame(minHeight: 90)
                            .padding(8)
                            .background(Color(.secondarySystemBackground))
                            .cornerRadius(10)
                        Button("保存备注") {
                            appState.updateNotes(plugin.id, notes: notes)
                            PluginTargetDefaults.save(defaultTargets, for: plugin.id)
                        }
                        .font(.subheadline.bold())
                    }

                    if !plugin.isBuiltin {
                        Button(role: .destructive) { showingDelete = true } label: {
                            Label("从插件库删除", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle("插件详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .confirmationDialog("确认删除插件？", isPresented: $showingDelete) {
                Button("删除", role: .destructive) {
                    appState.removePlugin(plugin.id)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func humanMethod(_ method: String) -> String {
        switch method {
        case "setHoverStyle:": return "处理 hoverStyle 悬停样式。"
        case "operatingSystemVersion": return "读取系统版本，可能被版本模拟替换。"
        case "isOperatingSystemAtLeastVersion:": return "系统版本判断。"
        case "requestFullAccessToRemindersWithCompletion:": return "提醒事项权限请求。"
        default: return "检测到 Objective-C 方法特征。"
        }
    }

    private func targetLabel(_ target: String) -> String {
        if target == "main" { return "主程序" }
        if target.hasPrefix("appex:") { return "扩展：" + String(target.dropFirst(6)) }
        if target.hasPrefix("framework:") { return "框架：" + String(target.dropFirst(10)) }
        return target
    }

    private func targetBinding(_ target: String) -> Binding<Bool> {
        Binding(
            get: { defaultTargets.contains(target) },
            set: { enabled in
                if enabled { defaultTargets.append(target) } else { defaultTargets.removeAll { $0 == target } }
                PluginTargetDefaults.save(defaultTargets, for: plugin.id)
            }
        )
    }
}

enum PluginTargetDefaults {
    private static let key = "WhaleCompat.defaultTargets.v1"

    static func targets(for id: String) -> [String] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let dict = try? JSONDecoder().decode([String: [String]].self, from: data) else { return ["main"] }
        return dict[id] ?? ["main"]
    }

    static func save(_ targets: [String], for id: String) {
        var dict = (try? JSONDecoder().decode([String: [String]].self, from: UserDefaults.standard.data(forKey: key) ?? Data())) ?? [:]
        dict[id] = targets
        if let data = try? JSONEncoder().encode(dict) { UserDefaults.standard.set(data, forKey: key) }
    }
}

struct PresetDetailSheet: View {
    let preset: PresetItem
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var selectedWorkspace: String?
    @State private var exportURL: URL?
    @State private var showingShare = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    WhaleCard {
                        Text(preset.name).font(.title3.bold())
                        Text(preset.note.isEmpty ? "保存的插件组合、顺序、弱加载、目标与模式配置。" : preset.note)
                            .font(.subheadline).foregroundColor(.secondary)
                        LabeledRow(title: "模式", value: preset.mode)
                        LabeledRow(title: "Bundle ID", value: preset.bundleIdMode == "sibling" ? "分身 \(preset.siblingBundleId)" : "保持原 ID")
                    }

                    WhaleCard(title: "包含插件", systemImage: "puzzlepiece.extension") {
                        ForEach(preset.order, id: \.self) { id in
                            if let plugin = appState.plugins.first(where: { $0.id == id }) {
                                HStack {
                                    Text(plugin.name).font(.subheadline)
                                    Spacer()
                                    Text(preset.targets[id]?.joined(separator: ", ") ?? "main")
                                        .font(.caption2).foregroundColor(.secondary)
                                }
                            }
                        }
                    }

                    WhaleCard(title: "应用到工作区", systemImage: "square.grid.2x2") {
                        if store.workspaces.isEmpty {
                            Text("请先导入 IPA 并创建工作区。").font(.caption).foregroundColor(.secondary)
                        } else {
                            Picker("选择工作区", selection: $selectedWorkspace) {
                                Text("未选择").tag(String?.none)
                                ForEach(store.workspaces) { item in
                                    Text(item.displayName).tag(Optional(item.id))
                                }
                            }
                            .pickerStyle(.menu)
                            PrimaryButton("应用组合") { apply() }
                        }
                    }

                    WhaleCard(title: "导出", systemImage: "square.and.arrow.up") {
                        Text("导出 .whalepreset.json 配置，以及包含插件实体和标准 plugin.json 的自包含 zip。")
                            .font(.caption).foregroundColor(.secondary)
                        PrimaryButton("导出预设包") {
                            do { exportURL = try appState.exportPreset(preset); showingShare = true }
                            catch { exportURL = nil }
                        }
                        if let exportURL { ShareButton(url: exportURL) }
                    }

                    Button(role: .destructive) {
                        appState.deletePreset(preset.id)
                        dismiss()
                    } label: { Label("删除预设", systemImage: "trash") }
                }
            }
            .navigationTitle("预设")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .sheet(isPresented: $showingShare) {
                if let exportURL { ShareSheet(items: [exportURL]) }
            }
        }
    }

    private func apply() {
        guard let id = selectedWorkspace, var item = store.workspace(id: id) else { return }
        item.selectedPluginIDs = preset.pluginIDs
        item.pluginOrder = preset.order
        item.weakPluginIDs = preset.weakIDs
        item.targetsByPlugin = preset.targets
        item.bundleIdMode = preset.bundleIdMode
        item.siblingBundleId = preset.siblingBundleId
        item.unknownExtensionPolicy = preset.extensionPolicy
        item.targetMinOS = preset.targetMinOS
        if var plan = item.pendingPlan {
            plan.mode = ConversionMode(rawValue: preset.mode) ?? plan.mode
            item.pendingPlan = store.applyManualSelection(to: plan, item: item, plugins: appState.plugins)
        }
        store.save(item)
        dismiss()
    }
}

struct NewPresetSheet: View {
    @Binding var name: String
    let onCreate: () -> Void
    @Environment(\.dismiss) private var dismiss

    init(name: Binding<String>, onCreate: @escaping () -> Void) {
        self._name = name
        self.onCreate = onCreate
    }

    var body: some View {
        NavigationView {
            Form {
                Section("预设名称") {
                    TextField("例如：iOS 17 混合兼容组合", text: $name)
                }
                Section("说明") {
                    Text("新建时会包含当前插件库中的全部插件；进入预设详情后可调整顺序、目标、弱加载和模式。")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle("新建预设")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("创建", action: onCreate) }
            }
        }
    }
}
