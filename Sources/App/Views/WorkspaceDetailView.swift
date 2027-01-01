import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceDetailView: View {
    let workspaceID: String
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var coordinator: ConversionCoordinator
    @EnvironmentObject var engineManager: EnginePackManager

    @State private var draft: WorkspaceItem = WorkspaceItem(bundleId: "", displayName: "", originalIPAPath: "", originalSHA256: "")
    @State private var loaded = false
    @State private var showingPluginPicker = false
    @State private var showingForceConfirm = false
    @State private var showingCancelConfirm = false
    @State private var showingRollbackConfirm = false
    @State private var showingDeleteConfirm = false
    @State private var showingCrashImporter = false
    @State private var showingShareOutput = false
    @State private var exportInfoURL: URL?
    @State private var crashDiagnostics = DiagnosticsService()
    @State private var toast: String?

    private var task: TaskViewModel? { coordinator.task(for: workspaceID) }
    private var report: IPAProbeReport? { draft.probe }
    private var plan: CompatibilityPlan? { draft.pendingPlan }

    private var navigationShell: some View {
        NavigationView {
            if loaded {
                ScrollView {
                    VStack(spacing: 16) {
                        statusCard
                        if draft.isEncrypted { encryptedCard }
                        reportCard
                        recommendationCard
                        executeCard
                        advancedCard
                        fallbackCard
                        runCard
                        resultCard
                        crashCard
                        dangerCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 40)
                }
            } else {
                ProgressView("正在读取工作区…")
            }
        }
        .navigationTitle(draft.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("恢复小鲸推荐", systemImage: "wand.and.stars") { restoreRecommendation() }
                    Button("导出工作区信息", systemImage: "square.and.arrow.up") { exportWorkspaceInfo() }
                    Button("删除工作区草稿", role: .destructive, systemImage: "trash") { showingDeleteConfirm = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear(perform: load)
        .sheet(isPresented: $showingPluginPicker) {
            PluginPickerSheet(draft: $draft, plugins: appState.plugins) {
                syncManualPlan()
                persist()
            }
        }
    }

    var body: some View {
        navigationShell
        .confirmationDialog("覆盖同名应用？", isPresented: $showingForceConfirm, titleVisibility: .visible) {
            Button("推荐：共存分身试装") {
                coordinator.pendingForceTaskID = nil
                startSiblingRun()
            }
            Button("仍要直接覆盖", role: .destructive) {
                if let task, let current = store.workspace(id: workspaceID) {
                    coordinator.confirmForceInstall(taskID: task.id, workspace: current, store: store)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            VStack(alignment: .leading, spacing: 8) {
                Text("系统返回 171：设备上已有同 Bundle ID 的应用。")
                Text("推荐优先选择「共存分身试装」：生成独立的 .whale Bundle ID，不覆盖原版，也不影响原应用数据。")
                Text("若选择直接覆盖普通第三方 App，可能覆盖该应用的本地数据，请先确认已备份重要内容。系统内置 App 或 TrollStore 本体受保护，官方安装器会直接拦截（错误 179/207），不会被强制覆盖。")
            }
        }
        .onChange(of: coordinator.pendingForceTaskID) { pendingID in
            if pendingID != nil { showingForceConfirm = true }
        }
        .confirmationDialog("取消当前转换？", isPresented: $showingCancelConfirm) {
            Button("取消转换", role: .destructive) { coordinator.cancelCurrentTask() }
            Button("继续等待", role: .cancel) {}
        } message: {
            Text("取消后已解包的临时文件会保留，你可以稍后一键重试；不会影响原始 IPA。")
        }
        .confirmationDialog("回滚到上一可用版本？", isPresented: $showingRollbackConfirm) {
            Button("确认覆盖回滚", role: .destructive) {
                if let current = store.workspace(id: workspaceID) { coordinator.rollback(workspace: current, store: store) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            VStack(alignment: .leading, spacing: 8) {
                Text("小鲸会用转换前基线或最近验证成功的 IPA 覆盖安装，不会卸载应用，也不会主动删除数据容器。")
                Text("数据库/偏好 schema 不兼容警示：若新版本已写入新版数据结构，直接回滚旧版本可能导致读取异常或数据丢失。回滚仅通过覆盖安装旧版本进行，绝不卸载，不会主动删除数据容器；重要数据请先自行备份。")
                    .bold()
                    .foregroundStyle(.orange)
            }
        }
        .confirmationDialog("删除这个工作区？", isPresented: $showingDeleteConfirm) {
            Button("删除草稿并保留原 IPA", role: .destructive) {
                store.delete(workspaceID, removeFiles: false)
            }
            Button("删除草稿和工作区文件", role: .destructive) {
                store.delete(workspaceID, removeFiles: true)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除工作区会移除草稿、日志、输出与基线副本；原始导入文件的处理取决于你选择的删除范围。")
        }
        .fileImporter(isPresented: $showingCrashImporter, allowedContentTypes: [UTType(filenameExtension: "ips") ?? .data, .data], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { crashDiagnostics.importCrashLog(from: url) }
        }
        .sheet(isPresented: $showingShareOutput) {
            if let url = exportInfoURL { ShareSheet(items: [url]) }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.caption)
                    .padding(10)
                    .background(.black.opacity(0.78))
                    .foregroundColor(.white)
                    .cornerRadius(12)
                    .padding(.bottom, 20)
                    .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.toast = nil } }
            }
        }
    }

    private func load() {
        if let item = store.workspace(id: workspaceID) {
            draft = item
        }
        loaded = true
        if draft.pendingPlan == nil && report != nil {
            _ = store.generateRecommendation(for: draft, appState: appState, enginePath: engineManager.activeEnginePath)
            draft = store.workspace(id: workspaceID) ?? draft
        }
    }

    private func persist() {
        store.save(draft)
    }

    private func syncManualPlan() {
        guard var current = draft.pendingPlan else { return }
        current = store.applyManualSelection(to: current, item: draft, plugins: appState.plugins)
        draft.pendingPlan = current
        persist()
    }

    private func restoreRecommendation() {
        store.restoreRecommendedPlan(for: draft, appState: appState)
        draft = store.workspace(id: workspaceID) ?? draft
        toast = "已恢复小鲸推荐，并保留原始底包。"
    }

    // MARK: Cards

    private var statusCard: some View {
        WhaleCard {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14).fill(Color.whalePrimary.opacity(0.14)).frame(width: 54, height: 54)
                    Text(String(draft.displayName.prefix(1)).uppercased()).font(.title2.bold()).foregroundColor(.whalePrimaryDark)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(draft.displayName).font(.headline)
                    Text(draft.bundleId).font(.caption).foregroundColor(.secondary)
                    HStack(spacing: 8) {
                        StatusPill(draft.status.rawValue, color: draft.status.color)
                        StatusPill(WhaleModeUI.title(draft.pendingPlan?.mode ?? .hybrid), color: .whalePrimary)
                    }
                }
                Spacer()
            }
            LabeledRow(title: "版本", value: draft.displayVersion)
            LabeledRow(title: "系统要求", value: draft.targetDescription)
            LabeledRow(title: "SHA-256", value: Formatters.shaPrefix(draft.originalSHA256, length: 24), copyable: true)
        }
    }

    private var encryptedCard: some View {
        WhaleCard {
            HStack(spacing: 12) {
                Image(systemName: "lock.fill").font(.title2).foregroundColor(.whaleRisk)
                VStack(alignment: .leading, spacing: 5) {
                    Text("检测到 FairPlay 加密").font(.headline)
                    Text("加密 App 不能直接注入或重签。小鲸不会绕过解密；请使用你合法拥有且已解密的 IPA。")
                        .font(.subheadline).foregroundColor(.secondary)
                }
            }
        }
    }

    private var reportCard: some View {
        let requirement = store.diskRequirement(for: draft)
        return WhaleCard(title: "体检报告", systemImage: "stethoscope") {
            if let report {
                VStack(alignment: .leading, spacing: 10) {
                    LabeledRow(title: "SDK", value: report.sdkVersion.isEmpty ? "未知" : report.sdkVersion)
                    LabeledRow(title: "原 minOS", value: report.minOSPlist)
                    LabeledRow(title: "Mach-O", value: report.minOSMachOMax.isEmpty ? "未知" : report.minOSMachOMax)
                    if report.minOSPlist != report.minOSMachOMax && !report.minOSMachOMax.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.whaleWarn)
                            Text("Plist 与 Mach-O 最低系统版本不一致，转换时会同步统一。").font(.caption).foregroundColor(.whaleWarn)
                        }
                    }
                    LabeledRow(title: "架构", value: report.archs.joined(separator: ", "))
                    LabeledRow(title: "加密文件", value: "\(report.cryptidCount) 个")
                    LabeledRow(title: "扩展", value: report.extensions.isEmpty ? "无" : report.extensions.map(\.path).joined(separator: "\n"))
                    ForEach(highRiskExtensions(in: report), id: \.path) { ext in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("高危扩展（键盘/凭证/VPN/文件提供等）禁止注入，将由 CoreKit 拦截：\(ext.path)")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    LabeledRow(title: "内嵌框架", value: report.embeddedFrameworks.isEmpty ? "无" : report.embeddedFrameworks.joined(separator: "\n"))
                    if !featureTags.isEmpty {
                        FlowTags(tags: featureTags)
                    }
                    HStack {
                        Text("转换建议预留（含安全底线）").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        Text(Formatters.bytes(store.diskRequirement(for: draft))).font(.caption.bold())
                    }
                    if let available = store.availableDiskBytes(for: draft) {
                        HStack {
                            Text("当前可用").font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Text(Formatters.bytes(available)).font(.caption.bold()).foregroundColor(available < requirement ? Color.whaleRisk : Color.whaleGood)
                        }
                        if available < requirement {
                            SecondaryButton("清理临时转换缓存") {
                                AppPaths.clearTemp()
                                toast = "临时缓存已清理；原始 IPA、工作区和插件库未删除。"
                            }
                        }
                    }
                }
            } else {
                Text("尚未生成体检数据。").foregroundColor(.secondary)
            }
        }
    }

    private var featureTags: [String] {
        guard let flags = report?.featureFlags else { return [] }
        let mirror = Mirror(reflecting: flags)
        return mirror.children.compactMap { child in
            guard let key = child.label, let value = child.value as? Bool, value else { return nil }
            return humanReadableFeature(key)
        }
    }

    private var recommendationCard: some View {
        WhaleCard(title: "小鲸推荐方案", systemImage: "sparkles") {
            if let plan {
                HStack(spacing: 14) {
                    ConfidenceRing(value: plan.confidence)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(WhaleModeUI.title(plan.mode)).font(.headline)
                        Text("将注入 \(plan.plugins.count) 个插件；安装策略：\(installStrategyText(plan.recommendedInstallStrategy))。")
                            .font(.subheadline).foregroundColor(.secondary)
                        if !plan.warnings.isEmpty {
                            Text(plan.warnings.first ?? "").font(.caption).foregroundColor(.whaleWarn)
                        }
                    }
                    Spacer()
                }
                ForEach(plan.reasons, id: \.title) { reason in
                    ReasonRow(reason: reason)
                }
            } else {
                VStack(spacing: 10) {
                    Text("还没有推荐方案。").font(.subheadline).foregroundColor(.secondary)
                    SecondaryButton("立即生成推荐") {
                        _ = store.generateRecommendation(for: draft, appState: appState, enginePath: engineManager.activeEnginePath)
                        draft = store.workspace(id: workspaceID) ?? draft
                    }
                }
            }
        }
    }

    private func installStrategyText(_ strategy: String) -> String {
        switch strategy {
        case "trySiblingFirst": return "先分身试跑，不碰原 App"
        case "exportOnly": return "仅导出，不自动安装"
        default: return "可直接覆盖安装"
        }
    }

    private var executeCard: some View {
        WhaleCard(title: "全自动执行", systemImage: "bolt.fill") {
            if task?.isRunning == true {
                PrimaryButton("正在执行，请查看下方进度", systemImage: "hourglass") {}
                    .disabled(true)
                SecondaryButton("取消任务", systemImage: "stop.circle") { showingCancelConfirm = true }
            } else {
                if plan?.recommendedInstallStrategy == "trySiblingFirst" && !appState.preferences.preferDirectInstall {
                    PrimaryButton("先试分身安装（不碰原 App）", systemImage: "square.on.square") {
                        startSiblingRun()
                    }
                    SecondaryButton("直接正式覆盖安装", systemImage: "arrow.triangle.2.circlepath") {
                        startDirectRun()
                    }
                } else {
                    PrimaryButton(appState.preferences.autoPilotEnabled ? "一键完成推荐、转换、校验与安装" : "按当前配置开始转换", systemImage: "wand.and.stars") {
                        startDirectRun()
                    }
                    if plan?.recommendedInstallStrategy == "trySiblingFirst" {
                        SecondaryButton("改为先试分身", systemImage: "square.on.square") { startSiblingRun() }
                    }
                }
                Text("当前模式：\(WhaleModeUI.title(draft.pendingPlan?.mode ?? .hybrid))；目标 minOS：\(draft.targetMinOS ?? "自动")；插件：\(draft.selectedPluginIDs.count) 个。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func startDirectRun() {
        draft.bundleIdMode = "keep"
        persist()
        coordinator.startAutoRun(workspace: draft, store: store, appState: appState, engineManager: engineManager)
    }

    private func startSiblingRun() {
        draft.bundleIdMode = "sibling"
        if draft.siblingBundleId.isEmpty {
            draft.siblingBundleId = "\(draft.bundleId).whalecompat"
        }
        persist()
        coordinator.startAutoRun(workspace: draft, store: store, appState: appState, engineManager: engineManager)
    }

    /// 命中高危扩展点（键盘/凭证/VPN/文件提供等）的条目，用于橙色拦截提示。
    private func highRiskExtensions(in report: IPAProbeReport) -> [ProbeExtension] {
        report.extensions.filter { ext in
            let key = ext.pointIdentifier.isEmpty ? ext.path : ext.pointIdentifier
            return AppSafetyPolicy.isHighRiskExtensionPoint(key)
        }
    }

    private var advancedCard: some View {
        WhaleCard(title: "模式与高级微调", systemImage: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 14) {
                Picker("兼容模式", selection: modeBinding) {
                    Text(WhaleModeUI.title(.encore)).tag(ConversionMode.encore)
                    Text(WhaleModeUI.title(.directInject)).tag(ConversionMode.directInject)
                    Text(WhaleModeUI.title(.hybrid)).tag(ConversionMode.hybrid)
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 8) {
                    Text("目标最低系统版本").font(.subheadline.weight(.semibold))
                    HStack {
                        TextField("留空则由小鲸自动选择", text: targetMinOSBinding)
                            .textFieldStyle(.roundedBorder)
                        Button("自动") { draft.targetMinOS = nil; persist() }
                            .font(.caption)
                    }
                    Toggle("同步修改所有 Mach-O 的 minOS", isOn: boolBinding(\.modifyMachOMinOS, default: true))
                    Toggle("允许实验性 minOS ≥ 26", isOn: boolBinding(\.allowExperimentalHighMinOS, default: false))
                }

                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("注入插件").font(.subheadline.weight(.semibold))
                        Spacer()
                        Button("选择/排序") { showingPluginPicker = true }
                            .font(.caption.bold())
                    }
                    if draft.selectedPluginIDs.isEmpty {
                        Text("尚未手动选择；小鲸会使用推荐计划中的插件。").font(.caption).foregroundColor(.secondary)
                    } else {
                        ForEach(draft.pluginOrder, id: \.self) { id in
                            if let plugin = appState.plugins.first(where: { $0.id == id }) {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(plugin.name).font(.caption.weight(.semibold))
                                        Text(targetSummary(pluginID: id)).font(.caption2).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if draft.weakPluginIDs.contains(id) {
                                        StatusPill("弱加载", color: .whaleWarn)
                                    }
                                }
                                .padding(9)
                                .background(Color.whalePrimary.opacity(0.07))
                                .cornerRadius(10)
                            }
                        }
                    }
                }

                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("安装与 Bundle ID").font(.subheadline.weight(.semibold))
                    Picker("Bundle ID 策略", selection: bundleModeBinding) {
                        Text("保持原 ID").tag("keep")
                        Text("分身共存").tag("sibling")
                    }
                    .pickerStyle(.segmented)
                    if draft.bundleIdMode == "sibling" {
                        TextField("分身 Bundle ID", text: siblingBinding)
                            .textFieldStyle(.roundedBorder)
                    }
                    Picker("未知扩展", selection: extensionPolicyBinding) {
                        Text("移除未知扩展").tag("remove")
                        Text("保留未知扩展").tag("keep")
                    }
                    .pickerStyle(.segmented)
                }

                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("权限清洗").font(.subheadline.weight(.semibold))
                    Toggle("移除 get-task-allow", isOn: $draft.stripGetTaskAllow)
                    Toggle("移除 platform-application", isOn: $draft.stripPlatformApplication)
                    Toggle("移除 run-unsigned-code", isOn: $draft.stripRunUnsignedCode)
                    Toggle("移除 iOS 15 禁用调试权限", isOn: $draft.stripRestrictedIOS15)
                }

                if !draft.manualOverrideNote.isEmpty {
                    Text("已手动微调：\(draft.manualOverrideNote)")
                        .font(.caption)
                        .foregroundColor(.whaleWarn)
                }
                SecondaryButton("恢复小鲸推荐") { restoreRecommendation() }
            }
        }
    }

    private func targetSummary(pluginID: String) -> String {
        let targets = draft.targetsByPlugin[pluginID] ?? ["main"]
        return targets.map { targetName($0) }.joined(separator: "、")
    }

    private func targetName(_ target: String) -> String {
        if target == "main" { return "主程序" }
        if target.hasPrefix("appex:") { return "扩展：" + String(target.dropFirst(6)) }
        if target.hasPrefix("framework:") { return "框架：" + String(target.dropFirst(10)) }
        return target
    }

    private var modeBinding: Binding<ConversionMode> {
        Binding(
            get: { draft.pendingPlan?.mode ?? .hybrid },
            set: { newValue in
                if var plan = draft.pendingPlan {
                    plan.mode = newValue
                    draft.pendingPlan = plan
                }
                persist()
            }
        )
    }

    private var targetMinOSBinding: Binding<String> {
        Binding(get: { draft.targetMinOS ?? "" }, set: { draft.targetMinOS = $0.isEmpty ? nil : $0; persist() })
    }

    private var siblingBinding: Binding<String> {
        Binding(get: { draft.siblingBundleId }, set: { draft.siblingBundleId = $0; persist() })
    }

    private var bundleModeBinding: Binding<String> {
        Binding(get: { draft.bundleIdMode }, set: { draft.bundleIdMode = $0; persist() })
    }

    private var extensionPolicyBinding: Binding<String> {
        Binding(get: { draft.unknownExtensionPolicy }, set: { draft.unknownExtensionPolicy = $0; persist() })
    }

    private func boolBinding(_ keyPath: WritableKeyPath<WorkspaceItem, Bool?>, default value: Bool) -> Binding<Bool> {
        Binding(
            get: { draft[keyPath: keyPath] ?? value },
            set: { draft[keyPath: keyPath] = $0; persist() }
        )
    }

    private var fallbackCard: some View {
        WhaleCard(title: "失败自动回退链", systemImage: "arrow.uturn.backward.circle") {
            if let chain = plan?.fallbackChain, !chain.isEmpty {
                ForEach(Array(chain.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(index + 1)")
                            .font(.caption.bold())
                            .frame(width: 22, height: 22)
                            .background(Color.whalePrimary.opacity(0.14))
                            .foregroundColor(.whalePrimaryDark)
                            .clipShape(Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(step.title).font(.subheadline.weight(.semibold))
                            Text(step.reason).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                Text("若转换、签名或硬门禁失败，小鲸会按顺序应用备选参数；可在设置中关闭自动尝试。")
                    .font(.caption2).foregroundColor(.secondary)
            } else {
                Text("当前计划没有额外回退方案；失败时会保留完整日志，你可以手动调整模式、rpath 或插件后重试。")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private var runCard: some View {
        WhaleCard(title: "执行进度与日志", systemImage: "terminal") {
            if let task {
                VStack(alignment: .leading, spacing: 12) {
                    StepBar(state: task.state, progress: task.progressPercent)
                    ProgressView(value: task.progressPercent / 100).tint(.whalePrimary)
                    HStack {
                        Text(task.currentStage).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(Int(task.progressPercent))%").font(.caption).foregroundColor(.secondary)
                    }
                    if !task.fallbackAttempts.isEmpty {
                        ForEach(task.fallbackAttempts, id: \.self) { attempt in
                            Label(attempt, systemImage: "arrow.uturn.backward")
                                .font(.caption).foregroundColor(.whaleWarn)
                        }
                    }
                    ScrollView {
                        Text(task.logs.joined(separator: "\n"))
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .frame(height: 190)
                    .background(Color.black.opacity(0.82))
                    .foregroundColor(Color(red: 0.78, green: 0.95, blue: 0.84))
                    .cornerRadius(12)
                    HStack {
                        Button("复制日志") { coordinator.copyLogs(task) }
                            .font(.caption)
                        Spacer()
                        if task.canInstall && !task.isRunning {
                            Button("重试安装") { coordinator.installOutput(task: task, workspace: draft, store: store, force: false) }
                                .font(.caption.bold())
                        }
                    }
                    if let error = task.errorMessage {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("需要处理", systemImage: "exclamationmark.octagon.fill").foregroundColor(.whaleRisk)
                            Text(error).font(.caption).foregroundColor(.whaleRisk)
                        }
                        .padding(10).background(Color.whaleRisk.opacity(0.09)).cornerRadius(10)
                    }
                }
            } else {
                Text("尚未开始转换。点击上方一键执行后，这里会显示阶段、进度和完整日志。")
                    .font(.subheadline).foregroundColor(.secondary)
            }
        }
    }

    private var resultCard: some View {
        Group {
            if let task, task.resultIPAPath != nil || task.installMessage != nil {
                WhaleCard(title: "产出与安装", systemImage: "checkmark.seal.fill") {
                    if let path = task.resultIPAPath {
                        LabeledRow(title: "输出", value: path)
                        LabeledRow(title: "SHA-256", value: task.outputSHA256 ?? "计算中", copyable: true)
                        if let size = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey]).fileSize {
                            LabeledRow(title: "大小", value: Formatters.bytes(Int64(size)))
                        }
                    }
                    if let message = task.installMessage {
                        Text(message).font(.subheadline).foregroundColor(.whaleGood)
                    }
                    HStack(spacing: 10) {
                        ShareButton(url: URL(fileURLWithPath: task.resultIPAPath ?? draft.lastOutputIPAPath ?? ""))
                            .disabled(task.resultIPAPath == nil)
                        Button("用巨魔打开") {
                            if let path = task.resultIPAPath ?? draft.lastOutputIPAPath {
                                _ = RootBridge.shared.openInTrollStore(ipaPath: path)
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    HStack(spacing: 10) {
                        SecondaryButton("我测试过：可用") {
                            coordinator.markAvailable(taskID: task.id, store: store, workspace: draft)
                        }
                        SecondaryButton("闪退？导入崩溃日志") { showingCrashImporter = true }
                    }
                    if draft.baselineBackupIPAPath != nil || draft.lastGoodOutputIPAPath != nil {
                        SecondaryButton("回滚到上一可用版本") { showingRollbackConfirm = true }
                    }
                }
            }
        }
    }

    private var crashCard: some View {
        WhaleCard(title: "崩溃自动修复", systemImage: "bug") {
            if let diagnosis = crashDiagnostics.diagnosis {
                VStack(alignment: .leading, spacing: 10) {
                    Label(diagnosis.summaryZH, systemImage: "exclamationmark.triangle.fill")
                        .font(.headline).foregroundColor(.whaleWarn)
                    Text(diagnosis.detailZH).font(.subheadline).foregroundColor(.secondary)
                    if let matched = diagnosis.matchedLibraryOrSymbol {
                        Text(matched)
                            .font(.system(.caption, design: .monospaced))
                            .padding(8)
                            .background(Color.black.opacity(0.08))
                            .cornerRadius(8)
                    }
                    ForEach(crashDiagnostics.repairActions(for: diagnosis, workspaces: store.workspaces)) { action in
                        Button {
                            crashDiagnostics.selectedWorkspaceID = draft.id
                            crashDiagnostics.applyRepair(
                                action: action.action,
                                workspaceStore: store,
                                coordinator: coordinator,
                                appState: appState,
                                engineManager: engineManager
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(action.title).font(.subheadline.weight(.bold))
                                Text(action.detail).font(.caption).foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.whalePrimary.opacity(0.08))
                            .cornerRadius(10)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("如果安装后闪退，可从「设置 → 隐私与安全性 → 分析与改进 → 分析数据」导出 .ips 日志。")
                        .font(.caption).foregroundColor(.secondary)
                    SecondaryButton("导入崩溃日志 (.ips)") { showingCrashImporter = true }
                }
            }
        }
    }

    private var dangerCard: some View {
        WhaleCard(title: "数据与备份", systemImage: "archivebox") {
            if let baseline = draft.baselineBackupIPAPath {
                LabeledRow(title: "基线", value: baseline)
            } else {
                Text("开始转换或覆盖前，小鲸会自动保存原始 IPA 作为基线。").font(.caption).foregroundColor(.secondary)
            }
            if let lastGood = draft.lastGoodOutputIPAPath {
                LabeledRow(title: "上次可用", value: lastGood)
            }
            Button(role: .destructive) { showingDeleteConfirm = true } label: {
                Label("删除工作区草稿", systemImage: "trash")
            }
        }
    }

    private func exportWorkspaceInfo() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(draft) else { return }
        let url = AppPaths.temp.appendingPathComponent("\(draft.bundleId).workspace.json")
        try? data.write(to: url, options: .atomic)
        exportInfoURL = url
        showingShareOutput = true
    }
}

struct ConfidenceRing: View {
    let value: Double
    var body: some View {
        ZStack {
            Circle().stroke(Color.gray.opacity(0.18), lineWidth: 8)
            Circle()
                .trim(from: 0, to: max(0.02, min(1, value)))
                .stroke(value > 0.75 ? Color.whaleGood : value > 0.45 ? Color.whaleWarn : Color.whaleRisk, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(Int(value * 100))%")
                .font(.caption.bold())
        }
        .frame(width: 58, height: 58)
    }
}

struct ReasonRow: View {
    let reason: PlanReason
    var color: Color {
        switch reason.severity {
        case "good": return .whaleGood
        case "warn": return .whaleWarn
        case "risk": return .whaleRisk
        default: return .whalePrimary
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: reason.severity == "risk" ? "exclamationmark.octagon.fill" : reason.severity == "warn" ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(color)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(reason.title).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(Int(reason.confidence * 100))%").font(.caption2).foregroundColor(.secondary)
                }
                Text(reason.detail).font(.caption).foregroundColor(.secondary)
            }
        }
        .padding(10)
        .background(color.opacity(0.08))
        .cornerRadius(12)
    }
}

struct FlowTags: View {
    let tags: [String]
    var body: some View {
        FlexWrap(spacing: 7) {
            ForEach(tags, id: \.self) { tag in
                Text(tag)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Color.whalePrimary.opacity(0.11))
                    .foregroundColor(.whalePrimaryDark)
                    .cornerRadius(999)
            }
        }
    }
}

struct FlexWrap: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct StepBar: View {
    let state: String
    let progress: Double
    private let steps = ["UNPACK", "ENCORE_PATCH", "PLUGIN_INJECT", "MINOS_SYNC", "SIGN", "VERIFY_SIG", "PACKAGE"]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(steps, id: \.self) { step in
                    let active = state == step || (steps.firstIndex(of: state) ?? -1) > (steps.firstIndex(of: step) ?? 0)
                    HStack(spacing: 5) {
                        Circle().fill(active ? Color.whalePrimary : Color.gray.opacity(0.25)).frame(width: 8, height: 8)
                        Text(stepTitle(step)).font(.caption2).foregroundColor(active ? .whalePrimaryDark : .secondary)
                    }
                    .padding(.trailing, 12)
                }
            }
        }
    }

    private func stepTitle(_ step: String) -> String {
        switch step {
        case "UNPACK": return "解包"
        case "ENCORE_PATCH": return "改写"
        case "PLUGIN_INJECT": return "注入"
        case "MINOS_SYNC": return "版本"
        case "SIGN": return "签名"
        case "VERIFY_SIG": return "校验"
        case "PACKAGE": return "打包"
        default: return step
        }
    }
}
