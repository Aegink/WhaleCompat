import Foundation
import SwiftUI
import UIKit

struct WorkspacesView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var engineManager: EnginePackManager
    @EnvironmentObject var coordinator: ConversionCoordinator
    @EnvironmentObject var selfTest: SelfTestManager

    @State private var showingInstalledPicker = false
    @State private var showingImportError = false
    @State private var importErrorMessage = ""
    @State private var installedApps: [WCInstalledApp] = []
    @State private var isLoadingApps = false
    @State private var selectedWorkspaceID: String?

    var body: some View {
        NavigationView {
            ZStack {
                Color.whaleBackground.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        heroCard
                        selfTestBanner
                        engineWarning
                        importCard
                        interruptedCard
                        workspaceList
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("工作台")
            .navigationBarTitleDisplayMode(.large)
            .sheet(isPresented: $showingInstalledPicker) {
                InstalledAppPickerSheet(apps: installedApps, isLoading: isLoadingApps) { app in
                    Task { await extract(app) }
                }
            }
            .alert("导入没有完成", isPresented: $showingImportError) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text(importErrorMessage)
            }
            .overlay {
                if store.busyBundleId != nil {
                    busyOverlay
                }
            }
        }
    }

    private var heroCard: some View {
        WhaleCard {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color.whalePrimary)
                        .frame(width: 54, height: 54)
                    Image(systemName: "waveform.path")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text("小鲸兼容")
                        .font(.title2.bold())
                    Text("为高版本 App 准备兼容方案。推荐计划自动生成，转换、硬校验、安装与失败回退都可以一键完成。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        StatusPill("iOS \(UIDevice.current.systemVersion)", color: .whalePrimary, icon: "iphone")
                        if let engine = engineManager.activePack {
                            StatusPill("引擎 \(engine.version)", color: .whaleGood, icon: "gearshape.2")
                        } else {
                            StatusPill("引擎未就绪", color: .whaleRisk, icon: "exclamationmark.triangle")
                        }
                    }
                }
                Spacer()
            }
        }
    }

    @ViewBuilder private var selfTestBanner: some View {
        if let report = selfTest.report, report.overallLevel != "green" {
            NavigationLink {
                SettingsView()
            } label: {
                WhaleCard {
                    HStack(spacing: 12) {
                        Image(systemName: report.overallLevel == "red" ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundColor(report.overallLevel == "red" ? .whaleRisk : .whaleWarn)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(report.overallLevel == "red" ? "关键环境未就绪" : "部分功能受限")
                                .font(.headline)
                            Text(report.items.first(where: { $0.level != "green" })?.fixHint ?? "前往设置查看自检建议。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundColor(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var engineWarning: some View {
        if engineManager.activePack == nil {
            NavigationLink {
                SettingsView()
            } label: {
                WhaleCard {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.whaleWarn)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("还没有可用引擎包").font(.headline)
                            Text("可在设置中心从官方源下载 Encore-Lite 0.6.10，或导入已校验的本地 deb。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundColor(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var importCard: some View {
        WhaleCard(title: "导入应用", systemImage: "tray.and.arrow.down") {
            VStack(spacing: 10) {
                FileImportButton(title: "导入 IPA / TIPA 文件", systemImage: "doc.badge.plus") { url in
                    Task { await importFile(url) }
                }
                SecondaryButton("从已安装应用选择", systemImage: "iphone.and.arrow.forward") {
                    loadInstalledApps()
                    showingInstalledPicker = true
                }
                Text("支持 IPA、TIPA；deb 与插件压缩包请在插件库导入。导入后会复制到工作区，避免文件 App 安全授权失效。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder private var interruptedCard: some View {
        if !coordinator.interruptedWorkspaceIDs.isEmpty {
            WhaleCard(title: "上次有任务未完成", systemImage: "arrow.clockwise.circle") {
                Text("小鲸已保留草稿、插件选择、转换日志和可能的输出文件。可以进入对应工作区一键继续。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                ForEach(coordinator.interruptedWorkspaceIDs, id: \.self) { id in
                    if let item = store.workspace(id: id) {
                        NavigationLink {
                            WorkspaceDetailView(workspaceID: id)
                        } label: {
                            HStack {
                                Image(systemName: "exclamationmark.circle.fill").foregroundColor(.whaleWarn)
                                Text(item.displayName).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("继续").font(.caption.bold()).foregroundColor(.whalePrimary)
                            }
                            .padding(10)
                            .background(Color.whaleWarn.opacity(0.10))
                            .cornerRadius(12)
                        }
                    }
                }
            }
        }
    }

    private var workspaceList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("工作区").font(.headline)
                Spacer()
                Text("\(store.workspaces.count) 个").font(.caption).foregroundColor(.secondary)
            }
            if store.workspaces.isEmpty {
                WhaleCard {
                    EmptyState(
                        icon: "square.stack.3d.up",
                        title: "还没有工作区",
                        message: "导入一个 IPA，或从已安装的未加密 App 提取。小鲸会自动体检、推荐插件并准备转换。"
                    )
                }
            } else {
                ForEach(store.workspaces) { item in
                    NavigationLink {
                        WorkspaceDetailView(workspaceID: item.id)
                    } label: {
                        WorkspaceRow(item: item, task: coordinator.task(for: item.id))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var busyOverlay: some View {
        ZStack {
            Color.black.opacity(0.28).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView().scaleEffect(1.3).tint(.white)
                Text(store.busyMessage ?? "正在处理…")
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
            .padding(28)
            .background(Color.black.opacity(0.55))
            .cornerRadius(20)
        }
    }

    private func importFile(_ url: URL) async {
        do {
            let item = try await store.importIPA(from: url)
            selectedWorkspaceID = item.id
        } catch {
            importErrorMessage = error.localizedDescription
            showingImportError = true
        }
    }

    private func loadInstalledApps() {
        isLoadingApps = true
        Task.detached {
            let apps = RootBridge.shared.listInstalledApps()
            await MainActor.run {
                installedApps = apps
                isLoadingApps = false
            }
        }
    }

    private func extract(_ app: WCInstalledApp) async {
        showingInstalledPicker = false
        do {
            _ = try await store.extractInstalledApp(app)
        } catch {
            importErrorMessage = error.localizedDescription
            showingImportError = true
        }
    }
}

struct WorkspaceRow: View {
    let item: WorkspaceItem
    let task: TaskViewModel?

    var body: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.whalePrimary.opacity(0.14))
                    .frame(width: 52, height: 52)
                Text(String(item.displayName.prefix(1)).uppercased())
                    .font(.title3.bold())
                    .foregroundColor(.whalePrimaryDark)
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(item.displayName).font(.subheadline.weight(.bold)).lineLimit(1)
                    Spacer()
                    StatusPill(item.status.rawValue, color: item.status.color)
                }
                Text(item.bundleId).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                HStack(spacing: 8) {
                    Text(item.displayVersion).font(.caption2).foregroundColor(.secondary)
                    Text(item.targetDescription).font(.caption2).foregroundColor(.whalePrimaryDark)
                    if item.isEncrypted {
                        Image(systemName: "lock.fill").font(.caption2).foregroundColor(.whaleRisk)
                    }
                }
                if let task, task.isRunning {
                    ProgressView(value: task.progressPercent / 100)
                        .tint(.whalePrimary)
                    Text(task.currentStage).font(.caption2).foregroundColor(.secondary)
                }
            }
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(18)
    }
}

struct InstalledAppPickerSheet: View {
    let apps: [WCInstalledApp]
    let isLoading: Bool
    let onSelect: (WCInstalledApp) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var filtered: [WCInstalledApp] {
        apps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.bundleId.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationView {
            List {
                if isLoading {
                    ProgressView("正在读取已安装应用…")
                } else if filtered.isEmpty {
                    EmptyState(icon: "app.badge", title: "没有可提取的应用", message: "请确认已通过 TrollStore 安装，或先导入本地 IPA。")
                } else {
                    ForEach(filtered) { app in
                        Button {
                            onSelect(app)
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12).fill(Color.whalePrimary.opacity(0.13)).frame(width: 42, height: 42)
                                    Text(String(app.name.prefix(1)).uppercased()).bold().foregroundColor(.whalePrimaryDark)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(app.name).font(.subheadline.weight(.semibold))
                                    Text(app.bundleId).font(.caption2).foregroundColor(.secondary)
                                    Text("\(app.version) · iOS \(app.minOS)").font(.caption2).foregroundColor(.secondary)
                                }
                                Spacer()
                                if app.isEncrypted {
                                    Image(systemName: "lock.fill").foregroundColor(.whaleRisk)
                                } else {
                                    Image(systemName: "arrow.down.doc").foregroundColor(.whalePrimary)
                                }
                            }
                        }
                        .disabled(app.isEncrypted)
                    }
                }
            }
            .searchable(text: $search, prompt: "搜索名称或 Bundle ID")
            .navigationTitle("从已安装应用提取")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}
