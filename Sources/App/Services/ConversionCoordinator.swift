import Foundation
import Combine
import UIKit

extension UserPreferences {
    var autoFallbackEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "WhaleCompat.autoFallback") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "WhaleCompat.autoFallback") }
    }

    var autoWhaleSim: Bool {
        get { UserDefaults.standard.object(forKey: "WhaleCompat.autoWhaleSim") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "WhaleCompat.autoWhaleSim") }
    }
}

@MainActor
final class ConversionCoordinator: ObservableObject {
    @Published var tasks: [TaskViewModel] = []
    @Published var currentTaskID: String?
    @Published var interruptedWorkspaceIDs: [String] = []
    @Published var pendingForceTaskID: String?
    @Published var globalMessage: String?

    private var logHandles: [String: FileHandle] = [:]
    private var cancelRequested = false
    /// 178 自动覆盖恢复只允许一次，防止恢复失败后循环重试。
    private var recovering178 = false

    var currentTask: TaskViewModel? {
        tasks.first { $0.id == currentTaskID }
    }

    func task(for workspaceID: String) -> TaskViewModel? {
        tasks.last { $0.workspaceId == workspaceID }
    }

    func recoverInterruptedTasks(workspaceStore: WorkspaceStore, appState: AppState) {
        var recovered: [String] = []
        for workspace in workspaceStore.workspaces {
            let stateURL = AppPaths.workspace(workspace.id).appendingPathComponent("state.json")
            if FileManager.default.fileExists(atPath: stateURL.path) {
                if let states = try? TaskStateMachine.recoverAtLaunch(inDirectory: AppPaths.workspace(workspace.id)),
                   !states.isEmpty {
                    recovered.append(workspace.id)
                } else if let data = try? Data(contentsOf: stateURL),
                          let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let raw = state["state"] as? String,
                          ["FAILED", "SUCCEEDED", "CANCELLED", "INTERRUPTED"].contains(raw) == false {
                    recovered.append(workspace.id)
                }
                if recovered.contains(workspace.id),
                   var updated = workspaceStore.workspace(id: workspace.id),
                   updated.status != .available && updated.status != .installed {
                    updated.status = .interrupted
                    updated.lastError = updated.lastError ?? "上次转换未完成，可一键继续。"
                    workspaceStore.save(updated)
                }
            }
        }
        interruptedWorkspaceIDs = recovered
        if !recovered.isEmpty {
            globalMessage = "检测到 \(recovered.count) 个上次未完成的转换任务。可在工作台一键继续，已保留草稿与插件选择。"
        }
    }

    func clearInterrupted(_ workspaceID: String) {
        interruptedWorkspaceIDs.removeAll { $0 == workspaceID }
    }

    // MARK: - Auto pilot

