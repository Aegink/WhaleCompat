import Foundation
import SwiftUI
import Combine
import UIKit
import UniformTypeIdentifiers

@MainActor
final class SelfTestManager: ObservableObject {
    @Published var report: WCSelfTestReport?
    @Published var isRunning = false
    @Published var hasRun = false

    func run(enginePath: String?, engineSHAOK: Bool) {
        isRunning = true
        Task.detached {
            let patchHelper = RootBridge.shared.findBundledExecutable("patch-helper")
            // 自检在后台线程直接对当前引擎跑一次真实逐文件 SHA-256 校验，避免使用 nil 初始状态或过期缓存误报红。
            var measuredSHAOK = false
            if let enginePath {
                let manifestPath = URL(fileURLWithPath: enginePath).appendingPathComponent("manifest.json").path
                if FileManager.default.fileExists(atPath: manifestPath) {
                    measuredSHAOK = EnginePackValidator.validate(manifestPath: manifestPath, helperApiVersion: 1).valid
                }
            }
            let result = RootBridge.shared.runSelfTest(
                patchHelperPath: patchHelper,
                enginePackPath: enginePath,
                engineSHAOK: measuredSHAOK
            )
            await MainActor.run {
                self.report = result
                self.isRunning = false
                self.hasRun = true
            }
        }
    }

