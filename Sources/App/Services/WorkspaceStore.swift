import Foundation
import Combine

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published var workspaces: [WorkspaceItem] = []
    @Published var busyBundleId: String?
    @Published var busyMessage: String?
    @Published var lastError: String?

    private let indexURL = AppPaths.workspaces.appendingPathComponent("index.json")

    init() {
        load()
        // 启动时清理上次崩溃残留的 deb 解包临时目录/引擎临时副本。
        // 只删除明确前缀的临时项，绝不触碰 Documents/Engines/Workspaces 正式目录。
        cleanupOrphanEngineTemp()
    }

    func bootstrap() {
        load()
        reconcileFiles()
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let items = try? JSONCodec.decode([WorkspaceItem].self, from: data) else { return }
        workspaces = items.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func persistIndex() {
        try? JSONCodec.write(workspaces, to: indexURL)
    }

    private func reconcileFiles() {
        var changed = false
        for index in workspaces.indices {
            if !FileManager.default.fileExists(atPath: workspaces[index].originalIPAPath) {
                workspaces[index].lastError = "原始 IPA 已被系统清理，请重新导入；已保留插件选择与备注。"
                changed = true
            }
        }
        if changed { persistIndex() }
    }

    func workspace(id: String) -> WorkspaceItem? {
        workspaces.first { $0.id == id }
    }

    func save(_ item: WorkspaceItem) {
        var updated = item
        updated.updatedAt = Date()
        if let index = workspaces.firstIndex(where: { $0.id == updated.id }) {
            workspaces[index] = updated
        } else {
            workspaces.insert(updated, at: 0)
        }
        persistIndex()
        try? JSONCodec.write(updated, to: AppPaths.workspaceJSON(updated.id))
    }

    func delete(_ id: String, removeFiles: Bool) {
        guard let item = workspace(id: id) else { return }
        if removeFiles {
            try? FileManager.default.removeItem(atPath: AppPaths.workspace(id).path)
        }
        workspaces.removeAll { $0.id == id }
        persistIndex()
    }

    func importIPA(from source: URL) async throws -> WorkspaceItem {
        let didStart = source.startAccessingSecurityScopedResource()
        defer { if didStart { source.stopAccessingSecurityScopedResource() } }

        let workspaceID = UUID().uuidString
        let directory = AppPaths.workspace(workspaceID)
        let originalURL = directory.appendingPathComponent("original.ipa")
        try FileSecurity.copySecurityScopedURL(source, to: originalURL)

        let sha = FileSecurity.sha256(of: originalURL)
        let probeDict = WhaleCoreJSON.stringDictionary(WhaleCore.probeIPA(originalURL.path))
        let probeProtected = (probeDict["isProtectedBundleId"] as? Bool) == true
        let probeCode = (probeDict["code"] as? NSNumber)?.intValue
        let probeRawError = (probeDict["error"] as? String) ?? ""

        // 受保护目标（系统内置 App / TrollStore 本体）在解析报告前就拒绝，
        // 并清理本次刚复制进新工作区的副本（用户原始导入文件不动）。
        if probeProtected {
            try? FileManager.default.removeItem(at: directory)
            let id = (probeDict["bundleId"] as? String) ?? ""
            throw WhaleError("该应用属于系统内置 App 或受保护的 TrollStore 本体，小鲸不予转换以保护设备。\(id.isEmpty ? "" : "（Bundle ID：\(id)）")")
        }

        guard (probeDict["ok"] as? Bool) == true else {
            if let mapped = SafeCoreKitMessages.blockMessage(
                code: probeCode,
                rawError: probeRawError,
                bundleId: probeDict["bundleId"] as? String
            ) {
                throw WhaleError(mapped)
            }
            throw WhaleError(probeRawError.isEmpty
                ? "IPA 体检失败，文件可能已损坏或不是有效 IPA。"
                : probeRawError)
        }
        let report = try IPAProbeReport.from(dictionary: probeDict)
        if AppSafetyPolicy.isProtectedBundleId(report.bundleId) {
            try? FileManager.default.removeItem(at: directory)
            throw WhaleError("该应用属于系统内置 App 或受保护的 TrollStore 本体，小鲸不予转换以保护设备。（Bundle ID：\(report.bundleId)）")
        }
        let probeData = try JSONCodec.encode(report)

        if let existingIndex = workspaces.firstIndex(where: { $0.bundleId == report.bundleId && !report.bundleId.isEmpty }) {
            var existing = workspaces[existingIndex]
            let previousPluginOrder = existing.pluginOrder
            let previousSelected = existing.selectedPluginIDs
            let previousTargets = existing.targetsByPlugin
            let previousWeak = existing.weakPluginIDs
            let previousManualNote = existing.manualOverrideNote
            let previousMinOS = existing.targetMinOS
            let previousMode = existing.pendingPlan?.mode

            existing.originalIPAPath = originalURL.path
            existing.originalSHA256 = sha
            existing.baseVersion = report.version
            existing.baseBuild = report.build
            existing.baseMinOS = report.minOSPlist
            existing.probeData = probeData
            existing.status = .draft
            existing.lastError = nil
            existing.updatedAt = Date()
            existing.pluginOrder = previousPluginOrder
            existing.selectedPluginIDs = previousSelected
            existing.targetsByPlugin = previousTargets
            existing.weakPluginIDs = previousWeak
            existing.manualOverrideNote = previousManualNote
            existing.targetMinOS = previousMinOS
            existing.pendingPlan = nil
            existing.lastOutputIPAPath = nil
            existing.lastInstallMessage = nil
            save(existing)
            return existing
        }

        let item = WorkspaceItem(
            id: workspaceID,
            bundleId: report.bundleId,
            displayName: report.displayName.isEmpty ? report.executable : report.displayName,
            originalIPAPath: originalURL.path,
            originalSHA256: sha,
            baseVersion: report.version,
            baseBuild: report.build,
            baseMinOS: report.minOSPlist,
            probeData: probeData,
            status: report.cryptidCount > 0 ? .failed : .draft
        )
        save(item)
        return item
    }

    func extractInstalledApp(_ app: WCInstalledApp) async throws -> WorkspaceItem {
        busyBundleId = app.bundleId
        busyMessage = "正在从已安装 App 提取未加密 IPA…"
        defer {
            busyBundleId = nil
            busyMessage = nil
        }

        let workspaceID = UUID().uuidString
        let directory = AppPaths.workspace(workspaceID)
        let output = directory.appendingPathComponent("extracted.ipa")
        let result = RootBridge.shared.extractInstalledApp(bundleId: app.bundleId, toIpaPath: output.path)
        guard result.exitCode == 0, FileManager.default.fileExists(atPath: output.path) else {
            if result.exitCode == 180 || app.isEncrypted {
                throw WhaleError("该 App 仍受 FairPlay 加密保护（错误 180）。小鲸不会绕过解密；请导入已由你合法获得的解密 IPA。")
            }
            throw WhaleError(result.humanMessage.isEmpty ? "提取失败（退出码 \(result.exitCode)）：\(result.stderr)" : result.humanMessage)
        }
        return try await importIPA(from: output)
    }

    func ensureBaselineBackup(for item: WorkspaceItem) -> String? {
        let fileManager = FileManager.default
        let originalPath = item.originalIPAPath
        guard fileManager.fileExists(atPath: originalPath) else { return nil }
        let originalSize = fileSize(at: originalPath) ?? 0
        let sha = item.originalSHA256
        let shaPrefix = String(sha.prefix(12))

        // 已记录基线仍存在且与原文件同身份（同 inode 或大小+SHA 前缀一致）则复用，
        // 避免每次转换都做一次全量拷贝。
        if let existing = item.baselineBackupIPAPath,
           fileManager.fileExists(atPath: existing),
           isBaselineIdentity(
               existing,
               originalPath: originalPath,
               originalSize: originalSize,
               shaPrefix: shaPrefix
           ) {
            return existing
        }

        let directory = AppPaths.workspace(item.id)
        let baseline = directory.appendingPathComponent("baseline-\(shaPrefix).ipa")
        let baselinePath = baseline.path

        if fileManager.fileExists(atPath: baselinePath),
           isBaselineIdentity(
               baselinePath,
               originalPath: originalPath,
               originalSize: originalSize,
               shaPrefix: shaPrefix
           ) {
            // 已存在有效基线，直接采纳。
        } else {
            if fileManager.fileExists(atPath: baselinePath) {
                // 同名但身份不符：仅在确认位于本工作区目录内时替换。
                try? fileManager.removeItem(atPath: baselinePath)
            }
            do {
                // 优先同卷硬链接：不额外占用磁盘、瞬时完成。跨卷/不支持时降级复制。
                try fileManager.linkItem(atPath: originalPath, toPath: baselinePath)
            } catch {
                do {
                    try fileManager.copyItem(atPath: originalPath, toPath: baselinePath)
                } catch {
                    return nil
                }
            }
        }

        // 同一原始 IPA 只保留一份最近有效基线；清理同身份的多余旧副本。
        pruneDuplicateBaselines(
            in: directory,
            keepPath: baselinePath,
            protectedPaths: [item.baselineBackupIPAPath].compactMap { $0 },
            originalPath: originalPath,
            originalSize: originalSize,
            shaPrefix: shaPrefix
        )

        var updated = item
        updated.baselineBackupIPAPath = baselinePath
        save(updated)
        return baselinePath
    }

    /// 基线与原始 IPA 是否同一内容：大小一致，且同 inode 或文件名携带相同 SHA 前缀。
    private func isBaselineIdentity(
        _ baselinePath: String,
        originalPath: String,
        originalSize: UInt64,
        shaPrefix: String
    ) -> Bool {
        guard let size = fileSize(at: baselinePath), originalSize > 0, size == originalSize else {
            return false
        }
        if let baselineInode = inode(at: baselinePath),
           let originalInode = inode(at: originalPath),
           baselineInode == originalInode {
            return true
        }
        if !shaPrefix.isEmpty {
            return (baselinePath as NSString).lastPathComponent.contains(shaPrefix)
        }
        return true
    }

    /// 清理同一原始 IPA 的多余基线副本（仅删 `baseline-*.ipa` 且与当前原文件同身份者），
    /// 绝不删除正在使用的基线或其它原始 IPA 的基线。
    private func pruneDuplicateBaselines(
        in directory: URL,
        keepPath: String,
        protectedPaths: [String],
        originalPath: String,
        originalSize: UInt64,
        shaPrefix: String
    ) {
        let fileManager = FileManager.default
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else { return }

        let originalInode = inode(at: originalPath)
        let protected = Set(protectedPaths + [keepPath])

        for url in contents {
            let name = url.lastPathComponent
            guard name.hasPrefix("baseline-"), name.hasSuffix(".ipa") else { continue }
            let path = url.path
            guard !protected.contains(path) else { continue }
            guard let size = fileSize(at: path), originalSize > 0, size == originalSize else { continue }

            let sameInode = originalInode != nil && inode(at: path) == originalInode
            let sameSHA = !shaPrefix.isEmpty && name.contains(shaPrefix)
            guard sameInode || sameSHA else { continue }

            try? fileManager.removeItem(at: url)
        }
    }

    private func fileSize(at path: String) -> UInt64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let number = attributes[.size] as? NSNumber else { return nil }
        return number.uint64Value
    }

    private func inode(at path: String) -> UInt64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let number = attributes[.systemFileNumber] as? NSNumber else { return nil }
        return number.uint64Value
    }

    /// 卷容量信息（systemFreeSize / systemSize），用于安全磁盘预算。
    private func volumeInfo(for path: String) -> (free: UInt64, total: UInt64)? {
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: path),
              let free = (attributes[.systemFreeSize] as? NSNumber)?.uint64Value,
              let total = (attributes[.systemSize] as? NSNumber)?.uint64Value,
              total > 0 else { return nil }
        return (free, total)
    }

    private func inputBytes(for item: WorkspaceItem) -> UInt64 {
        let size = (try? URL(fileURLWithPath: item.originalIPAPath)
            .resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return UInt64(max(0, size))
    }

    /// 转换前磁盘安全预检：峰值 input*4+512MiB，外加硬底线 max(8GiB, 总容量/10)。
    /// 不足时抛出中文错误，说明覆盖写入失败 178 / 系统存储耗尽风险。
    func assertConversionDiskSpace(for item: WorkspaceItem) throws {
        let input = inputBytes(for: item)
        let candidatePaths = [
            AppPaths.workspace(item.id).path,
            NSHomeDirectory(),
            AppPaths.temp.path
        ]
        var worst: ConversionDiskDecision?
        for path in candidatePaths {
            guard let volume = volumeInfo(for: path) else { continue }
            let decision = SafeDiskPolicy.conversionDecision(
                inputBytes: input,
                freeBytes: volume.free,
                totalVolumeBytes: volume.total
            )
            if worst == nil || !decision.ok { worst = decision }
            if !decision.ok { break }
        }
        guard let decision = worst, !decision.ok else { return }
        throw WhaleError(decision.message)
    }

    func availableDiskBytes(for item: WorkspaceItem) -> Int64? {
        let directory = URL(fileURLWithPath: AppPaths.workspace(item.id).path)
        return FileSecurity.availableBytes(at: directory)
    }

    /// 转换建议预留空间（峰值 + 安全底线）；取不到卷信息时回退旧的经验估算。
    func diskRequirement(for item: WorkspaceItem) -> Int64 {
        let input = inputBytes(for: item)
        let volume = volumeInfo(for: AppPaths.workspace(item.id).path)
            ?? volumeInfo(for: NSHomeDirectory())
        if let volume,
           let budget = AppSafetyPolicy.conversionDiskBudget(
               inputBytes: input,
               totalVolumeBytes: volume.total
           ) {
            return Int64(clamping: budget.requiredFreeBytes)
        }
        let size = Int64(input)
        let estimate = item.estimatedDiskBytes
        return max(size * 3 + 500_000_000, estimate)
    }

    /// 清理 App 临时目录中明确属于自身的残留解包目录/引擎临时 deb。
    /// 仅操作 AppPaths.temp，跳过当前运行任务使用的路径，不触碰正式目录与成品 IPA。
    func cleanupOrphanEngineTemp(activeTempPaths: [String] = []) {
        let fileManager = FileManager.default
        let temp = AppPaths.temp
        guard let contents = try? fileManager.contentsOfDirectory(
            at: temp,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return }

        for url in contents {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            guard SafeTempCleanup.isOrphanTempItem(
                atPath: url.path,
                isDirectory: isDirectory.boolValue,
                activeTempPaths: activeTempPaths
            ) else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    // MARK: - Recommendation and manual adjustments

    @discardableResult
    func generateRecommendation(for item: WorkspaceItem, appState: AppState, enginePath: String?) -> CompatibilityPlan? {
        guard let report = item.probe else { return nil }
        let archive = CompatibilityArchive(directory: AppPaths.archives)
        var plan = RecommendationEngine.recommend(
            report: report,
            plugins: appState.plugins,
            preferences: appState.preferences,
            archive: archive
        )
        plan = applyManualSelection(to: plan, item: item, plugins: appState.plugins)
        if let target = item.targetMinOS, !target.isEmpty {
            plan.targetMinOS = target
        }
        if let modify = item.modifyMachOMinOS { plan.modifyMachOMinOS = modify }
        if let experimental = item.allowExperimentalHighMinOS { plan.allowExperimentalHighMinOS = experimental }
        if !item.bundleIdMode.isEmpty { plan.bundleIdMode = item.bundleIdMode }
        if !item.siblingBundleId.isEmpty { plan.siblingBundleId = item.siblingBundleId }
        if !item.unknownExtensionPolicy.isEmpty { plan.unknownExtensionPolicy = item.unknownExtensionPolicy }
        plan.stripGetTaskAllow = item.stripGetTaskAllow
        plan.stripPlatformApplication = item.stripPlatformApplication
        plan.stripRunUnsignedCode = item.stripRunUnsignedCode
        plan.stripRestrictedIOS15 = item.stripRestrictedIOS15

        var updated = item
        updated.pendingPlan = plan
        updated.status = .planReady
        save(updated)
        return plan
    }

    func applyManualSelection(to plan: CompatibilityPlan, item: WorkspaceItem, plugins: [PluginItem]) -> CompatibilityPlan {
        var updated = plan
        let orderedIDs = item.pluginOrder.isEmpty ? item.selectedPluginIDs : item.pluginOrder
        let planned = orderedIDs.enumerated().compactMap { index, pluginID -> PlannedPlugin? in
            guard let plugin = plugins.first(where: { $0.id == pluginID }) else { return nil }
            let targets = item.targetsByPlugin[pluginID]?.isEmpty == false ? item.targetsByPlugin[pluginID]! : defaultTargets(for: plugin)
            var sim: [String: String]?
            if plugin.behaviorTags.contains("versionSimulation") {
                sim = [
                    "Enabled": "1",
                    "Version": item.targetMinOS ?? "17.0",
                    "Build": "",
                    "Model": "",
                    "DeviceName": ""
                ]
            }
            return PlannedPlugin(
                pluginId: plugin.id,
                pluginName: plugin.name,
                sourcePath: plugin.filePath,
                sha256: plugin.sha256,
                kind: plugin.kind,
                targets: targets,
                weak: item.weakPluginIDs.contains(pluginID),
                order: index,
                simConfig: sim
            )
        }
        if !planned.isEmpty {
            updated.plugins = planned
        }
        return updated
    }

    private func defaultTargets(for plugin: PluginItem) -> [String] {
        if plugin.kind == "framework" { return ["main"] }
        return ["main"]
    }

    func updateManualSetting(_ item: WorkspaceItem, mutate: (inout WorkspaceItem) -> Void) {
        var updated = item
        mutate(&updated)
        updated.status = .draft
        save(updated)
    }

    func restoreRecommendedPlan(for item: WorkspaceItem, appState: AppState) {
        var reset = item
        reset.selectedPluginIDs = []
        reset.pluginOrder = []
        reset.weakPluginIDs = []
        reset.targetsByPlugin = [:]
        reset.targetMinOS = nil
        reset.modifyMachOMinOS = nil
        reset.allowExperimentalHighMinOS = nil
        reset.bundleIdMode = "keep"
        reset.siblingBundleId = ""
        reset.unknownExtensionPolicy = "remove"
        reset.manualOverrideNote = ""
        reset.pendingPlan = nil
        save(reset)
        generateRecommendation(for: reset, appState: appState, enginePath: nil)
    }

    func corePlanJSON(for item: WorkspaceItem, enginePath: String, helperPath: String) throws -> String {
        guard let plan = item.pendingPlan else { throw WhaleError("还没有推荐方案，请先生成推荐。") }
        let resolver = Dictionary(uniqueKeysWithValues: appStatePluginPaths(for: item))
        return try plan.toCorePlanJSON(
            pluginPathResolver: resolver,
            enginePackPath: enginePath,
            patchHelperPath: helperPath,
            workSubdirName: "convert-work"
        )
    }

    private func appStatePluginPaths(for item: WorkspaceItem) -> [(String, String)] {
        item.pendingPlan?.plugins.map { ($0.pluginId, $0.sourcePath) } ?? []
    }
}

@MainActor
final class HistoryService {
    static let shared = HistoryService()
    private let store = HistoryStore(
        fileURL: AppPaths.history.appendingPathComponent("history.json")
    )

    func record(
        workspace: WorkspaceItem,
        task: TaskViewModel,
        planJSON: String,
        compatibilityPlan: CompatibilityPlan? = nil,
        inputSHA: String?,
        outputSHA: String?,
        installExitCode: Int32?,
        success: Bool,
        note: String
    ) {
        let planDataJSON = compatibilityPlan.flatMap { try? $0.encodedPlanJSON() }
        let entry = HistoryEntry(
            id: task.id,
            bundleId: workspace.bundleId,
            name: workspace.displayName,
            inputSHA256: inputSHA ?? workspace.originalSHA256,
            outputSHA256: outputSHA ?? "",
            mode: workspace.pendingPlan?.mode.rawValue ?? "unknown",
            engineId: UserDefaults.standard.string(forKey: "WhaleCompat.activeEngineId.v1") ?? "",
            pluginSHA256s: workspace.pendingPlan?.plugins.map(\.sha256) ?? [],
            planJSON: planJSON,
            planDataJSON: planDataJSON,
            corePlanJSON: planJSON,
            startedAt: task.startedAt,
            durationSec: task.duration,
            status: success ? "SUCCEEDED" : "FAILED",
            installExitCode: installExitCode.map(Int.init),
            outputIPAPath: task.resultIPAPath ?? "",
            logFilePath: AppPaths.taskLog(task.id).path,
            note: note
        )
        store.upsert(entry)

        let archive = CompatibilityArchive(directory: AppPaths.archives)
        archive.recordOutcome(
            bundleId: workspace.bundleId,
            versionKey: "\(workspace.baseVersion)+\(workspace.baseBuild)",
            mode: workspace.pendingPlan?.mode.rawValue ?? "",
            pluginSHA256s: workspace.pendingPlan?.plugins.map(\.sha256) ?? [],
            success: success,
            note: note
        )
    }

    func entries() -> [HistoryEntry] {
        store.allEntries()
    }

    func lastSuccessfulPlan(for bundleId: String) -> CompatibilityPlan? {
        store.lastSuccessfulPlan(forBundleId: bundleId)
    }
}