    func startAutoRun(
        workspace: WorkspaceItem,
        store: WorkspaceStore,
        appState: AppState,
        engineManager: EnginePackManager,
        installAfterSuccess: Bool = true
    ) {
        guard currentTask?.isRunning != true else {
            globalMessage = "已有转换任务正在运行，请等待当前任务结束或取消。"
            return
        }

        var item = workspace
        if item.pendingPlan == nil {
            _ = store.generateRecommendation(for: item, appState: appState, enginePath: engineManager.activeEnginePath)
            item = store.workspace(id: item.id) ?? item
        }
        guard let plan = item.pendingPlan else {
            globalMessage = "推荐方案尚未生成，请检查体检报告后重试。"
            return
        }
        guard item.isEncrypted == false else {
            globalMessage = "原始 IPA 仍被 FairPlay 加密，不能转换；请导入已合法解密的 IPA。"
            return
        }

        // 转换前强磁盘预检：峰值预算 + 硬安全底线；不足直接给出中文提示并中止。
        do {
            try store.assertConversionDiskSpace(for: item)
        } catch {
            globalMessage = error.localizedDescription
            return
        }

        let requirement = store.diskRequirement(for: item)
        if let available = store.availableDiskBytes(for: item), available < requirement {
            globalMessage = "磁盘空间不足：预计需要 \(Formatters.bytes(requirement))（含安全底线），当前可用 \(Formatters.bytes(available))。请清理缓存或更换存储空间。"
            return
        }

        // 覆盖正式版前确保有基线；分身安装（独立 Bundle ID）不覆盖原版，也无害地保留一份。
        if item.baselineBackupIPAPath == nil {
            _ = store.ensureBaselineBackup(for: item)
        }

        let task = TaskViewModel(workspaceId: item.id, state: "PREFLIGHT", phase: "预检")
        task.inputIPAPath = item.originalIPAPath
        task.isRunning = true
        task.canCancel = true
        task.appendLog("小鲸兼容开始全自动流程：\(item.displayName)")
        task.appendLog("推荐模式：\(plan.mode.displayTitle)，置信度 \(Int(plan.confidence * 100))%，插件 \(plan.plugins.count) 个。")
        tasks.insert(task, at: 0)
        currentTaskID = task.id
        openLog(task)

        let helperPath = RootBridge.shared.findBundledExecutable("patch-helper") ??
            Bundle.main.bundleURL.appendingPathComponent("patch-helper").path
        var enginePath = engineManager.activeEnginePath ?? ""
        let workDir = AppPaths.workspace(item.id).appendingPathComponent("convert-work-\(task.id)").path
        let outputPath = AppPaths.workspace(item.id).appendingPathComponent("output-\(task.id).ipa").path
        AppPaths.ensure(URL(fileURLWithPath: workDir))

        let inputSHA = item.originalSHA256
        let backgroundItem = item
        task.inputSHA256 = inputSHA
        task.activePlan = plan
        let autoFallbackEnabled = appState.preferences.autoFallbackEnabled
        let requiresEnginePack = plan.mode != .directInject

        func beginBackgroundConversion(resolvedEnginePath: String) {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                self.runPlanWithFallback(
                    task: task,
                    item: backgroundItem,
                    store: store,
                    helperPath: helperPath,
                    enginePath: resolvedEnginePath,
                    workDir: workDir,
                    outputPath: outputPath,
                    installAfterSuccess: installAfterSuccess,
                    attemptIndex: 0,
                    usedPlan: plan,
                    autoFallbackEnabled: autoFallbackEnabled
                )
            }
        }

