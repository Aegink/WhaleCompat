//
//  RootBridge.swift
//  WhaleCompat
//
//  Public RootBridge API.  See Docs/INTERFACES.md §4.
//
//  The Objective-C process layer is WCSubprocess.h/.m.  The command argument
//  and exit-code logic is intentionally in InstallCommandLogic.swift so it
//  can be unit-tested on Linux with Foundation only.
//

import Foundation
import UIKit
import Security

private func wcSubprocessStream(_ result: WCSubprocessResult, _ isStderr: Bool) -> String {
    let keys = isStderr ? ["__stderrp", "stderr"] : ["__stdoutp", "stdout"]
    for key in keys {
        let sel = NSSelectorFromString(key)
        if result.responds(to: sel) {
            return result.perform(sel)?.takeUnretainedValue() as? String ?? ""
        }
    }
    return ""
}

// MARK: - Public models

public struct WCInstalledApp: Codable, Identifiable {
    public var id: String { bundleId }
    public var bundleId: String
    public var name: String
    public var version: String
    public var build: String
    public var path: String
    public var minOS: String
    public var isTrollStore: Bool
    public var isEncrypted: Bool
    public var isSystem: Bool
    public var sizeBytes: Int64

    public init(bundleId: String,
                name: String,
                version: String,
                build: String,
                path: String,
                minOS: String,
                isTrollStore: Bool,
                isEncrypted: Bool,
                isSystem: Bool,
                sizeBytes: Int64) {
        self.bundleId = bundleId
        self.name = name
        self.version = version
        self.build = build
        self.path = path
        self.minOS = minOS
        self.isTrollStore = isTrollStore
        self.isEncrypted = isEncrypted
        self.isSystem = isSystem
        self.sizeBytes = sizeBytes
    }
}

public struct WCCommandResult {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let humanMessage: String
    public let rawJSON: [String: Any]

    public var succeeded: Bool { exitCode == 0 }

    public init(exitCode: Int32,
                 stdout: String,
                 stderr: String,
                 humanMessage: String,
                 rawJSON: [String: Any]) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.humanMessage = humanMessage
        self.rawJSON = rawJSON
    }
}

public struct WCSelfTestItem: Codable, Identifiable {
    public var id: String
    public var title: String
    public var level: String
    public var detail: String
    public var fixHint: String

    public init(id: String, title: String, level: String, detail: String, fixHint: String) {
        self.id = id
        self.title = title
        self.level = level
        self.detail = detail
        self.fixHint = fixHint
    }
}

public struct WCSelfTestReport: Codable {
    public var hostOSVersion: String
    public var deviceModel: String
    public var trollStoreVersion: String
    public var items: [WCSelfTestItem]
    public var overallLevel: String
    public var generatedAt: String

    public init(hostOSVersion: String,
                deviceModel: String,
                trollStoreVersion: String,
                items: [WCSelfTestItem],
                overallLevel: String,
                generatedAt: String) {
        self.hostOSVersion = hostOSVersion
        self.deviceModel = deviceModel
        self.trollStoreVersion = trollStoreVersion
        self.items = items
        self.overallLevel = overallLevel
        self.generatedAt = generatedAt
    }
}

// MARK: - UIKit document interaction retainer

private final class WCDocumentInteractionDelegate: NSObject, UIDocumentInteractionControllerDelegate {
    // The controller is retained by RootBridge; no delegate callbacks are
    // required for presentOpenInMenu(from:in:animated:).
}

// MARK: - RootBridge

public final class RootBridge {
    public static let shared = RootBridge()

    private let taskLock = NSLock()
    private let stagingLock = NSLock()
    private var runningTokens: [UUID: WCCancelToken] = [:]
    private var documentController: UIDocumentInteractionController?
    private var documentDelegate: WCDocumentInteractionDelegate?

    private init() {}

    // MARK: - Executable discovery

    private struct ExecutableStatus {
        var path: String?
        var exists: Bool
        var executable: Bool
        var minOS: String?
        var minOSCompatible: Bool?
    }