    func exportText() -> URL? {
        guard let report else { return nil }
        var text = "小鲸兼容环境自检报告\n生成时间：\(report.generatedAt)\n宿主：\(report.hostOSVersion) / \(report.deviceModel)\nTrollStore：\(report.trollStoreVersion)\n总体：\(report.overallLevel)\n\n"
        for item in report.items {
            text += "[\(item.level.uppercased())] \(item.title)\n\(item.detail)\n修复建议：\(item.fixHint)\n\n"
        }
        let url = AppPaths.temp.appendingPathComponent("WhaleCompat-SelfTest.txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var engineManager: EnginePackManager
    @EnvironmentObject var workspaceStore: WorkspaceStore
    @StateObject private var selfTest = SelfTestManager()
    @State private var showingDebImporter = false
    @State private var showingLicense = false
    @State private var showingNotices = false
    @State private var cacheSize: Int64 = 0
    @State private var toast: String?

    var body: some View {
        NavigationView {
            ZStack {
                Color.whaleBackground.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        selfTestCard
                        preferencesCard
                        engineCard
                        storageCard
                        complianceCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 40)
                }
            }
            .navigationTitle("设置与自检")
            .navigationBarTitleDisplayMode(.large)
            .onAppear {
                refreshCacheSize()
                if !selfTest.hasRun {
                    selfTest.run(enginePath: engineManager.activeEnginePath, engineSHAOK: engineManager.activePack?.shaOK ?? false)
                }
            }
            .fileImporter(isPresented: $showingDebImporter, allowedContentTypes: [UTType(filenameExtension: "deb") ?? .data, .data], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    Task {
                        do { try await engineManager.importDeb(from: url) }
                        catch { toast = error.localizedDescription }
                    }
                }
            }
            .sheet(isPresented: $showingLicense) { LicenseView() }
            .sheet(isPresented: $showingNotices) { ThirdPartyNoticesView() }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast).font(.caption).padding(10).background(.black.opacity(0.8)).foregroundColor(.white).cornerRadius(12)
                        .padding(.bottom, 20)
                        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.toast = nil } }
                }
            }
        }
    }

    private var selfTestCard: some View {
        WhaleCard(title: "一键环境自检", systemImage: "stethoscope") {
            if selfTest.isRunning {
                HStack { ProgressView(); Text("正在检查 RootBridge、helper、引擎与签名环境…").font(.subheadline) }
            } else if let report = selfTest.report {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: overallIcon(report.overallLevel))
                            .foregroundColor(overallColor(report.overallLevel))
                        Text(overallTitle(report.overallLevel))
                            .font(.headline)
                        Spacer()
                        Button("重新自检") {
                            selfTest.run(enginePath: engineManager.activeEnginePath, engineSHAOK: engineManager.activePack?.shaOK ?? false)
                        }
                        .font(.caption.bold())
                    }
                    ForEach(report.items) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Circle().fill(levelColor(item.level)).frame(width: 9, height: 9)
                                Text(item.title).font(.subheadline.weight(.semibold))
                                Spacer()
                            }
                            Text(item.detail).font(.caption).foregroundColor(.secondary)
                            if !item.fixHint.isEmpty {
                                Text("建议：\(item.fixHint)").font(.caption2).foregroundColor(.whalePrimaryDark)
                            }
                        }
                        .padding(10)
                        .background(levelColor(item.level).opacity(0.08))
                        .cornerRadius(12)
                    }
                    if let url = selfTest.exportText() { ShareButton(url: url, title: "导出环境报告") }
                }
            } else {
                PrimaryButton("立即一键自检") {
                    selfTest.run(enginePath: engineManager.activeEnginePath, engineSHAOK: engineManager.activePack?.shaOK ?? false)
                }
            }
        }
    }

    private var preferencesCard: some View {
        WhaleCard(title: "全自动偏好", systemImage: "wand.and.stars") {
            Toggle("全自动推荐并直接安装", isOn: preferenceBinding(\.autoPilotEnabled))
            Toggle("低置信度时优先先试分身", isOn: preferenceBinding(\.siblingFirstForLowConfidence))
            Toggle("直接覆盖安装（了解数据风险）", isOn: $appState.preferences.preferDirectInstall)
            Toggle("失败时自动尝试备选方案", isOn: $appState.preferences.autoFallbackEnabled)
            Toggle("需要版本模拟时默认启用 WhaleSim", isOn: $appState.preferences.autoWhaleSim)
            Toggle("允许实验性 minOS ≥ 26", isOn: preferenceBinding(\.allowExperimentalHighMinOS))
            HStack {
                Text("目标 minOS 覆盖")
                Spacer()
                TextField("自动", text: targetMinOSBinding)
                    .frame(width: 100)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
            }
            Text("默认关闭时，一键推荐优先生成共存分身（.whale 独立 Bundle ID）安装，不覆盖原版应用及其数据；只有你主动开启后，才会尝试直接覆盖同名应用。覆盖普通第三方 App 可能影响其本地数据，请先备份。系统内置 App 与 TrollStore 本体受保护，即使开启也会被硬拦截。171 冲突始终需要你在弹窗中确认，不会自动强制重试。")
                .font(.caption2).foregroundColor(.secondary)
        }
    }

    private func preferenceBinding(_ keyPath: WritableKeyPath<UserPreferences, Bool>) -> Binding<Bool> {
        Binding(
            get: { appState.preferences[keyPath: keyPath] },
            set: { value in
                appState.preferences[keyPath: keyPath] = value
                appState.savePreferences()
            }
        )
    }

    private var targetMinOSBinding: Binding<String> {
        Binding(
            get: { appState.preferences.whaleTargetMinOS ?? "" },
            set: {
                appState.preferences.whaleTargetMinOS = $0.isEmpty ? nil : $0
                appState.savePreferences()
            }
        )
    }

    private var engineCard: some View {
        WhaleCard(title: "引擎包管理", systemImage: "gearshape.2") {
            if let active = engineManager.activePack {
                VStack(alignment: .leading, spacing: 7) {
                    Text(active.displayTitle).font(.headline)
                    LabeledRow(title: "Commit", value: String(active.upstreamCommit.prefix(12)))
                    LabeledRow(title: "Helper", value: active.helperText)
                    LabeledRow(title: "路径", value: active.path, copyable: true)
                    LabeledRow(title: "SHA 校验", value: active.shaOK == true ? "通过" : active.shaOK == false ? "未通过" : "尚未校验")
                    VStack(alignment: .leading, spacing: 6) {
                        SecondaryButton("立即校验完整性") { engineManager.verifyActiveEngine() }
                        if let message = engineManager.validationMessage, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(message).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("还没有可用的 Encore 引擎包").font(.headline)
                    Text("公开安装包不会二次分发上游预编译引擎。首次需要 Encore 兼容模式时，小鲸会从官方 HTTPS 源读取 Packages、强制校验 SHA-256 与文件大小后解包导入；你也可以手动导入自己合法取得的 .deb。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if let lastSHA = engineManager.lastImportedDebSHA256 {
                        LabeledRow(title: "最近导入 SHA", value: lastSHA, copyable: true)
                    }
                }
            }

            if engineManager.isDownloading {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: engineManager.downloadProgress)
                    Text(engineManager.downloadStage).font(.caption)
                    HStack {
                        SecondaryButton("暂停") { engineManager.cancelDownload() }
                        SecondaryButton("继续") { engineManager.resumeDownload() }
                    }
                }
            } else {
                PrimaryButton("从官方源下载 0.6.10（断点续传 + SHA-256）") {
                    engineManager.downloadOfficialEngine(version: "0.6.10")
                }
            }
            SecondaryButton("从本地导入 .deb") { showingDebImporter = true }

            if !engineManager.packs.isEmpty {
                ForEach(engineManager.packs) { pack in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(pack.displayTitle).font(.subheadline.bold())
                            Text("\(pack.source) · \(Formatters.bytes(pack.totalBytes))").font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        if pack.id == engineManager.activeEngineId {
                            StatusPill("当前", color: .whaleGood)
                        } else {
                            Button("设为当前") { engineManager.setActive(pack.id) }
                                .font(.caption.bold())
                        }
                        if !pack.isBuiltin && pack.id != engineManager.activeEngineId {
                            Button(role: .destructive) { engineManager.deletePack(pack.id) } label: {
                                Image(systemName: "trash")
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.whalePrimary.opacity(0.07))
                    .cornerRadius(12)
                }
            }
            if let error = engineManager.lastError {
                Text(error).font(.caption).foregroundColor(.whaleRisk)
            }
        }
    }

    private var storageCard: some View {
        WhaleCard(title: "缓存与存储", systemImage: "internaldrive") {
            LabeledRow(title: "临时缓存", value: Formatters.bytes(cacheSize))
            Text("清理只会删除转换临时目录和下载残片，不会删除原始 IPA、工作区草稿、插件库、预设或历史记录。")
                .font(.caption2).foregroundColor(.secondary)
            SecondaryButton("清理临时转换缓存") { cleanCache() }
        }
    }

    private var complianceCard: some View {
        WhaleCard(title: "开源许可与合规", systemImage: "doc.text") {
            Button { showingLicense = true } label: {
                HStack { Label("查看 GPL-3.0 全文", systemImage: "scroll"); Spacer(); Image(systemName: "chevron.right") }
            }
            Button { showingNotices = true } label: {
                HStack { Label("第三方来源与声明", systemImage: "link"); Spacer(); Image(systemName: "chevron.right") }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("FairPlay 合规边界").font(.subheadline.bold())
                Text("小鲸兼容不提供绕过 FairPlay 解密、盗版 IPA 分发或专有插件内置。你只能处理自己合法拥有、有权修改的应用与插件。")
                    .font(.caption).foregroundColor(.secondary)
                Text("Muse / MusePlus / LCSign 等专有文件未内置、未复制、未作为依赖分发。")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private func overallColor(_ level: String) -> Color {
        level == "green" ? .whaleGood : level == "red" ? .whaleRisk : .whaleWarn
    }

    private func levelColor(_ level: String) -> Color { overallColor(level) }

    private func overallIcon(_ level: String) -> String {
        level == "green" ? "checkmark.seal.fill" : level == "red" ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
    }

    private func overallTitle(_ level: String) -> String {
        level == "green" ? "环境已就绪，可以开始转换" : level == "red" ? "关键环境未就绪" : "部分功能受限，请查看建议"
    }

    private func refreshCacheSize() {
        cacheSize = directorySize(AppPaths.temp)
    }

    private func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            let fileSize = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(fileSize)
        }
        return total
    }

    private func cleanCache() {
        AppPaths.clearTemp()
        refreshCacheSize()
        toast = "临时缓存已清理；工作区与插件库未受影响。"
    }
}