        if requiresEnginePack, engineManager.usableEnginePath == nil {
            task.currentStage = "正在准备官方引擎包"
            task.appendLog("当前没有可用的 Encore 引擎包。将从官方 HTTPS 源下载，并强制校验 SHA-256；也可在「设置 → 引擎包管理」手动导入 deb。")
            Task { @MainActor in
                do {
                    let preparedPath = try await engineManager.ensureOfficialEngineIfNeeded { stage, progress in
                        Task { @MainActor in
                            task.currentStage = stage
                            if progress > 0 { task.progressPercent = progress }
                        }
                    }
                    enginePath = preparedPath
                    task.appendLog("引擎包准备完成：\(preparedPath)")
                    beginBackgroundConversion(resolvedEnginePath: preparedPath)
                } catch {
                    task.state = "FAILED"
                    task.isRunning = false
                    task.canCancel = false
                    task.finishedAt = Date()
                    let message = "引擎包准备失败：\(error.localizedDescription)。可到「设置 → 引擎包管理」重试官方下载，或手动导入已校验的 .deb；也可选择不依赖 Encore 的直注/备选方案。"
                    task.errorMessage = message
                    task.appendLog(message)
                    var failedItem = backgroundItem
                    failedItem.status = .failed
                    failedItem.lastError = message
                    store.save(failedItem)
                    self.currentTaskID = nil
                }
            }
        } else {
            beginBackgroundConversion(resolvedEnginePath: enginePath)
        }
    }

    nonisolated private func runPlanWithFallback(
        task: TaskViewModel,
        item: WorkspaceItem,
        store: WorkspaceStore,
        helperPath: String,
        enginePath: String,
        workDir: String,
        outputPath: String,
        installAfterSuccess: Bool,
        attemptIndex: Int,
        usedPlan: CompatibilityPlan,
        autoFallbackEnabled: Bool
    ) {
        var currentPlan = usedPlan
        let maxAttempts = max(1, usedPlan.fallbackChain.count + 1)

        func finishFailure(_ error: String, plan: CompatibilityPlan) {
            DispatchQueue.main.async {
                self.transition(task, to: "FAILED")
                task.isRunning = false
                task.canCancel = false
                task.errorMessage = error
                task.appendLog("失败：\(error)")
                task.finishedAt = Date()
                var updated = item
                updated.status = .failed
                updated.lastError = error
                updated.updatedAt = Date()
                store.save(updated)
                HistoryService.shared.record(
                    workspace: updated, task: task, planJSON: self.planJSON(for: plan, item: item, enginePath: enginePath, helperPath: helperPath),
                    compatibilityPlan: plan,
                    inputSHA: task.inputSHA256, outputSHA: nil, installExitCode: nil,
                    success: false, note: error
                )
                self.currentTaskID = nil
            }
        }

        do {
            let json = try currentPlan.toCorePlanJSON(
                pluginPathResolver: Dictionary(uniqueKeysWithValues: currentPlan.plugins.map { ($0.pluginId, $0.sourcePath) }),
                enginePackPath: enginePath,
                patchHelperPath: helperPath,
                workSubdirName: "convert-work"
            )
            DispatchQueue.main.async {
                task.planJSON = json
                task.appendLog("已生成 CoreKit 转换计划（\(json.count) 字符）。")
            }

            DispatchQueue.main.async {
                self.transition(task, to: "PLAN_READY")
                self.transition(task, to: "QUEUED")
                self.transition(task, to: "UNPACK")
                task.currentStage = "解包与磁盘预检"
            }

            var resultDict: NSDictionary?
            let success = WhaleCore.runConversion(
                withInput: item.originalIPAPath,
                workDir: workDir,
                outputIPA: outputPath,
                planJSON: json,
                progress: { event in
                    DispatchQueue.main.async {
                        self.handleProgress(event, task: task)
                    }
                },
                result: &resultDict
            )

            guard success else {
                let message = (resultDict?["error"] as? String) ?? "转换流水线返回失败。"
                throw WhaleError(message)
            }
            guard FileManager.default.fileExists(atPath: outputPath) else {
                throw WhaleError("转换结束但没有生成 IPA。")
            }

            // 权限清洗摘要由 CoreKit 写入转换结果；这里仅写入任务日志，不改动 Models。
            let cleanSummary = (resultDict?["entitlementsCleanSummary"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let removedKeysText = Self.formatRemovedKeys(resultDict?["entitlementsRemovedKeys"])
            DispatchQueue.main.async {
                if let cleanSummary, !cleanSummary.isEmpty {
                    task.appendLog("权限清洗摘要：\(cleanSummary)")
                }
                if let removedKeysText, !removedKeysText.isEmpty {
                    task.appendLog("已移除权限键：\(removedKeysText)")
                }
            }

            DispatchQueue.main.async { self.advance(task, to: "PACKAGE_READY") }
            let validation = WhaleCore.validateIPA(outputPath)
            let passed = (validation["passed"] as? Bool) ?? false
            guard passed else {
                let errors = (validation["errors"] as? [String])?.joined(separator: "\n") ?? "离线硬门禁未通过。"
                throw WhaleError(errors)
            }

            let outputSHA = FileSecurity.sha256(of: URL(fileURLWithPath: outputPath))
            let machOCount = (validation["machOCount"] as? Int) ?? 0
            let sizeValues = try? URL(fileURLWithPath: outputPath).resourceValues(forKeys: [.fileSizeKey])
            let outputSize = Int64(sizeValues?.fileSize ?? 0)
            let completedPlan = currentPlan
            DispatchQueue.main.async {
                task.resultIPAPath = outputPath
                task.outputSHA256 = outputSHA
                task.progressPercent = 100
                task.currentStage = "打包完成"
                task.appendLog("硬门禁通过：\(machOCount) 个 Mach-O，输出 SHA-256 \(Formatters.shaPrefix(outputSHA, length: 16))。")
                task.resultSummary = "转换完成，大小 \(Formatters.bytes(outputSize))。"
                self.advance(task, to: "PACKAGE_READY")
                var updated = item
                updated.lastOutputIPAPath = outputPath
                updated.lastGoodOutputIPAPath = outputPath
                updated.status = .installReady
                updated.pendingPlan = completedPlan
                updated.lastError = nil
                store.save(updated)

                if installAfterSuccess {
                    self.installOutput(
                        task: task,
                        workspace: updated,
                        store: store,
                        plan: completedPlan,
                        force: false
                    )
                } else {
                    task.isRunning = false
                    task.canInstall = true
                    task.canRollback = true
                    task.finishedAt = Date()
                    self.currentTaskID = nil
                }
            }
        } catch {
            let shouldFallback = autoFallbackEnabled &&
                attemptIndex < usedPlan.fallbackChain.count &&
                attemptIndex + 1 < maxAttempts
            if shouldFallback {
                let step = usedPlan.fallbackChain[attemptIndex]
                DispatchQueue.main.async {
                    task.appendFallback("自动切换备选方案 \(attemptIndex + 1)：\(step.title)")
                    task.appendLog(step.reason)
                }
                do {
                    let nextPlan = try currentPlan.applying(overridesJSON: step.overridesJSON)
                    currentPlan = nextPlan
                    DispatchQueue.main.async { task.activePlan = nextPlan }
                    runPlanWithFallback(
                        task: task, item: item, store: store,
                        helperPath: helperPath, enginePath: enginePath, workDir: workDir,
                        outputPath: outputPath, installAfterSuccess: installAfterSuccess,
                        attemptIndex: attemptIndex + 1, usedPlan: usedPlan,
                        autoFallbackEnabled: autoFallbackEnabled
                    )
                } catch {
                    finishFailure("备选方案覆盖参数无效：\(error.localizedDescription)", plan: currentPlan)
                }
            } else {
                finishFailure(error.localizedDescription, plan: currentPlan)
            }
        }
    }

    nonisolated private func planJSON(for plan: CompatibilityPlan, item: WorkspaceItem, enginePath: String, helperPath: String) -> String {
        (try? plan.toCorePlanJSON(
            pluginPathResolver: Dictionary(uniqueKeysWithValues: plan.plugins.map { ($0.pluginId, $0.sourcePath) }),
            enginePackPath: enginePath,
            patchHelperPath: helperPath,
            workSubdirName: "convert-work"
        )) ?? "{}"
    }

    @MainActor private func handleProgress(_ event: WCProgressEvent, task: TaskViewModel) {
        if event.type == "log" || event.type == "error" {
            if !event.message.isEmpty { task.appendLog(event.message) }
        } else if event.type == "progress" {
            task.progressPercent = Double(event.percent)
            if !event.message.isEmpty { task.currentStage = event.message }
        } else if event.type == "stage" {
            let mapped = mapStage(event.stage)
            if !mapped.isEmpty {
                task.currentStage = stageTitle(event.stage)
                advance(task, to: mapped)
            } else if !event.message.isEmpty {
                task.currentStage = event.message
            }
            if !event.message.isEmpty { task.appendLog(event.message) }
        } else if event.type == "done" {
            task.progressPercent = 100
            task.currentStage = "完成"
        }
    }

    nonisolated private func mapStage(_ stage: String) -> String {
        switch stage {
        case "unpack": return "UNPACK"
        case "encore", "rewrite": return "ENCORE_PATCH"
        case "inject": return "PLUGIN_INJECT"
        case "minos": return "MINOS_SYNC"
        case "cleanOldSig": return "CLEAN_OLD_SIG"
        case "sign": return "SIGN"
        case "verify": return "VERIFY_SIG"
        case "package": return "PACKAGE"
        case "done": return "PACKAGE_READY"
        case "cryptid", "probe": return ""
        default: return ""
        }
    }

    nonisolated private func stageTitle(_ stage: String) -> String {
        switch stage {
        case "unpack": return "解包 IPA"
        case "encore", "rewrite": return "Encore 兼容改写"
        case "inject": return "注入插件与依赖"
        case "minos": return "同步最低系统版本"
        case "cleanOldSig": return "清理旧签名"
        case "sign": return "统一签名"
        case "verify": return "离线硬门禁校验"
        case "package": return "打包输出 IPA"
        case "done": return "转换完成"
        case "cryptid": return "检查加密标记"
        case "probe": return "探测 IPA 结构"
        default: return "处理中"
        }
    }

    // MARK: - Install

    /// 把 CoreKit 返回的 entitlementsRemovedKeys（数组/JSON 字符串/字典）格式化为可读文本。
    nonisolated private static func formatRemovedKeys(_ value: Any?) -> String? {
        guard let value else { return nil }
        if let array = value as? [String], !array.isEmpty {
            return array.joined(separator: "、")
        }
        if let array = value as? [Any], !array.isEmpty {
            return array.map { String(describing: $0) }.joined(separator: "、")
        }
        if let dict = value as? [String: Any], !dict.isEmpty {
            return dict.keys.sorted().joined(separator: "、")
        }
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let data = trimmed.data(using: .utf8),
               let array = try? JSONSerialization.jsonObject(with: data) as? [Any] {
                if let strings = array as? [String] { return strings.joined(separator: "、") }
                return array.map { String(describing: $0) }.joined(separator: "、")
            }
            return trimmed
        }
        return nil
    }

    func installOutput(
        task: TaskViewModel,
        workspace: WorkspaceItem,
        store: WorkspaceStore,
        plan: CompatibilityPlan? = nil,
        force: Bool
    ) {
        var workspace = workspace
        let resolvedPlan = plan ?? task.activePlan
        guard let path = task.resultIPAPath else { return }

        // 覆盖正式版（非 .whale 分身）前确保已有基线备份；分身安装不覆盖原版。
        let isSibling = SafeRecoveryPolicy.isSiblingBundleInstall(
            bundleIdMode: workspace.bundleIdMode,
            siblingBundleId: workspace.siblingBundleId,
            originalBundleId: workspace.bundleId
        )
        if !isSibling, workspace.baselineBackupIPAPath == nil {
            if let baseline = store.ensureBaselineBackup(for: workspace) {
                workspace.baselineBackupIPAPath = baseline
            }
        }

        task.isRunning = true
        task.canCancel = false
        task.currentStage = "安装到设备"
        advance(task, to: "INSTALLING")
        task.appendLog(force ? "开始强制覆盖安装…" : "开始安装…")

        RootBridge.shared.installIPA(at: path, force: force) { result in
            DispatchQueue.main.async {
                task.installExitCode = result.exitCode

                // 严格成功口径：只有 exitCode == 0（result.succeeded）才算安装成功。
                if result.succeeded {
                    self.recovering178 = false
                    task.installMessage = result.humanMessage.isEmpty ? "安装成功。" : result.humanMessage
                    task.appendLog(task.installMessage ?? "安装成功")
                    self.advance(task, to: "SUCCEEDED")
                    task.isRunning = false
                    task.canInstall = false
                    task.canRollback = true
                    task.finishedAt = Date()

                    var updated = workspace
                    updated.status = .installed
                    updated.lastInstallMessage = task.installMessage
                    updated.lastInstallExitCode = result.exitCode
                    updated.lastOutputIPAPath = path
                    updated.lastGoodOutputIPAPath = path
                    store.save(updated)

                    HistoryService.shared.record(
                        workspace: updated, task: task,
                        planJSON: task.planJSON ?? "{}",
                        compatibilityPlan: resolvedPlan,
                        inputSHA: task.inputSHA256, outputSHA: task.outputSHA256,
                        installExitCode: result.exitCode, success: true,
                        note: task.installMessage ?? "安装成功"
                    )
                    self.currentTaskID = nil
                } else if SafeRecoveryPolicy.shouldPromptForceConfirmation(
                    exitCode: Int(result.exitCode),
                    force: force
                ) {
                    // 171：永远弹用户确认框，不再依据偏好设置无弹窗自动 force 重试。
                    // 文案优先推荐共存分身；强制覆盖的资格与保护硬闸由 RootBridge 兜底。
                    task.installMessage = "检测到同名应用冲突（171）。建议优先选择“共存分身试装”（独立 Bundle ID，不覆盖原版）；若确认覆盖普通第三方 App，可能覆盖该应用数据，请先备份。"
                    task.appendLog(task.installMessage ?? "")
                    self.pendingForceTaskID = task.id
                    self.transition(task, to: "FAILED")
                    task.isRunning = false
                    task.canInstall = true
                    task.errorMessage = "需要你确认是否覆盖，或改用共存分身。"
                } else if !isSibling,
                          AppSafetyPolicy.shouldAutoRecoverFrom178(
                              exitCode: Int(result.exitCode),
                              isRecoveryAttempt: self.recovering178
                          ) {
                    // 178（旧版已删、新版写入失败）：用已校验基线覆盖恢复一次，绝不卸载。
                    // recovering178 作为 isRecoveryAttempt 标记，防止恢复失败后循环重试。
                    self.recovering178 = true
                    self.recoverFrom178(
                        task: task,
                        workspace: workspace,
                        store: store,
                        plan: resolvedPlan
                    )
                } else {
                    let rawMessage = result.humanMessage.isEmpty
                        ? (result.stderr.isEmpty ? "安装失败（\(result.exitCode)）" : result.stderr)
                        : result.humanMessage
                    let isNonFatalWarning = result.exitCode == 182 || result.exitCode == 184
                    let message: String
                    if isNonFatalWarning {
                        message = "\(rawMessage)\n安装器返回非 0 特殊码 \(result.exitCode)，小鲸无法确认安装成功；请检查桌面图标/版本，必要时用基线覆盖恢复。"
                    } else {
                        message = rawMessage
                    }
                    task.errorMessage = message
                    task.appendLog(message)
                    self.transition(task, to: "FAILED")
                    task.isRunning = false
                    task.canInstall = true
                    task.canRollback = true
                    task.finishedAt = Date()
                    var updated = workspace
                    updated.status = .failed
                    updated.lastInstallMessage = message
                    updated.lastInstallExitCode = result.exitCode
                    store.save(updated)
                    HistoryService.shared.record(
                        workspace: updated, task: task, planJSON: task.planJSON ?? "{}",
                        compatibilityPlan: resolvedPlan,
                        inputSHA: task.inputSHA256, outputSHA: task.outputSHA256,
                        installExitCode: result.exitCode, success: false, note: message
                    )
                    self.currentTaskID = nil
                }
            }
        }
    }

    /// 178 自动恢复：优先基线 IPA（校验存在、大小与 SHA），失败再尝试原始 IPA；
    /// 用 force 覆盖安装一次，绝不卸载，且通过 recovering178 防止循环。
    private func recoverFrom178(
        task: TaskViewModel,
        workspace: WorkspaceItem,
        store: WorkspaceStore,
        plan: CompatibilityPlan?
    ) {
        task.currentStage = "正在恢复图标/本体"
        task.appendLog("收到 178：旧版本体已移除但新版本写入未完成。正在用留存的基线 IPA 覆盖恢复（不会卸载，数据容器保留）…")

        let baselinePath = workspace.baselineBackupIPAPath
        let originalPath = workspace.originalIPAPath
        let expectedSHA = workspace.originalSHA256

        DispatchQueue.global(qos: .userInitiated).async {
            var verified = Self.verifyRecoveryIPA(
                path: baselinePath,
                originalPath: originalPath,
                expectedSHA: expectedSHA
            )
            if !verified.ok {
                // 基线缺失/校验不一致时，退回原始导入 IPA（仍需校验）。
                verified = Self.verifyRecoveryIPA(
                    path: originalPath,
                    originalPath: originalPath,
                    expectedSHA: expectedSHA
                )
            }

            DispatchQueue.main.async {
                guard verified.ok, let installPath = verified.path else {
                    self.recovering178 = false
                    let message = "自动恢复未通过文件校验，已停止。请打开 TrollStore，手动用原始/基线 IPA 覆盖安装以恢复图标与本体；小鲸不会卸载应用，数据容器未被删除。"
                    task.errorMessage = message
                    task.appendLog(message)
                    task.isRunning = false
                    task.canInstall = true
                    task.canRollback = true
                    task.finishedAt = Date()
                    var updated = workspace
                    updated.status = .failed
                    updated.lastInstallMessage = message
                    store.save(updated)
                    self.currentTaskID = nil
                    return
                }

                RootBridge.shared.installIPA(at: installPath, force: true) { result in
                    DispatchQueue.main.async {
                        self.recovering178 = false
                        task.isRunning = false
                        task.canRollback = true
                        task.finishedAt = Date()

                        if result.succeeded {
                            let message = "已用基线/原始 IPA 覆盖恢复成功，图标与本体应已恢复（这是恢复安装，不代表本次转换产物已安装）。若仍异常，请打开 TrollStore 手动用原 IPA 覆盖安装。"
                            task.installMessage = message
                            task.appendLog(message)
                            task.currentStage = "已恢复"
                            var updated = workspace
                            updated.status = .installed
                            updated.lastInstallMessage = message
                            updated.lastInstallExitCode = 0
                            store.save(updated)
                            HistoryService.shared.record(
                                workspace: updated, task: task,
                                planJSON: task.planJSON ?? "{}",
                                compatibilityPlan: plan,
                                inputSHA: task.inputSHA256, outputSHA: task.outputSHA256,
                                installExitCode: 0, success: false,
                                note: "178 后已自动覆盖恢复基线 IPA"
                            )
                        } else {
                            let message = "自动覆盖恢复未成功（退出码 \(result.exitCode)）。请打开 TrollStore 手动用原 IPA 覆盖安装恢复；不会卸载，数据容器未被删除。\n\(result.humanMessage)"
                            task.errorMessage = message
                            task.appendLog(message)
                            var updated = workspace
                            updated.status = .failed
                            updated.lastInstallMessage = message
                            updated.lastInstallExitCode = result.exitCode
                            store.save(updated)
                        }
                        self.currentTaskID = nil
                    }
                }
            }
        }
    }

    /// 恢复前校验：文件存在；若原始文件存在则大小一致；记录了 SHA 时必须一致。
    nonisolated private static func verifyRecoveryIPA(
        path: String?,
        originalPath: String,
        expectedSHA: String
    ) -> (ok: Bool, path: String?) {
        guard let path, FileManager.default.fileExists(atPath: path) else {
            return (false, nil)
        }
        if FileManager.default.fileExists(atPath: originalPath) {
            let candidateSize = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber
            let originalSize = (try? FileManager.default.attributesOfItem(atPath: originalPath))?[.size] as? NSNumber
            if let c = candidateSize?.uint64Value, let o = originalSize?.uint64Value, c != o {
                return (false, nil)
            }
        }
        if !expectedSHA.isEmpty {
            guard let actual = try? PureSHA256.hexOfFile(at: path).lowercased(),
                  actual == expectedSHA.lowercased() else { return (false, nil) }
        }
        return (true, path)
    }

    func confirmForceInstall(taskID: String, workspace: WorkspaceItem, store: WorkspaceStore) {
        guard let task = tasks.first(where: { $0.id == taskID }) else { return }
        pendingForceTaskID = nil
        installOutput(
            task: task,
            workspace: workspace,
            store: store,
            plan: task.activePlan,
            force: true
        )
    }

    func rollback(workspace: WorkspaceItem, store: WorkspaceStore) {
        guard let path = workspace.baselineBackupIPAPath ?? workspace.lastGoodOutputIPAPath,
              FileManager.default.fileExists(atPath: path) else {
            globalMessage = "没有可回滚的基线或上一可用 IPA。"
            return
        }
        let task = TaskViewModel(workspaceId: workspace.id, state: "INSTALLING", phase: "回滚")
        task.isRunning = true
        task.appendLog("开始覆盖回滚到：\(path)")
        tasks.insert(task, at: 0)
        currentTaskID = task.id
        RootBridge.shared.installIPA(at: path, force: true) { result in
            DispatchQueue.main.async {
                task.isRunning = false
                task.installExitCode = result.exitCode
                task.installMessage = result.humanMessage
                if result.succeeded {
                    task.state = "SUCCEEDED"
                    task.appendLog("回滚覆盖安装已提交（退出码 0）。")
                    var updated = workspace
                    updated.status = .installed
                    updated.lastInstallMessage = "已回滚：\(result.humanMessage)"
                    updated.lastInstallExitCode = result.exitCode
                    store.save(updated)
                } else {
                    // 182/184 等非 0 码不得视为回滚成功；保留失败状态与人工引导。
                    let warning = (result.exitCode == 182 || result.exitCode == 184)
                    let message = warning
                        ? "\(result.humanMessage)\n安装器返回非 0 特殊码 \(result.exitCode)，未确认回滚成功；请检查图标或在 TrollStore 手动覆盖恢复。"
                        : result.humanMessage
                    task.state = "FAILED"
                    task.errorMessage = message
                    task.appendLog(message)
                    var updated = workspace
                    updated.status = .failed
                    updated.lastInstallMessage = message
                    updated.lastInstallExitCode = result.exitCode
                    store.save(updated)
                }
                self.currentTaskID = nil
            }
        }
    }

    func cancelCurrentTask() {
        guard let task = currentTask, task.isRunning else { return }
        cancelRequested = true
        transition(task, to: "CANCELLING")
        WhaleCore.cancelCurrentConversion()
        task.appendLog("正在取消转换，已生成的临时目录会保留以便重试。")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            self.transition(task, to: "CANCELLED")
            task.isRunning = false
            task.canCancel = false
            task.finishedAt = Date()
            self.currentTaskID = nil
        }
    }

    func markAvailable(taskID: String, store: WorkspaceStore, workspace: WorkspaceItem) {
        var updated = workspace
        updated.status = .available
        updated.lastInstallMessage = "用户已验证可正常打开。"
        store.save(updated)
        if let task = tasks.first(where: { $0.id == taskID }) {
            task.appendLog("用户标记：测试通过。")
        }
    }

    // MARK: - State and logs

    @MainActor private func advance(_ task: TaskViewModel, to target: String) {
        guard let current = TaskState(rawValue: task.state),
              let goal = TaskState(rawValue: target) else {
            task.appendLog("无法识别状态推进目标：\(task.state) → \(target)")
            return
        }
        guard current != goal else { return }

        var queue: [(state: TaskState, path: [TaskState])] = [(current, [])]
        var visited = Set([current])

        while !queue.isEmpty {
            let item = queue.removeFirst()
            for next in TaskState.allCases
            where !visited.contains(next) &&
                  TaskStateMachine.canTransition(from: item.state, to: next) {
                let path = item.path + [next]
                if next == goal {
                    for step in path {
                        transition(task, to: step.rawValue)
                    }
                    return
                }
                visited.insert(next)
                queue.append((state: next, path: path))
            }
        }

        task.appendLog("状态机没有从 \(current.rawValue) 前进到 \(goal.rawValue) 的合法路径；保留当前状态，不回退。")
    }

    @MainActor private func transition(_ task: TaskViewModel, to state: String) {
        guard let current = TaskState(rawValue: task.state),
              let next = TaskState(rawValue: state) else {
            task.appendLog("未知任务状态：\(task.state) → \(state)")
            return
        }

        guard TaskStateMachine.canTransition(from: current, to: next) else {
            task.appendLog("状态迁移 \(current.rawValue) → \(next.rawValue) 被状态机拒绝。")
            return
        }

        do {
            try TaskStateMachine.transition(from: current, to: next)
        } catch {
            task.appendLog("状态迁移 \(current.rawValue) → \(next.rawValue) 被状态机拒绝：\(error.localizedDescription)")
            return
        }

        task.state = state
        task.phase = state
        persistState(task)
    }

    private func persistState(_ task: TaskViewModel) {
        let directory = AppPaths.workspace(task.workspaceId)
        let url = directory.appendingPathComponent("state.json")
        let persisted = PersistedTaskState(
            taskId: task.id,
            state: TaskState(rawValue: task.state) ?? .idle,
            inputIPA: task.inputIPAPath,
            outputIPA: task.resultIPAPath ?? "",
            planJSON: task.planJSON
        )
        try? persisted.persist(to: url)
    }

    private func openLog(_ task: TaskViewModel) {
        let url = AppPaths.taskLog(task.id)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        logHandles[task.id] = try? FileHandle(forWritingTo: url)
    }

    func copyLogs(_ task: TaskViewModel) {
        UIPasteboard.general.string = task.logs.joined(separator: "\n")
    }
}