    private func executableStatus(at path: String) -> ExecutableStatus {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        let exists = fileManager.fileExists(atPath: path, isDirectory: &isDirectory)
        let executable = exists && !isDirectory.boolValue && fileManager.isExecutableFile(atPath: path)

        guard exists, executable else {
            return ExecutableStatus(path: nil, exists: exists, executable: executable,
                                    minOS: nil, minOSCompatible: nil)
        }

        let minOS = try? WCSubprocess.minimumOSVersionForMachO(atPath: path)
        let hostVersion = UIDevice.current.systemVersion
        if let minOS, !minOS.isEmpty {
            let comparison = WCSubprocess.compareVersion(minOS, toVersion: hostVersion)
            return ExecutableStatus(path: path, exists: true, executable: true,
                                    minOS: minOS, minOSCompatible: comparison != ComparisonResult.orderedDescending)
        }

        // A missing minOS load command is not treated as a hard incompatibility.
        return ExecutableStatus(path: path, exists: true, executable: true,
                                minOS: nil, minOSCompatible: true)
    }

    private func bundledExecutableStatus(_ name: String) -> ExecutableStatus {
        let path = (Bundle.main.bundlePath as NSString).appendingPathComponent(name)
        let direct = executableStatus(at: path)
        let resolved: ExecutableStatus
        if direct.executable {
            resolved = direct
        } else if direct.exists {
            // 部分 TrollStore（含第三方修改版）解包时不保留嵌套 Mach-O 的 +x 权限，
            // 且外壳对 .app 目录无写权限。字节原样复制到 App 私有目录并设 0755 后，
            // Mach-O 与代码签名内容不变，不改动系统与包内原始文件。
            if let staged = stageBundledExecutableForExecution(name: name, sourcePath: path) {
                resolved = executableStatus(at: staged)
            } else {
                resolved = direct
            }
        } else {
            resolved = direct
        }
        if name == "ldid", let resolvedPath = resolved.path, resolved.executable {
            // patch-helper 桥接层通过 WHALE_LDID 环境变量优先定位外部 ldid。
            setenv("WHALE_LDID", resolvedPath, 1)
        }
        return resolved
    }

    private func stageBundledExecutableForExecution(name: String, sourcePath: String) -> String? {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        stagingLock.lock()
        defer { stagingLock.unlock() }

        let fm = FileManager.default
        guard let supportDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let binDir = supportDir.appendingPathComponent("BundledHelpers", isDirectory: true)
        let dest = binDir.appendingPathComponent(name)
        do {
            try fm.createDirectory(
                at: binDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o755)]
            )
            let srcAttrs = try? fm.attributesOfItem(atPath: sourcePath)
            let srcSize = (srcAttrs?[.size] as? NSNumber)?.int64Value ?? -1
            let dstAttrs = try? fm.attributesOfItem(atPath: dest.path)
            let dstSize = (dstAttrs?[.size] as? NSNumber)?.int64Value ?? -2

