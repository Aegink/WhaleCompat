import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct InstalledAppsView: View {
    @EnvironmentObject var store: WorkspaceStore
    @State private var apps: [WCInstalledApp] = []
    @State private var search = ""
    @State private var filter: AppFilter = .all
    @State private var isLoading = false
    @State private var selectedApp: WCInstalledApp?
    @State private var importingIPA = false
    @State private var pendingInstallURL: URL?
    @State private var retainedInstallURL: URL?
    @State private var showingForceConfirm = false
    @State private var installMessage: String?
    @State private var showingInstallResult = false
    @State private var exportURL: URL?
    @State private var showingShare = false
    @State private var routeWorkspaceID: String?
    @State private var errorMessage: String?
    @State private var showingError = false

    enum AppFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case troll = "巨魔"
        case appStore = "App Store"
        case converted = "已转换"
        var id: String { rawValue }
    }

    var filtered: [WCInstalledApp] {
        apps.filter { app in
            let matchesSearch = search.isEmpty || app.name.localizedCaseInsensitiveContains(search) || app.bundleId.localizedCaseInsensitiveContains(search)
            guard matchesSearch else { return false }
            switch filter {
            case .all: return true
            case .troll: return app.isTrollStore
            case .appStore: return !app.isTrollStore && !app.isSystem
            case .converted: return store.workspaces.contains { $0.bundleId == app.bundleId && ($0.status == .installed || $0.status == .available) }
            }
        }
    }

    @ViewBuilder private var listContent: some View {
        if isLoading {
            ProgressView("正在读取已安装应用…")
        } else if filtered.isEmpty {
            EmptyState(icon: "app.badge", title: "没有匹配的应用", message: "点击右上角刷新，或先从文件导入 IPA。")
                .listRowBackground(Color.clear)
        }
        ForEach(filtered) { app in
            Button { selectedApp = app } label: {
                InstalledAppRow(app: app, converted: isConverted(app))
            }
            .listRowBackground(Color(.secondarySystemGroupedBackground))
        }
    }

    private var navigationShell: some View {
        NavigationView {
            ZStack {
                Color.whaleBackground.ignoresSafeArea()
                List {
                    listContent
                }
                .listStyle(.insetGrouped)
                .searchable(text: $search, prompt: "搜索应用名称或 Bundle ID")
                .refreshable { await reload() }
            }
            .navigationTitle("已装应用")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { Task { await reload() } } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .sheet(item: $selectedApp) { app in
                InstalledAppDetailView(
                    app: app,
                    onExtract: { await extract(app) },
                    onInstallIPA: { url in pendingInstallURL = url },
                    onExport: { await exportBackup(app) }
                )
            }
            .fileImporter(isPresented: $importingIPA, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data, UTType(filenameExtension: "tipa") ?? .data], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first { pendingInstallURL = url }
            }
            .confirmationDialog("覆盖同名应用？", isPresented: $showingForceConfirm) {
                Button("确认强制覆盖", role: .destructive) { install(force: true) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("退出码 171 表示存在同名应用。直接覆盖普通第三方 App 可能影响其本地数据，建议先导出 IPA 备份；系统内置 App 或 TrollStore 本体受保护，将被安装器拦截（179/207）。")
            }
            .alert("操作结果", isPresented: $showingInstallResult) {
                Button("好的", role: .cancel) {}
            } message: { Text(installMessage ?? "") }
            .alert("操作失败", isPresented: $showingError) {
                Button("知道了", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
            .sheet(isPresented: $showingShare) {
                if let exportURL { ShareSheet(items: [exportURL]) }
            }
            .fullScreenCover(item: Binding(
                get: { routeWorkspaceID.map { RouteID(id: $0) } },
                set: { routeWorkspaceID = $0?.id }
            )) { route in
                NavigationView { WorkspaceDetailView(workspaceID: route.id) }
            }
        }
    }

    var body: some View {
        navigationShell
            .onAppear { if apps.isEmpty { Task { await reload() } } }
        .onChange(of: pendingInstallURL) { _, url in
            guard let url else { return }
            retainedInstallURL = url
            install(force: false)
        }
    }

    private func isConverted(_ app: WCInstalledApp) -> Bool {
        store.workspaces.contains { $0.bundleId == app.bundleId && ($0.status == .installed || $0.status == .available) }
    }

    private func reload() async {
        isLoading = true
        let result = await Task.detached { RootBridge.shared.listInstalledApps() }.value
        apps = result
        isLoading = false
    }

    private func extract(_ app: WCInstalledApp) async {
        do {
            let workspace = try await store.extractInstalledApp(app)
            selectedApp = nil
            routeWorkspaceID = workspace.id
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }

    private func exportBackup(_ app: WCInstalledApp) async {
        do {
            let output = AppPaths.temp.appendingPathComponent("\(app.bundleId)-backup.ipa")
            let result = RootBridge.shared.extractInstalledApp(bundleId: app.bundleId, toIpaPath: output.path)
            guard result.exitCode == 0 else {
                throw WhaleError(result.humanMessage.isEmpty ? "导出失败（\(result.exitCode)）" : result.humanMessage)
            }
            exportURL = output
            showingShare = true
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }

    private func install(force: Bool) {
        guard let url = retainedInstallURL ?? pendingInstallURL else { return }
        RootBridge.shared.installIPA(at: url.path, force: force) { result in
            DispatchQueue.main.async {
                if result.exitCode == 171 && !force {
                    // 保留安装 URL，用户确认后可立即强装；绝不无弹窗自动 force 重试。
                    self.retainedInstallURL = url
                    self.showingForceConfirm = true
                    return
                }

                self.retainedInstallURL = nil
                self.pendingInstallURL = nil

                if result.succeeded {
                    installMessage = result.humanMessage.isEmpty ? "安装成功。" : result.humanMessage
                    showingInstallResult = true
                } else if result.exitCode == 182 || result.exitCode == 184 {
                    errorMessage = "\(result.humanMessage)\n安装器返回非 0 特殊码 \(result.exitCode)，未确认安装成功；请检查桌面图标或在 TrollStore 手动覆盖恢复。"
                    showingError = true
                } else {
                    errorMessage = result.humanMessage.isEmpty
                        ? "安装失败（\(result.exitCode)）。"
                        : result.humanMessage
                    showingError = true
                }
            }
        }
    }
}

struct RouteID: Identifiable { let id: String }

struct InstalledAppRow: View {
    let app: WCInstalledApp
    let converted: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13).fill(Color.whalePrimary.opacity(0.13)).frame(width: 48, height: 48)
                Text(String(app.name.prefix(1)).uppercased()).font(.headline.bold()).foregroundColor(.whalePrimaryDark)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(app.name).font(.subheadline.weight(.bold)).lineLimit(1)
                    if converted { StatusPill("已转换", color: .whaleGood) }
                }
                Text(app.bundleId).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    Text("v\(app.version)").font(.caption2).foregroundColor(.secondary)
                    Text("iOS \(app.minOS)").font(.caption2).foregroundColor(.secondary)
                    if app.isTrollStore { StatusPill("TrollStore", color: .whalePrimary) }
                    if app.isSystem { StatusPill("系统", color: .orange) }
                    if app.isEncrypted { Image(systemName: "lock.fill").font(.caption2).foregroundColor(.whaleRisk) }
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .padding(.vertical, 6)
    }
}