struct LicenseDocument: Identifiable {
    let id: String
    let title: String
    let fileName: String
    let fallbackText: String
}

enum LicenseResources {
    static let documents: [LicenseDocument] = [
        LicenseDocument(
            id: "gpl-3.0",
            title: "WhaleCompat GPL-3.0",
            fileName: "GPL-3.0.txt",
            fallbackText: """
            WhaleCompat（小鲸兼容）基于 GNU General Public License v3.0-or-later 发布。

            未在 App 资源目录中找到 GPL-3.0.txt。完整许可证文本可从 GNU 官网获取：
            https://www.gnu.org/licenses/gpl-3.0.txt
            """
        ),
        LicenseDocument(
            id: "ldid-agpl-3.0",
            title: "ldid AGPL-3.0",
            fileName: "AGPL-3.0-ldid-COPYING.txt",
            fallbackText: """
            ldid 以 GNU Affero General Public License v3.0 发布。

            ldid 作为独立外部子进程通过 posix_spawn 调用，不与 WhaleCompat 链接。完整 COPYING 与对应源码由构建脚本随 App 和 Release 提供；上游源码：
            https://github.com/ProcursusTeam/ldid
            """
        ),
        LicenseDocument(
            id: "trollstore",
            title: "TrollStore RootHelper",
            fileName: "TrollStore-LICENSE.txt",
            fallbackText: """
            TrollStore RootHelper 主要采用 MIT License；其中 RootHelper/uicache.m 采用 BSD-4-Clause License。

            本项目参考其 install-helper 安装流程与 RootBridge 接口设计，固定 commit：
            88424f683b2a08f34a3f88985f790f97d84ce1df
            https://github.com/opa334/TrollStore
            """
        ),
        LicenseDocument(
            id: "encore-lite",
            title: "Encore-Lite GPL-3.0",
            fileName: "Encore-Lite-LICENSE.txt",
            fallbackText: """
            Encore-Lite 采用 GPL-3.0 发布。patch-helper 基于 Encore-Lite 0.6.10 衍生构建，固定 commit：
            21b9b75374254f456eb44e32f0ff9b6282a5fef8

            Encore 引擎包不内嵌于公开安装包；设备首次需要时从官方源下载，并校验 Packages 中的 SHA-256。
            https://github.com/px86-dev/Encore-Lite
            """
        ),
        LicenseDocument(
            id: "choma",
            title: "ChOma MIT",
            fileName: "ChOma-MIT-LICENSE.txt",
            fallbackText: """
            ChOma 采用 MIT License，Copyright (c) 2023 Lars Fröder。

            install-helper 使用其 Mach-O 处理与签名支持，并链接其自带 OpenSSL 静态库。
            https://github.com/opa334/ChOma
            """
        ),
        LicenseDocument(
            id: "openssl",
            title: "OpenSSL Apache-2.0",
            fileName: "Apache-2.0.txt",
            fallbackText: """
            OpenSSL 3.2.1 采用 Apache License 2.0。ChOma 自带 libcrypto.a 静态库并链入 install-helper。
            https://github.com/openssl/openssl
            """
        )
    ]