            if srcSize != dstSize || !fm.isExecutableFile(atPath: dest.path) {
                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }
                try fm.copyItem(atPath: sourcePath, toPath: dest.path)
            }
            try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: dest.path)
            guard fm.isExecutableFile(atPath: dest.path) else { return nil }
            return dest.path
        } catch {
            return nil
        }
    }

    public func findBundledExecutable(_ name: String) -> String? {
        let status = bundledExecutableStatus(name)
        guard status.executable, status.minOSCompatible != false else { return nil }
        return status.path
    }

    // MARK: - Synchronous/asynchronous process execution

    @discardableResult
    public func runCommand(executable: String,
                           arguments: [String],
                           rootPersona: Bool,
                           environment: [String: String]?,
                           timeout: TimeInterval,
                           onOutput: ((String) -> Void)?) -> WCCommandResult {
        let requestedRootPersona = rootPersona
        let effectiveRootPersona = requestedRootPersona &&
            WCInstallCommand.allowsElevatedPersona(
                executable: executable,
                arguments: arguments
            )

        let result = WCSubprocess.runExecutable(
            executable,
            arguments: arguments,
            rootPersona: effectiveRootPersona,
            timeout: timeout,
            environment: environment,
            onOutput: onOutput,
            cancellationToken: nil
        )

        var raw: [String: Any] = [
            "exitCode": result.exitCode,
            "stdout": wcSubprocessStream(result, false),
            "stderr": wcSubprocessStream(result, true),
            "timedOut": result.timedOut,
            "spawnFailed": result.spawnFailed,
            "spawnError": result.spawnError,
            "rootPersonaRequested": requestedRootPersona,
            "rootPersonaUsed": effectiveRootPersona
        ]
        if requestedRootPersona && !effectiveRootPersona {
            raw["rootPersonaDowngraded"] = true
            raw["rootPersonaDowngradeReason"] =
                "only install and read-only extract may use the root helper persona"
        }

        if let object = RootBridge.jsonObject(from: wcSubprocessStream(result, false)) {
            raw["json"] = object
            for (key, value) in object where raw[key] == nil {
                raw[key] = value
            }
        }

        let message = WCInstallCommand.humanMessage(
            exitCode: result.exitCode,
            stdout: wcSubprocessStream(result, false),
            stderr: wcSubprocessStream(result, true)
        )
        raw["humanMessage"] = message

        if WCInstallCommand.isForceConflict(result.exitCode) {
            raw["requiresForce"] = true
            raw["canForce"] = true
        }
        if WCInstallCommand.isNonFatalWarning(result.exitCode) {
            raw["nonFatalWarning"] = true
        }
        if result.exitCode == WCInstallCommand.helperEncryptedApp {
            raw["encrypted"] = true
        }

        return WCCommandResult(
            exitCode: result.exitCode,
            stdout: wcSubprocessStream(result, false),
            stderr: wcSubprocessStream(result, true),
            humanMessage: message,
            rawJSON: raw
        )
    }

    public func runCommandAsync(executable: String,
                                arguments: [String],
                                rootPersona: Bool,
                                environment: [String: String]?,
                                onProgress: @escaping (String) -> Void,
                                completion: @escaping (WCCommandResult) -> Void) -> UUID {
        let token = WCCancelToken()
        let taskID = UUID()

        taskLock.lock()
        runningTokens[taskID] = token
        taskLock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = self.runCommand(
                executable: executable,
                arguments: arguments,
                rootPersona: rootPersona,
                environment: environment,
                timeout: 0,
                onOutput: onProgress
            )

            self.taskLock.lock()
            self.runningTokens.removeValue(forKey: taskID)
            self.taskLock.unlock()

            DispatchQueue.main.async {
                completion(result)
            }
        }

        return taskID
    }

    public func cancelCommand(token: UUID) {
        taskLock.lock()
        let processToken = runningTokens[token]
        taskLock.unlock()
        processToken?.cancel()
    }

    // MARK: - Installation

    /// 安装前强制安全闸：所有调用 installIPA 的 UI 与协调器统一经过此检查，
    /// 在任何 helper 调用或 TrollStore URL Scheme 兜底之前生效。
    private func preInstallSafetyCheck(ipaPath: String, force: Bool) -> WCCommandResult? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: ipaPath) else {
            return WCCommandResult(
                exitCode: 166,
                stdout: "",
                stderr: "IPA not found: \(ipaPath)",
                humanMessage: "IPA 文件不存在或当前进程无法读取。",
                rawJSON: ["blockedBySafetyPolicy": true, "reason": "ipa-missing"]
            )
        }

        func volumeSpace(_ dirPath: String) -> (free: UInt64, total: UInt64)? {
            guard let attrs = try? fm.attributesOfFileSystem(forPath: dirPath),
                  let free = (attrs[.systemFreeSize] as? NSNumber)?.uint64Value,
                  let total = (attrs[.systemSize] as? NSNumber)?.uint64Value,
                  total > 0 else { return nil }
            return (free, total)
        }

        let ipaSize = ((try? fm.attributesOfItem(atPath: ipaPath))?[.size] as? NSNumber)?.uint64Value ?? 0
        var volumePaths = [NSHomeDirectory(), (ipaPath as NSString).deletingLastPathComponent]
        let tempDir = NSTemporaryDirectory()
        if !tempDir.isEmpty { volumePaths.append(tempDir) }
        for dirPath in volumePaths {
            guard let v = volumeSpace(dirPath) else { continue }
            if !AppSafetyPolicy.hasSufficientInstallSpace(inputBytes: ipaSize, freeBytes: v.free, totalVolumeBytes: v.total) {
                let budget = AppSafetyPolicy.installDiskBudget(inputBytes: ipaSize, totalVolumeBytes: v.total)
                let reserveText = budget.map { AppSafetyPolicy.formatByteSize($0.safetyReserveBytes) } ?? "8.00 GB"
                return WCCommandResult(
                    exitCode: 28,
                    stdout: "",
                    stderr: "insufficient disk reserve at \(dirPath)",
                    humanMessage: "为保护系统稳定性，安装前磁盘安全预检已拦截：安装后设备仍需保留至少 \(reserveText) 的安全底线空间（防止覆盖写入失败 178 或系统存储耗尽）。请先清理缓存/空间后再试。",
                    rawJSON: ["blockedBySafetyPolicy": true, "reason": "disk-reserve"]
                )
            }
        }

        let probeDict = WhaleCoreJSON.stringDictionary(WhaleCore.probeIPA(ipaPath))
        let bundleId = ((probeDict["bundleId"] as? String) ?? (probeDict["CFBundleIdentifier"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let probeProtected = (probeDict["isProtectedBundleId"] as? Bool) == true

        func blocked179(_ detail: String) -> WCCommandResult {
            WCCommandResult(
                exitCode: 179,
                stdout: "",
                stderr: detail,
                humanMessage: "目标属于系统内置 App 或受保护的 TrollStore 本体，官方安装器已拦截（未做任何修改）。小鲸前置安全保护已提前拦截：\(detail)",
                rawJSON: ["blockedBySafetyPolicy": true, "reason": detail]
            )
        }

        if bundleId.isEmpty {
            return WCCommandResult(
                exitCode: 31,
                stdout: "",
                stderr: "unable to identify CFBundleIdentifier from IPA",
                humanMessage: "无法从该 IPA 的 Info.plist 读取有效 Bundle ID，小鲸安全策略已拒绝安装（未做任何修改）。",
                rawJSON: ["blockedBySafetyPolicy": true, "reason": "unidentified-bundle-id"]
            )
        }
        if probeProtected || AppSafetyPolicy.isProtectedBundleId(bundleId) {
            return blocked179("目标 Bundle ID（\(bundleId)）属于受保护标识。")
        }

        let installed = self.listInstalledApps()
        let matching = installed.filter { $0.bundleId.lowercased() == bundleId.lowercased() }
        for app in matching where AppSafetyPolicy.isProtectedInstalledTarget(bundleId: app.bundleId, isSystem: app.isSystem, bundlePath: app.path) {
            return blocked179("已装目标 \(bundleId) 位于系统或非用户容器路径（\(app.path.isEmpty ? "未知路径" : app.path)）。")
        }

        if force {
            let candidates: [(isSystem: Bool, path: String)] = matching.map { ($0.isSystem, $0.path) }
            let verdict = AppSafetyPolicy.evaluateForceInstall(bundleId: bundleId, installedCandidates: candidates)
            if !verdict.allowed {
                return WCCommandResult(
                    exitCode: 207,
                    stdout: "",
                    stderr: "force install blocked by Whale safety policy: \(verdict.reason)",
                    humanMessage: verdict.reason + "\n小鲸安全策略已拦截本次强制覆盖，原应用未被修改。建议选择“共存分身”安装。",
                    rawJSON: ["blockedBySafetyPolicy": true, "reason": verdict.reason]
                )
            }
        }
        return nil
    }

    public func installIPA(at path: String,
                           force: Bool,
                           completion: @escaping (WCCommandResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }

            if let blocked = self.preInstallSafetyCheck(ipaPath: path, force: force) {
                DispatchQueue.main.async { completion(blocked) }
                return
            }

            let helperPath = self.findBundledExecutable("install-helper")

            guard let helperPath else {
                let opened = self.installViaURLScheme(ipaPath: path)
                let result = WCCommandResult(
                    exitCode: opened ? 0 : -200,
                    stdout: opened ? "fallback=apple-magnifier-url-scheme" : "",
                    stderr: opened ? "" : "install-helper unavailable and URL scheme could not be initiated",
                    humanMessage: opened
                        ? "未找到可用的内置 install-helper，已尝试通过 TrollStore URL Scheme 打开安装。"
                        : "内置 install-helper 不可用，且无法发起 TrollStore URL Scheme 安装。",
                    rawJSON: ["fallback": "url-scheme", "urlSchemeOpened": opened]
                )
                DispatchQueue.main.async { completion(result) }
                return
            }

            let arguments = WCInstallCommand.installArguments(
                ipaPath: path,
                force: force,
                method: .custom
            )
            let result = self.runCommand(
                executable: helperPath,
                arguments: arguments,
                rootPersona: true,
                environment: nil,
                timeout: 600,
                onOutput: nil
            )

            // Only missing/root-environment failure automatically opens the
            // external URL flow.  171, 180, 183 etc. are returned to the UI so
            // the user can explicitly confirm overwrite or choose share.
            if result.rawJSON["spawnFailed"] as? Bool == true ||
                WCInstallCommand.isEnvironmentUnsupported(
                    exitCode: result.exitCode,
                    stdout: result.stdout,
                    stderr: result.stderr,
                    spawnError: result.rawJSON["spawnError"] as? Int32 ?? 0
                ) {
                let opened = self.installViaURLScheme(ipaPath: path)
                if opened {
                    var raw = result.rawJSON
                    raw["fallback"] = "url-scheme"
                    raw["urlSchemeOpened"] = true
                    let fallback = WCCommandResult(
                        exitCode: result.exitCode,
                        stdout: result.stdout,
                        stderr: result.stderr,
                        humanMessage: result.humanMessage + "\n已尝试改用 TrollStore URL Scheme。",
                        rawJSON: raw
                    )
                    DispatchQueue.main.async { completion(fallback) }
                    return
                }
            }

            DispatchQueue.main.async { completion(result) }
        }
    }

    public func installViaURLScheme(ipaPath: String) -> Bool {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: ipaPath) else { return false }

        let sourceURL = URL(fileURLWithPath: ipaPath)
        // File copying may be slow; do it on the caller's queue before hopping
        // to the main thread for UIApplication.open.
        let accessibleURL = copyToSharedDocumentsIfNeeded(sourceURL) ?? sourceURL

        var components = URLComponents()
        components.scheme = "apple-magnifier"
        components.host = "install"
        components.queryItems = [
            URLQueryItem(name: "url", value: accessibleURL.absoluteString)
        ]
        guard let url = components.url else { return false }

        let openURL: () -> Bool = {
            UIApplication.shared.open(url, options: [:]) { success in
                if !success {
                    NSLog("[RootBridge] apple-magnifier open failed: %@", url.absoluteString)
                }
            }
            return true
        }

        if Thread.isMainThread {
            return openURL()
        }

        var result = false
        DispatchQueue.main.sync { result = openURL() }
        return result
    }

    private func copyToSharedDocumentsIfNeeded(_ sourceURL: URL) -> URL? {
        let fileManager = FileManager.default
        let sharedDirectory = URL(fileURLWithPath: "/var/mobile/Documents/WhaleCompat/Installs",
                                   isDirectory: true)

        do {
            try fileManager.createDirectory(at: sharedDirectory,
                                             withIntermediateDirectories: true,
                                             attributes: nil)
            let destination = sharedDirectory.appendingPathComponent(sourceURL.lastPathComponent)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: sourceURL, to: destination)
            return destination
        } catch {
            // The app may still be able to expose the original sandbox file
            // through a document interaction controller.
            return nil
        }
    }

    public func openInTrollStore(ipaPath: String) -> Bool {
        let perform: () -> Bool = {
            guard FileManager.default.fileExists(atPath: ipaPath),
                  let window = Self.keyWindow() else { return false }

            let url = URL(fileURLWithPath: ipaPath)
            let controller = UIDocumentInteractionController(url: url)
            let delegate = WCDocumentInteractionDelegate()
            controller.delegate = delegate
            self.documentController = controller
            self.documentDelegate = delegate

            let presented = controller.presentOpenInMenu(
                from: window.bounds,
                in: window,
                animated: true
            )
            if !presented {
                _ = controller.presentOptionsMenu(from: window.bounds, in: window, animated: true)
            }
            return true
        }

        if Thread.isMainThread {
            return perform()
        }
        var result = false
        DispatchQueue.main.sync { result = perform() }
        return result
    }

    public func shareFile(at path: String, from viewController: UIViewController?) {
        let present: () -> Void = {
            guard FileManager.default.fileExists(atPath: path) else { return }
            let url = URL(fileURLWithPath: path)
            let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)

            if let sourceView = viewController?.view ?? Self.keyWindow() {
                activityVC.popoverPresentationController?.sourceView = sourceView
                activityVC.popoverPresentationController?.sourceRect = CGRect(
                    x: sourceView.bounds.midX,
                    y: sourceView.bounds.midY,
                    width: 0,
                    height: 0
                )
            }

            let topVC = viewController ?? Self.topViewController()
            topVC?.present(activityVC, animated: true)
        }

        if Thread.isMainThread {
            present()
        } else {
            DispatchQueue.main.async(execute: present)
        }
    }

    // MARK: - Installed app management

    public func uninstallApp(bundleId: String,
                             completion: @escaping (WCCommandResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            // Security/data-protection policy: do not spawn official
            // uninstall/uninstall-path.  Those commands can delete the app's
            // data and shared containers.  Rollback is overwrite-install only.
            let message = "为保护应用数据，小鲸兼容不提供一键卸载（卸载会删除应用数据容器与共享容器）。如需卸载请在 TrollStore 中由您手动确认操作；小鲸的回滚仅通过覆盖安装原版本进行，不会删除数据。"
            let result = WCCommandResult(
                exitCode: WCInstallCommand.helperUnsupportedCommand,
                stdout: "",
                stderr: "uninstall is disabled by the WhaleCompat command allowlist",
                humanMessage: message,
                rawJSON: [
                    "ok": false,
                    "code": WCInstallCommand.helperUnsupportedCommand,
                    "error": "uninstall disabled to protect application and shared containers",
                    "bundleId": bundleId
                ]
            )
            DispatchQueue.main.async { completion(result) }
        }
    }

    public func listInstalledApps() -> [WCInstalledApp] {
        // Core: mobile persona first.  LSApplicationManager private
        // canLaunchApplicationType: / applicationProxiesFor Bundle identifiers.
        let mobileApps = listInstalledAppsViaLSApplication()
        if !mobileApps.isEmpty {
            return mobileApps
        }

        guard let helper = findBundledHelperForListing() else {
            return []
        }

        let args = ["list-installed"]
        let result = runCommand(
            executable: helper,
            arguments: args,
            rootPersona: false,
            environment: nil,
            timeout: 30,
            onOutput: nil
        )

        if result.exitCode != 0 {
            return []
        }

        guard let data = result.stdout.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }

        return array.compactMap { dict in
            let bundleId = (dict["bundleId"] as? String) ?? (dict["CFBundleIdentifier"] as? String) ?? ""
            guard !bundleId.isEmpty else { return nil }
            let name = (dict["name"] as? String) ?? (dict["CFBundleDisplayName"] as? String) ?? (dict["CFBundleName"] as? String) ?? bundleId
            let version = (dict["version"] as? String) ?? (dict["CFBundleShortVersionString"] as? String) ?? ""
            let build = (dict["build"] as? String) ?? (dict["CFBundleVersion"] as? String) ?? ""
            let path = (dict["path"] as? String) ?? (dict["bundlePath"] as? String) ?? ""
            let minOS = (dict["minOS"] as? String) ?? (dict["MinimumOSVersion"] as? String) ?? ""
            let isTrollStore = (dict["isTrollStore"] as? Bool) ?? false
            let isEncrypted = (dict["isEncrypted"] as? Bool) ?? false
            let isSystem = (dict["isSystem"] as? Bool) ?? bundleId.hasPrefix("com.apple.")
            let sizeBytes: Int64 = {
                if let n = dict["sizeBytes"] as? NSNumber { return n.int64Value }
                if let n = dict["sizeBytes"] as? Int64 { return n }
                if let n = dict["sizeBytes"] as? Int { return Int64(n) }
                return 0
            }()
            return WCInstalledApp(
                bundleId: bundleId,
                name: name,
                version: version,
                build: build,
                path: path,
                minOS: minOS,
                isTrollStore: isTrollStore,
                isEncrypted: isEncrypted,
                isSystem: isSystem,
                sizeBytes: sizeBytes
            )
        }
    }

    private func findBundledHelperForListing() -> String? {
        return findBundledExecutable("install-helper")
    }

    private func listInstalledAppsViaLSApplication() -> [WCInstalledApp] {
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type else {
            return []
        }
        let defaultWorkspaceSel = NSSelectorFromString("defaultWorkspace")
        guard workspaceClass.responds(to: defaultWorkspaceSel),
              let workspace = workspaceClass.perform(defaultWorkspaceSel)?.takeUnretainedValue() as? NSObject else {
            return []
        }

        // applicationProxiesForBundleIdentifiers: is expensive with nil; prefer
        // installedApplications / allApplications on modern iOS.
        var proxies: [NSObject] = []
        for selectorName in ["allApplications", "installedApplications"] {
            let sel = NSSelectorFromString(selectorName)
            if workspace.responds(to: sel),
               let result = workspace.perform(sel)?.takeUnretainedValue() as? [NSObject] {
                proxies = result
                break
            }
        }

        return proxies.compactMap { proxy in
            guard let bundleId = Self.stringValue(proxy, "bundleIdentifier"), !bundleId.isEmpty else {
                return nil
            }
            let name = Self.stringValue(proxy, "localizedName") ?? bundleId
            let version = Self.stringValue(proxy, "shortVersionString") ?? ""
            let build = Self.stringValue(proxy, "bundleVersion") ?? ""
            var path = ""
            if proxy.responds(to: NSSelectorFromString("bundleURL")),
               let url = proxy.perform(NSSelectorFromString("bundleURL"))?.takeUnretainedValue() as? URL {
                path = url.path
            }
            let minOS = Self.stringValue(proxy, "minimumOSVersion") ?? ""
            let appType = Self.stringValue(proxy, "applicationType") ?? ""
            let isSystem = appType.lowercased() == "system"
            let isTrollStore = path.contains("TrollStore") || bundleId == "com.opa334.TrollStore"
            return WCInstalledApp(
                bundleId: bundleId,
                name: name,
                version: version,
                build: build,
                path: path,
                minOS: minOS,
                isTrollStore: isTrollStore,
                isEncrypted: false,
                isSystem: isSystem,
                sizeBytes: 0
            )
        }
    }

    // MARK: - Entitlements / Self-test support

    private func selfTestEntitlements() -> [String: Any] {
        guard let task = SecTaskCreateFromSelf(nil) else { return [:] }
        let value = SecTaskCopyValuesForEntitlements(task, ["platform-application", "com.apple.private.security.no-sandbox", "com.apple.private.security.storage.AppBundles", "com.apple.private.security.storage.AppDataContainers"] as CFArray, nil)
        return (value as? [String: Any]) ?? [:]
    }

    public func selfTestReport() -> WCSelfTestReport {
        let hostOS = UIDevice.current.systemVersion
        var sysinfo = utsname()
        uname(&sysinfo)
        let machine = withUnsafePointer(to: &sysinfo.machine) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MemoryLayout.size(ofValue: sysinfo.machine))) { cstr in
                String(cString: cstr)
            }
        }

        var items: [WCSelfTestItem] = []

        // Host OS: iOS 16-17.3 preferred for Encore, others direct-only or yellow.
        if hostOS.hasPrefix("16.") || hostOS.hasPrefix("17.0") || hostOS.hasPrefix("17.1") || hostOS.hasPrefix("17.2") || hostOS.hasPrefix("17.3") {
            items.append(WCSelfTestItem(id: "host-os", title: "宿主系统版本", level: "green", detail: "iOS \(hostOS)（\(machine)）适合 Encore 引擎区间。", fixHint: "无需处理。"))
        } else {
            items.append(WCSelfTestItem(id: "host-os", title: "宿主系统版本", level: "yellow", detail: "iOS \(hostOS) 超出 Encore 首选区间，可尝试直注模式。", fixHint: "使用直注模式并关闭 Encore。"))
        }

        // TrollStore availability
        let tsBundleId = "com.opa334.TrollStore"
        var tsLevel = "yellow"
        var tsDetail = "未确认官方 TrollStore Bundle ID，可能为魔改版本；安装可通过 URL Scheme 兜底。"
        if UIApplication.shared.canOpenURL(URL(string: "trollstore://")!) {
            tsLevel = "green"
            tsDetail = "TrollStore URL Scheme 可用。"
        } else if trollStoreVersion() != nil {
            tsLevel = "green"
            tsDetail = "检测到 TrollStore \(trollStoreVersion() ?? "")。"
        }
        items.append(WCSelfTestItem(id: "trollstore", title: "TrollStore 环境", level: tsLevel, detail: tsDetail, fixHint: "如使用第三方魔改 TrollStore，安装失败时可改用分享导出 IPA。"))
        _ = tsBundleId

        let ent = selfTestEntitlements()
        let requiredEnts = [
            ("platform-application", "platform-application"),
            ("com.apple.private.security.no-sandbox", "no-sandbox"),
            ("com.apple.private.security.storage.AppBundles", "storage.AppBundles"),
            ("com.apple.private.security.storage.AppDataContainers", "storage.AppDataContainers")
        ]
        for (key, label) in requiredEnts {
            let has = (ent[key] as? Bool) ?? false
            let level = has ? "green" : "yellow"
            let detail = has ? "已具备 \(label)。" : "当前为基线权限签名，未授予 \(label)；转换不依赖该项，安装走 URL Scheme 兜底。"
            items.append(WCSelfTestItem(id: "ent-\(label)", title: "外壳权限：\(label)", level: level, detail: detail, fixHint: has ? "无需处理。" : "无需补签私有权限，保持基线签名避免 lsd 181。"))
        }

        // Bundled helpers
        let helpers = [
            ("install-helper", true),
            ("patch-helper", false),
            ("ldid", false)
        ]
        for (name, required) in helpers {
            let status = bundledExecutableStatus(name)
            let levelOK = status.exists && status.executable
            let level: String
            if levelOK {
                level = "green"
            } else {
                level = "yellow"
            }
            let detail = levelOK ? "可执行，最低系统版本 \(status.minOS ?? "?")。" : "不可直接执行，App 会自动尝试私有目录暂存或回退内置签名/URL Scheme。"
            items.append(WCSelfTestItem(id: name, title: "内置工具 \(name)", level: level, detail: detail, fixHint: levelOK ? "无需处理。" : "若功能不可用请检查磁盘空间或改用分享导出。"))
            _ = required
        }

        // Disk space: show 1 decimal place and warn under 5GB.
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
        let freeBytes = (attrs?[.systemFreeSize] as? NSNumber)?.doubleValue ?? 0
        let freeGB = freeBytes / (1024.0 * 1024.0 * 1024.0)
        let diskLevel = freeGB >= 5.0 ? "green" : (freeGB >= 2.0 ? "yellow" : "red")
        items.append(WCSelfTestItem(
            id: "disk",
            title: "可用磁盘空间",
            level: diskLevel,
            detail: String(format: "约 %.1f GB 可用", freeGB),
            fixHint: freeGB >= 5.0 ? "空间充足。" : "请先清理出至少 5GB 可用空间，避免转换过程中空间不足。"
        ))

        let hasRed = items.contains { $0.level == "red" }
        let overall = hasRed ? "red" : (items.contains { $0.level == "yellow" } ? "yellow" : "green")
        return WCSelfTestReport(
            hostOSVersion: hostOS,
            deviceModel: machine,
            trollStoreVersion: trollStoreVersion() ?? "",
            items: items,
            overallLevel: overall,
            generatedAt: ISO8601DateFormatter().string(from: Date())
        )
    }

    public func installViaURLSchemeOrHelper(ipaPath: String) async -> Bool {
        let installedBefore = listInstalledApps()
        _ = installedBefore
        return await withCheckedContinuation { continuation in
            installIPA(at: ipaPath, force: false) { result in
                continuation.resume(returning: result.succeeded)
            }
        }
    }

    private func listInstalledApps() -> [WCInstalledApp] {
        return listInstalledApps()
    }

    private static func stringValue(_ proxy: NSObject, _ key: String) -> String? {
        let sel = NSSelectorFromString(key)
        guard proxy.responds(to: sel) else { return nil }
        return proxy.perform(sel)?.takeUnretainedValue() as? String
    }
}

extension RootBridge {
    public func verifyIPAFile(at path: String, expectedSHA256: String?) -> Bool {
        guard let expected = expectedSHA256, !expected.isEmpty else { return false }
        guard let actual = try? PureSHA256.hexOfFile(at: path) else { return false }
        return actual.lowercased() == expected.lowercased()
    }
}
