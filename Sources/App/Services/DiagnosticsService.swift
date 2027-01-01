import Foundation
import Combine

@MainActor
final class DiagnosticsService: ObservableObject {
    @Published var diagnosis: CrashDiagnosis?
    @Published var importedFileName: String?
    @Published var isParsing = false
    @Published var parseError: String?
    @Published var selectedWorkspaceID: String?

    func importCrashLog(from url: URL) {
        isParsing = true
        parseError = nil
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        importedFileName = url.lastPathComponent
        Task.detached {
            let result = CrashIPSAnalyzer.analyze(fileURL: url)
            await MainActor.run {
                self.diagnosis = result
                self.isParsing = false
            }
        }
    }

    func repairActions(for diagnosis: CrashDiagnosis, workspaces: [WorkspaceItem]) -> [CrashRepairAction] {
        let action = diagnosis.suggestedRepair
        switch action {
        case .switchToHybrid:
            return [
                CrashRepairAction(title: "切换为混合兼容模式并重试", detail: "小鲸会保留 Encore 改写，同时加入轻量直注与 rpath 补齐，适合 SwiftUI/系统框架缺口。", action: "switchToHybrid"),
                CrashRepairAction(title: "先回滚到上一可用版本", detail: "如果问题出现在最近一次转换，先覆盖安装基线，避免继续在坏包上尝试。", action: "rollbackBaseline")
            ]
        case .enableStrongerRPath:
            return [
                CrashRepairAction(title: "强制补齐 rpath 并重新转换", detail: "为主体、扩展和内嵌 framework 写入 @executable_path/Frameworks 等搜索路径。", action: "enableStrongerRPath")
            ]
        case .stripProblemPlugin(let hint):
            return [
                CrashRepairAction(title: "移除疑似冲突插件并重试", detail: "诊断匹配到 \(hint.isEmpty ? "某个插件" : hint)。小鲸会从本次计划中移除它，保留其他插件与目标配置。", action: "stripProblemPlugin:\(hint)"),
                CrashRepairAction(title: "只保留版本模拟后重试", detail: "若崩溃来自依赖 Substrate/ElleKit 的插件，可先移除风险插件，仅保留 WhaleSim。", action: "stripRiskyPlugins")
            ]
        case .cleanResignRetry:
            return [
                CrashRepairAction(title: "清理旧签名并强制重签", detail: "删除 _CodeSignature、SC_Info 和旧描述文件，重新内联签名并执行硬门禁。", action: "cleanResignRetry")
            ]
        case .rollbackBaseline:
            return [
                CrashRepairAction(title: "回滚到上一可用基线", detail: "使用转换前自动保存的原始 IPA 或最近一次验证成功的包覆盖安装；不会卸载应用或删除数据。", action: "rollbackBaseline")
            ]
        case .switchEngineVersion:
            return [
                CrashRepairAction(title: "切换到另一引擎版本", detail: "在设置中心选择其他已导入的 Encore-Lite 版本，然后重新生成计划。", action: "switchEngineVersion")
            ]
        case .openJailbreakNote:
            return [
                CrashRepairAction(title: "查看越狱依赖说明", detail: "该崩溃可能来自 Substrate/ElleKit 等越狱运行时。纯巨魔环境不能保证这些依赖可用，建议使用自包含兼容库。", action: "openJailbreakNote")
            ]
        }
    }