struct InstalledAppDetailView: View {
    let app: WCInstalledApp
    let onExtract: () async -> Void
    let onInstallIPA: (URL) -> Void
    let onExport: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isWorking = false
    @State private var showingInstaller = false
    @State private var showingUninstallInfo = false
    @State private var message: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    WhaleCard {
                        HStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 18).fill(Color.whalePrimary.opacity(0.14)).frame(width: 66, height: 66)
                                Text(String(app.name.prefix(1)).uppercased()).font(.title.bold()).foregroundColor(.whalePrimaryDark)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(app.name).font(.title3.bold())
                                Text(app.bundleId).font(.caption).foregroundColor(.secondary)
                                HStack {
                                    if app.isTrollStore { StatusPill("TrollStore", color: .whalePrimary) }
                                    if app.isSystem { StatusPill("系统应用", color: .orange) }
                                    if app.isEncrypted { StatusPill("FairPlay 加密", color: .whaleRisk, icon: "lock.fill") }
                                }
                            }
                        }
                        LabeledRow(title: "版本", value: "\(app.version) (\(app.build))")
                        LabeledRow(title: "最低系统", value: app.minOS)
                        LabeledRow(title: "大小", value: Formatters.bytes(app.sizeBytes))
                        LabeledRow(title: "路径", value: app.path, copyable: true)
                    }

                    if app.isEncrypted {
                        WhaleCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("该应用受 FairPlay 保护", systemImage: "lock.fill").foregroundColor(.whaleRisk)
                                Text("纯巨魔环境不能直接原地修改加密二进制。小鲸不会绕过解密或分发盗版；请导入你合法获得的已解密 IPA。")
                                    .font(.subheadline).foregroundColor(.secondary)
                                FileImportButton(title: "导入已解密 IPA", systemImage: "doc.badge.plus") { url in
                                    onInstallIPA(url)
                                }
                            }
                        }
                    }

                    WhaleCard(title: "转换与备份", systemImage: "arrow.triangle.2.circlepath") {
                        PrimaryButton("复制到工作台转换", systemImage: "square.grid.2x2", enabled: !app.isEncrypted && !isWorking) {
                            Task {
                                isWorking = true
                                await onExtract()
                                isWorking = false
                            }
                        }
                        SecondaryButton("导出 IPA 备份", systemImage: "square.and.arrow.up", enabled: !app.isEncrypted) {
                            Task { isWorking = true; await onExport(); isWorking = false }
                        }
                        FileImportButton(title: "覆盖安装本地 IPA", systemImage: "arrow.down.to.line") { url in
                            onInstallIPA(url)
                        }
                        if isWorking { ProgressView("正在处理…") }
                        if let message { Text(message).font(.caption).foregroundColor(.secondary) }
                    }

                    WhaleCard {
                        Button { showingUninstallInfo = true } label: {
                            Label("卸载说明", systemImage: "info.circle")
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle("应用详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .alert("安全提示：不在小鲸内卸载", isPresented: $showingUninstallInfo) {
                Button("我知道了", role: .cancel) {}
            } message: {
                Text("官方卸载会同时删除 dataContainer、无共享时的 groupContainer 及扩展数据容器，不能用于回滚或恢复图标。小鲸已禁用应用内卸载以保护数据。如需卸载，请前往 TrollStore 手动确认操作。")
            }
        }
    }
}
