import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct HistoryDiagnosticsView: View {
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var coordinator: ConversionCoordinator
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var engineManager: EnginePackManager

    @State private var segment = 0
    @State private var search = ""
    @State private var statusFilter = "全部"
    @State private var selectedEntry: HistoryEntry?
    @State private var selectedWorkspaceID: String?
    @State private var diagnosis = DiagnosticsService()
    @State private var showingCrashImporter = false
    @State private var exportURL: URL?
    @State private var showingShare = false
    @State private var errorMessage: String?

    private var entries: [HistoryEntry] {
        HistoryService.shared.entries().filter { entry in
            let matchesSearch = search.isEmpty || entry.name.localizedCaseInsensitiveContains(search) || entry.bundleId.localizedCaseInsensitiveContains(search)
            let matchesStatus = statusFilter == "全部" || entry.status == statusFilter
            return matchesSearch && matchesStatus
        }
    }

    var body: some View {
        NavigationView {
            ZStack {
                Color.whaleBackground.ignoresSafeArea()
                VStack {
                    Picker("内容", selection: $segment) {
                        Text("任务历史").tag(0)
                        Text("崩溃诊断").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                    if segment == 0 {
                        historyList
                    } else {
                        crashView
                    }
                }
            }
            .navigationTitle("历史与诊断")
            .navigationBarTitleDisplayMode(.large)
            .fileImporter(isPresented: $showingCrashImporter, allowedContentTypes: [UTType(filenameExtension: "ips") ?? .data, .data], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first { diagnosis.importCrashLog(from: url) }
            }
            .sheet(item: $selectedEntry) { entry in
                HistoryDetailSheet(entry: entry)
            }
            .sheet(isPresented: $showingShare) {
                if let exportURL { ShareSheet(items: [exportURL]) }
            }
            .alert("导出失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("知道了", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
        }
    }

    private var historyList: some View {
        List {
            Section {
                HStack {
                    TextField("搜索应用或 Bundle ID", text: $search)
                    Picker("状态", selection: $statusFilter) {
                        ForEach(["全部", "SUCCEEDED", "FAILED", "INTERRUPTED"], id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
            }
            if entries.isEmpty {
                EmptyState(icon: "clock.arrow.circlepath", title: "暂无转换历史", message: "每次成功、失败或自动回退都会记录输入输出哈希、插件、引擎版本、耗时和日志路径。")
                    .listRowBackground(Color.clear)
            } else {
                ForEach(entries) { entry in
                    Button { selectedEntry = entry } label: {
                        HistoryRow(entry: entry)
                    }
                    .listRowBackground(Color(.secondarySystemGroupedBackground))
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var crashView: some View {
        ScrollView {
            VStack(spacing: 16) {
                WhaleCard(title: "导入崩溃日志", systemImage: "doc.text.magnifyingglass") {
                    Text("在 iPhone 上打开「设置 → 隐私与安全性 → 分析与改进 → 分析数据」，找到以 App 名称开头的 .ips 文件，通过分享或文件 App 导入。")
                        .font(.subheadline).foregroundColor(.secondary)
                    PrimaryButton("选择 .ips 日志") { showingCrashImporter = true }
                    if diagnosis.isParsing { ProgressView("正在解析…") }
                    if let error = diagnosis.parseError { Text(error).foregroundColor(.whaleRisk) }
                }

                if let result = diagnosis.diagnosis {
                    WhaleCard(title: "病因分析", systemImage: "stethoscope") {
                        Label(result.summaryZH, systemImage: "exclamationmark.triangle.fill")
                            .font(.headline).foregroundColor(.whaleWarn)
                        Text(result.detailZH).font(.subheadline).foregroundColor(.secondary)
                        if let matched = result.matchedLibraryOrSymbol {
                            Text(matched)
                                .font(.system(.caption, design: .monospaced))
                                .padding(10)
                                .background(Color.black.opacity(0.08))
                                .cornerRadius(10)
                        }
                        Picker("关联工作区", selection: $selectedWorkspaceID) {
                            Text("自动匹配/不指定").tag(String?.none)
                            ForEach(store.workspaces) { item in
                                Text(item.displayName).tag(Optional(item.id))
                            }
                        }
                        .pickerStyle(.menu)

                        ForEach(diagnosis.repairActions(for: result, workspaces: store.workspaces)) { action in
                            Button {
                                diagnosis.selectedWorkspaceID = selectedWorkspaceID
                                diagnosis.applyRepair(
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
                                .padding(12)
                                .background(Color.whalePrimary.opacity(0.08))
                                .cornerRadius(12)
                            }
                        }

                        SecondaryButton("导出脱敏诊断报告") { exportDiagnostic(result) }
                    }
                } else {
                    WhaleCard {
                        EmptyState(icon: "bug", title: "等待崩溃日志", message: "解析会识别缺失库、缺失符号、AMFI 签名、Swift 运行时、watchdog、内存杀进程和 Encore 队列提示。")
                    }
                }

                WhaleCard(title: "历史日志诊断包", systemImage: "archivebox") {
                    Text("导出内容默认抹除用户名、用户目录、UUID、token 与邮箱；包含最近任务日志、机器可读 manifest 和历史摘要。")
                        .font(.caption).foregroundColor(.secondary)
                    SecondaryButton("导出最近任务诊断 zip") { exportDiagnostic(nil) }
                }
            }
            .padding(16)
        }
    }

    private func exportDiagnostic(_ result: CrashDiagnosis?) {
        let workspace = selectedWorkspaceID.flatMap { store.workspace(id: $0) }
        let task = coordinator.currentTask
        do {
            exportURL = try diagnosis.exportDiagnosticBundle(
                diagnosis: result,
                workspace: workspace,
                task: task,
                history: entries
            )
            showingShare = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(statusColor).frame(width: 9, height: 9)
                Text(entry.name).font(.subheadline.weight(.bold)).lineLimit(1)
                Spacer()
                Text(entry.status).font(.caption2.bold()).foregroundColor(statusColor)
            }
            Text(entry.bundleId).font(.caption2).foregroundColor(.secondary)
            HStack(spacing: 8) {
                Text(entry.mode).font(.caption2)
                Text(Formatters.duration(entry.durationSec)).font(.caption2)
                Text(entry.engineId).font(.caption2)
                Spacer()
                Text(Formatters.shortDate.string(from: entry.startedAt)).font(.caption2).foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var statusColor: Color {
        entry.status == "SUCCEEDED" ? .whaleGood : entry.status == "FAILED" ? .whaleRisk : .whaleWarn
    }
}

struct HistoryDetailSheet: View {
    let entry: HistoryEntry
    @EnvironmentObject var store: WorkspaceStore
    @EnvironmentObject var coordinator: ConversionCoordinator
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var engineManager: EnginePackManager
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    WhaleCard {
                        LabeledRow(title: "应用", value: entry.name)
                        LabeledRow(title: "Bundle ID", value: entry.bundleId)
                        LabeledRow(title: "状态", value: entry.status)
                        LabeledRow(title: "模式", value: entry.mode)
                        LabeledRow(title: "引擎", value: entry.engineId)
                        LabeledRow(title: "耗时", value: Formatters.duration(entry.durationSec))
                        LabeledRow(title: "退出码", value: entry.installExitCode.map(String.init) ?? "未安装")
                        LabeledRow(title: "输入 SHA", value: entry.inputSHA256, copyable: true)
                        LabeledRow(title: "输出 SHA", value: entry.outputSHA256.isEmpty ? "无" : entry.outputSHA256, copyable: true)
                        LabeledRow(title: "输出路径", value: entry.outputIPAPath.isEmpty ? "无" : entry.outputIPAPath, copyable: true)
                        LabeledRow(title: "日志路径", value: entry.logFilePath.isEmpty ? "无" : entry.logFilePath, copyable: true)
                        if !entry.note.isEmpty { LabeledRow(title: "备注", value: entry.note) }
                    }

                    WhaleCard(title: "插件 SHA") {
                        if entry.pluginSHA256s.isEmpty {
                            Text("无").font(.caption).foregroundColor(.secondary)
                        } else {
                            ForEach(entry.pluginSHA256s, id: \.self) { sha in
                                Text(Formatters.shaPrefix(sha, length: 24)).font(.system(.caption2, design: .monospaced))
                            }
                        }
                    }

                    WhaleCard(title: "核心计划 JSON") {
                        ScrollView {
                            Text(entry.planJSON ?? "")
                                .font(.system(.caption2, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 220)
                        Button("复制 JSON") {
                            UIPasteboard.general.string = entry.planJSON
                            copied = true
                        }
                    }

                    if let workspace = store.workspaces.first(where: { $0.bundleId == entry.bundleId }) {
                        PrimaryButton("用相同配置重新转换") {
                            dismiss()
                            coordinator.startAutoRun(
                                workspace: workspace,
                                store: store,
                                appState: appState,
                                engineManager: engineManager
                            )
                        }
                        if !entry.outputIPAPath.isEmpty, FileManager.default.fileExists(atPath: entry.outputIPAPath) {
                            ShareButton(url: URL(fileURLWithPath: entry.outputIPAPath), title: "分享历史输出 IPA")
                        }
                    } else {
                        Text("对应工作区已删除；可重新导入原始 IPA，小鲸会按历史计划生成推荐。")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding(16)
            }
            .navigationTitle("任务详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}
