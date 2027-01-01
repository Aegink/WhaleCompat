import Foundation
import SwiftUI

struct PluginPickerSheet: View {
    @Binding var draft: WorkspaceItem
    let plugins: [PluginItem]
    let onCommit: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var targetOptions: [String] {
        var options = ["main"]
        if let report = draft.probe {
            options.append(contentsOf: report.extensions.map { "appex:\($0.path)" })
            for framework in report.embeddedFrameworks {
                let executable = framework.replacingOccurrences(of: ".framework", with: "")
                options.append("framework:Frameworks/\(framework)/\(executable)")
            }
        }
        return options
    }

    var body: some View {
        NavigationView {
            List {
                Section("已选择插件（顺序即注入顺序）") {
                    if draft.pluginOrder.isEmpty {
                        Text("还没有选择插件。小鲸推荐计划中的插件会在生成推荐后自动填入。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    ForEach(draft.pluginOrder, id: \.self) { pluginID in
                        if let plugin = plugins.first(where: { $0.id == pluginID }) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(plugin.name).font(.subheadline.weight(.bold))
                                        Text(plugin.kind.uppercased()).font(.caption2).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Button { move(pluginID, up: true) } label: { Image(systemName: "chevron.up") }
                                        .disabled(draft.pluginOrder.first == pluginID)
                                    Button { move(pluginID, up: false) } label: { Image(systemName: "chevron.down") }
                                        .disabled(draft.pluginOrder.last == pluginID)
                                    Button(role: .destructive) { remove(pluginID) } label: { Image(systemName: "minus.circle") }
                                }

                                Toggle("弱加载（LC_LOAD_WEAK_DYLIB）", isOn: weakBinding(pluginID))
                                ForEach(targetOptions, id: \.self) { target in
                                    Toggle(targetLabel(target), isOn: targetBinding(pluginID, target: target))
                                }
                            }
                            .padding(.vertical, 6)
                        }
                    }
                }

                Section("可用插件库") {
                    ForEach(plugins) { plugin in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(plugin.name).font(.subheadline.weight(.semibold))
                                Text(plugin.behaviorTags.map(humanReadableBehavior).joined(separator: "、"))
                                    .font(.caption2).foregroundColor(.secondary)
                            }
                            Spacer()
                            if draft.selectedPluginIDs.contains(plugin.id) {
                                Image(systemName: "checkmark.circle.fill").foregroundColor(.whaleGood)
                            } else {
                                Button("添加") { add(plugin.id) }
                                    .font(.caption.bold())
                            }
                        }
                    }
                }
            }
            .navigationTitle("插件与注入目标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onCommit()
                        dismiss()
                    }
                }
            }
        }
    }

    private func targetLabel(_ target: String) -> String {
        if target == "main" { return "主程序" }
        if target.hasPrefix("appex:") { return "扩展：" + String(target.dropFirst(6)) }
        if target.hasPrefix("framework:") { return "框架：" + String(target.dropFirst(10)) }
        return target
    }

    private func add(_ id: String) {
        if !draft.selectedPluginIDs.contains(id) { draft.selectedPluginIDs.append(id) }
        if !draft.pluginOrder.contains(id) { draft.pluginOrder.append(id) }
        if draft.targetsByPlugin[id] == nil { draft.targetsByPlugin[id] = ["main"] }
        onCommit()
    }

    private func remove(_ id: String) {
        draft.selectedPluginIDs.removeAll { $0 == id }
        draft.pluginOrder.removeAll { $0 == id }
        draft.weakPluginIDs.removeAll { $0 == id }
        draft.targetsByPlugin[id] = nil
        onCommit()
    }

    private func move(_ id: String, up: Bool) {
        guard let index = draft.pluginOrder.firstIndex(of: id) else { return }
        let target = up ? index - 1 : index + 1
        guard target >= 0, target < draft.pluginOrder.count else { return }
        draft.pluginOrder.swapAt(index, target)
        onCommit()
    }

    private func weakBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { draft.weakPluginIDs.contains(id) },
            set: { enabled in
                if enabled {
                    if !draft.weakPluginIDs.contains(id) { draft.weakPluginIDs.append(id) }
                } else {
                    draft.weakPluginIDs.removeAll { $0 == id }
                }
                onCommit()
            }
        )
    }

    private func targetBinding(_ id: String, target: String) -> Binding<Bool> {
        Binding(
            get: { draft.targetsByPlugin[id]?.contains(target) ?? false },
            set: { enabled in
                var targets = draft.targetsByPlugin[id] ?? []
                if enabled {
                    if !targets.contains(target) { targets.append(target) }
                } else {
                    targets.removeAll { $0 == target }
                }
                if targets.isEmpty { targets = ["main"] }
                draft.targetsByPlugin[id] = targets
                onCommit()
            }
        )
    }
}

enum WhaleModeUI {
    static func title(_ mode: ConversionMode) -> String {
        switch mode {
        case .encore: return "Encore 兼容改写"
        case .directInject: return "轻量直注"
        case .hybrid: return "混合模式"
        }
    }
}

extension ConversionMode {
    var displayTitle: String { WhaleModeUI.title(self) }
}