    func applyRepair(
        action: String,
        workspaceStore: WorkspaceStore,
        coordinator: ConversionCoordinator,
        appState: AppState,
        engineManager: EnginePackManager
    ) {
        guard var workspace = selectedWorkspaceID.flatMap({ workspaceStore.workspace(id: $0) }) else { return }
        var shouldRun = false

        if action == "switchToHybrid" {
            workspace.pendingPlan?.mode = .hybrid
            shouldRun = true
        } else if action == "enableStrongerRPath" {
            if var plan = workspace.pendingPlan {
                let additions = ["@executable_path/Frameworks", "@executable_path/../../Frameworks", "@loader_path/Frameworks"]
                plan.rpathAdds = Array(Set(plan.rpathAdds + additions))
                workspace.pendingPlan = plan
            }
            shouldRun = true
        } else if action.hasPrefix("stripProblemPlugin:") {
            let hint = String(action.dropFirst("stripProblemPlugin:".count))
            workspace.selectedPluginIDs.removeAll { id in
                appState.plugins.first(where: { $0.id == id })?.name.localizedCaseInsensitiveContains(hint) ?? false
            }
            workspace.pluginOrder.removeAll { id in
                appState.plugins.first(where: { $0.id == id })?.name.localizedCaseInsensitiveContains(hint) ?? false
            }
            shouldRun = true
        } else if action == "stripRiskyPlugins" {
            workspace.selectedPluginIDs.removeAll { id in
                guard let plugin = appState.plugins.first(where: { $0.id == id }) else { return false }
                return plugin.requiresJailbreak || plugin.usesSubstrate || plugin.usesElleKit
            }
            workspace.pluginOrder = workspace.pluginOrder.filter { id in
                guard let plugin = appState.plugins.first(where: { $0.id == id }) else { return false }
                return !(plugin.requiresJailbreak || plugin.usesSubstrate || plugin.usesElleKit)
            }
            shouldRun = true
        } else if action == "cleanResignRetry" {
            workspace.stripGetTaskAllow = true
            workspace.stripPlatformApplication = true
            workspace.stripRunUnsignedCode = true
            workspace.stripRestrictedIOS15 = true
            shouldRun = true
        } else if action == "rollbackBaseline" {
            coordinator.rollback(workspace: workspace, store: workspaceStore)
            return
        } else if action == "switchEngineVersion" {
            return
        }

        if shouldRun {
            workspace.status = .draft
            workspaceStore.save(workspace)
            coordinator.startAutoRun(
                workspace: workspace,
                store: workspaceStore,
                appState: appState,
                engineManager: engineManager,
                installAfterSuccess: true
            )
        }
    }

    func exportDiagnosticBundle(
        diagnosis: CrashDiagnosis?,
        workspace: WorkspaceItem?,
        task: TaskViewModel?,
        history: [HistoryEntry]
    ) throws -> URL {
        let dir = AppPaths.temp.appendingPathComponent("whale-diagnostic-\(UUID().uuidString)", isDirectory: true)
        AppPaths.ensure(dir)

        var report = "小鲸兼容诊断报告\n生成时间：\(Formatters.date.string(from: Date()))\n\n"
        if let diagnosis {
            report += "病因分类：\(diagnosis.category)\n"
            report += "中文摘要：\(diagnosis.summaryZH)\n\n"
            report += "详细说明：\(diagnosis.detailZH)\n"
            if let matched = diagnosis.matchedLibraryOrSymbol {
                report += "\n匹配符号/库：\(matched)\n"
            }
        }
        if let workspace {
            report += "\n应用：\(workspace.displayName) (\(workspace.bundleId))\n"
            report += "版本：\(workspace.displayVersion)\n"
            report += "原始 SHA-256：\(workspace.originalSHA256)\n"
            report += "输出 SHA-256：\(task?.outputSHA256 ?? "")\n"
            report += "模式：\(workspace.pendingPlan?.mode.rawValue ?? "")\n"
            report += "错误：\(workspace.lastError ?? "")\n"
        }
        if let task {
            report += "\n转换日志（最近 1000 行）：\n"
            report += task.logs.joined(separator: "\n")
        }
        report += "\n历史记录：\n"
        for entry in history.prefix(50) {
            report += "- \(entry.startedAt) \(entry.bundleId) \(entry.status) \(entry.mode) exit=\(entry.installExitCode ?? -1)\n"
        }
        let redacted = DiagnosticRedactor.redact(report)
        try redacted.write(to: dir.appendingPathComponent("diagnostic.txt"), atomically: true, encoding: .utf8)

        let manifest: [String: Any] = [
            "schemaVersion": 1,
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "app": "WhaleCompat",
            "diagnosis": diagnosis.map { [
                "category": $0.category.rawValue,
                "summary": $0.summaryZH,
                "detail": $0.detailZH,
                "matched": $0.matchedLibraryOrSymbol ?? ""
            ] } ?? [:],
            "workspace": workspace.map { [
                "bundleId": $0.bundleId,
                "version": $0.baseVersion,
                "build": $0.baseBuild,
                "sha256": $0.originalSHA256,
                "mode": $0.pendingPlan?.mode.rawValue ?? ""
            ] } ?? [:]
        ]
        let json = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes])
        try json.write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)

        if let task, FileManager.default.fileExists(atPath: AppPaths.taskLog(task.id).path) {
            try FileManager.default.copyItem(atPath: AppPaths.taskLog(task.id).path, toPath: dir.appendingPathComponent("full-task.log").path)
        }

        let zipURL = AppPaths.uniqueURL(in: AppPaths.temp, named: "WhaleCompat-Diagnostic.zip")
        try SimpleZip.archive(directory: dir, to: zipURL)
        return zipURL
    }
}