    static func text(for document: LicenseDocument) -> String {
        if let url = resourceURL(named: document.fileName),
           let text = try? String(contentsOf: url, encoding: .utf8),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        if let url = Bundle.main.url(forResource: document.fileName, withExtension: nil),
           let text = try? String(contentsOf: url, encoding: .utf8),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        return document.fallbackText
    }

    static func resourceURL(named fileName: String) -> URL? {
        let fileManager = FileManager.default
        let resourceDirectory = Bundle.main.resourceURL
        let bundleDirectory = Bundle.main.bundleURL
        let name = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension

        var candidates: [URL] = []
        // "Licenses" is a plain directory name; top-level "Resources" must
        // never be used inside a shallow iOS .app because CFBundle would
        // misclassify the bundle as a legacy Mac bundle layout.
        if let resourceDirectory {
            candidates.append(resourceDirectory.appendingPathComponent("Licenses").appendingPathComponent(fileName))
            candidates.append(resourceDirectory.appendingPathComponent(fileName))
        }
        candidates.append(bundleDirectory.appendingPathComponent("Licenses").appendingPathComponent(fileName))
        candidates.append(bundleDirectory.appendingPathComponent(fileName))
        // Legacy fallbacks for older builds only.
        if let resourceDirectory {
            candidates.append(resourceDirectory.appendingPathComponent("Resources/Licenses").appendingPathComponent(fileName))
        }
        candidates.append(bundleDirectory.appendingPathComponent("Resources/Licenses").appendingPathComponent(fileName))

        if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Licenses") {
            candidates.append(url)
        }
        if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Resources/Licenses") {
            candidates.append(url)
        }
        if let url = Bundle.main.url(forResource: name, withExtension: ext) {
            candidates.append(url)
        }

        return candidates.first { fileManager.fileExists(atPath: $0.path) }
    }
}

struct LicenseView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID = LicenseResources.documents.first?.id ?? "gpl-3.0"

    private var selectedDocument: LicenseDocument {
        LicenseResources.documents.first { $0.id == selectedID } ?? LicenseResources.documents[0]
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Picker("许可证", selection: $selectedID) {
                    ForEach(LicenseResources.documents) { document in
                        Text(document.title).tag(document.id)
                    }
                }
                .pickerStyle(.menu)
                .padding(.horizontal, 16)
                .padding(.top, 10)

                ScrollView {
                    Text(LicenseResources.text(for: selectedDocument))
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .textSelection(.enabled)
                }
            }
            .navigationTitle(selectedDocument.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}

struct ThirdPartyNotice: Identifiable {
    let id: String
    let name: String
    let license: String
    let detail: String
    let url: String
}

struct ThirdPartyNoticesView: View {
    @Environment(\.dismiss) private var dismiss

    let entries: [ThirdPartyNotice] = [
        ThirdPartyNotice(
            id: "encore-lite",
            name: "Encore-Lite",
            license: "GPL-3.0",
            detail: "patch-helper 基于 Encore-Lite 0.6.10 衍生构建，固定 commit 21b9b75374254f456eb44e32f0ff9b6282a5fef8。Encore 引擎包不内嵌于公开安装包；设备从官方源 HTTPS 下载，并按 Packages 中的 SHA-256 强校验。",
            url: "https://github.com/px86-dev/Encore-Lite"
        ),
        ThirdPartyNotice(
            id: "trollstore",
            name: "TrollStore RootHelper",
            license: "MIT；RootHelper/uicache.m 为 BSD-4-Clause",
            detail: "用于 install-helper 安装流程与 RootBridge 接口参考，固定 commit 88424f683b2a08f34a3f88985f790f97d84ce1df。",
            url: "https://github.com/opa334/TrollStore"
        ),
        ThirdPartyNotice(
            id: "choma",
            name: "ChOma",
            license: "MIT（Copyright (c) 2023 Lars Fröder）",
            detail: "install-helper 使用其 Mach-O 处理与签名支持，并链接其自带 OpenSSL 静态库。",
            url: "https://github.com/opa334/ChOma"
        ),
        ThirdPartyNotice(
            id: "openssl",
            name: "OpenSSL",
            license: "Apache-2.0",
            detail: "OpenSSL 3.2.1；ChOma 自带 libcrypto.a 静态库并链入 install-helper。",
            url: "https://github.com/openssl/openssl"
        ),
        ThirdPartyNotice(
            id: "ldid",
            name: "ldid",
            license: "AGPL-3.0",
            detail: "作为独立外部子进程通过 posix_spawn 调用完成 ad-hoc 签名，不与本应用链接。完整 AGPL-3.0 COPYING 与对应源码（commit a23f0faadd29ec00a6b7fb2498c3d15af15a7100）随 App 和 Release 提供。",
            url: "https://github.com/ProcursusTeam/ldid"
        ),
        ThirdPartyNotice(
            id: "zsign",
            name: "zsign",
            license: "MIT",
            detail: "仅作可选外部签名实现参考；默认构建不链接 zsign，默认使用自研 CoreKit 签名与独立 ldid 进程。",
            url: "https://github.com/zhlynn/zsign"
        ),
        ThirdPartyNotice(
            id: "system-libraries",
            name: "系统压缩库",
            license: "liblzma：Public Domain；zlib：zlib License",
            detail: "用于 .deb 中 xz/gzip 数据解压。",
            url: ""
        )
    ]

    var body: some View {
        NavigationView {
            List {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(entry.name).font(.headline)
                            Spacer()
                            Text(entry.license).font(.caption2).foregroundColor(.whalePrimaryDark)
                        }
                        Text(entry.detail).font(.caption).foregroundColor(.secondary)
                        if !entry.url.isEmpty {
                            Button {
                                UIPasteboard.general.string = entry.url
                            } label: {
                                Label("复制来源地址", systemImage: "link")
                                    .font(.caption)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("合规提示").font(.headline)
                    Text("小鲸兼容仅用于处理用户合法拥有且已解密的 IPA，不用于破解加密、绕过 DRM 或分发未经授权的应用。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            }
            .navigationTitle("第三方声明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}
