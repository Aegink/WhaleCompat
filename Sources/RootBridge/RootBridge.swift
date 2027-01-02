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
        // 魔改 TrollStore 有时把嵌套 helper 的权限位解成 0644。若文件属当前用户（mobile），
        // POSIX chmod 只需文件属主权限（不要求父目录可写），且不改动 Mach-O 字节与代码签名。
        if FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int32(0o755))], ofItemAtPath: path)
        }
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
            let free = SafeVolumeCapacity.availableFreeBytes(forPath: dirPath)
            guard let attrs = try? fm.attributesOfFileSystem(forPath: dirPath),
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
        // Mobile persona first: LSApplicationWorkspace/LSApplicationProxy can
        // enumerate installed apps without root.  Only when that enumeration
        // is empty do we use the helper, and the read-only helper call also
        // runs without persona 99.
        let mobileApps = listInstalledAppsViaLSApplicationProxy()
        if !mobileApps.isEmpty {
            return mobileApps
        }

        guard let helper = findBundledExecutable("install-helper") else {
            return mobileApps
        }

        let result = runCommand(executable: helper,
                                arguments: WCInstallCommand.listInstalledArguments(),
                                rootPersona: false,
                                environment: nil,
                                timeout: 30,
                                onOutput: nil)
        if result.exitCode == 0,
           let data = result.stdout.data(using: .utf8),
           let apps = try? JSONDecoder().decode([WCInstalledApp].self, from: data),
           !apps.isEmpty {
            return apps
        }

        return mobileApps
    }

    public func extractInstalledApp(bundleId: String, toIpaPath: String) -> WCCommandResult {
        guard let helper = findBundledExecutable("install-helper") else {
            return WCCommandResult(
                exitCode: -200,
                stdout: "",
                stderr: "install-helper not found",
                humanMessage: "未找到 install-helper，无法导出应用。",
                rawJSON: ["error": "helper-missing"]
            )
        }

        func encryptedResult(from source: WCCommandResult, elevatedRetry: Bool) -> WCCommandResult {
            var raw = source.rawJSON
            raw["encrypted"] = true
            if elevatedRetry { raw["readOnlyElevatedRetry"] = true }
            let note = elevatedRetry
                ? "\n只读提取需要临时使用安装器权限；该操作不会修改或删除应用数据。"
                : ""
            return WCCommandResult(
                exitCode: source.exitCode,
                stdout: source.stdout,
                stderr: source.stderr,
                humanMessage: "该应用仍包含 FairPlay 加密二进制，不能直接导出为未加密 IPA。" + note,
                rawJSON: raw
            )
        }

        // Mobile-persona extraction first.  The App has no-sandbox and
        // storage.AppBundles entitlements; only fall back to a one-time
        // elevated read-only retry when that attempt fails.
        let mobileResult = runCommand(
            executable: helper,
            arguments: WCInstallCommand.extractArguments(bundleId: bundleId, outputIpaPath: toIpaPath),
            rootPersona: false,
            environment: nil,
            timeout: 600,
            onOutput: nil
        )

        if mobileResult.exitCode == 0 {
            return mobileResult
        }
        if mobileResult.exitCode == WCInstallCommand.helperEncryptedApp {
            return encryptedResult(from: mobileResult, elevatedRetry: false)
        }

        let elevatedResult = runCommand(
            executable: helper,
            arguments: WCInstallCommand.extractArguments(bundleId: bundleId, outputIpaPath: toIpaPath),
            rootPersona: true,
            environment: nil,
            timeout: 600,
            onOutput: nil
        )

        if elevatedResult.exitCode == WCInstallCommand.helperEncryptedApp {
            return encryptedResult(from: elevatedResult, elevatedRetry: true)
        }

        var raw = elevatedResult.rawJSON
        raw["readOnlyElevatedRetry"] = true
        let note = "只读提取需要临时使用安装器权限；该操作不会修改或删除应用数据。"
        let humanMessage = elevatedResult.humanMessage.isEmpty
            ? note
            : elevatedResult.humanMessage + "\n" + note

        return WCCommandResult(
            exitCode: elevatedResult.exitCode,
            stdout: elevatedResult.stdout,
            stderr: elevatedResult.stderr,
            humanMessage: humanMessage,
            rawJSON: raw
        )
    }

    // MARK: - TrollStore detection

    public func trollStoreVersion() -> String? {
        guard let proxyClass = NSClassFromString("LSApplicationProxy") as? NSObject.Type else {
            return nil
        }

        let selector = NSSelectorFromString("applicationProxyForIdentifier:")
        guard proxyClass.responds(to: selector) else { return nil }

        let proxy = proxyClass.perform(selector, with: "com.opa334.TrollStore")?.takeUnretainedValue()
        guard let proxyObject = proxy as? NSObject else { return nil }

        if let version = Self.stringValue(proxyObject, "bundleVersion"), !version.isEmpty {
            return version
        }
        if let shortVersion = Self.stringValue(proxyObject, "shortVersionString"), !shortVersion.isEmpty {
            return shortVersion
        }
        return nil
    }

    // MARK: - First-run self test

    public func runSelfTest(patchHelperPath: String?,
                            enginePackPath: String?,
                            engineSHAOK: Bool) -> WCSelfTestReport {
        let hostVersion = UIDevice.current.systemVersion
        var machine = utsname()
        uname(&machine)
        let deviceModel = withUnsafePointer(to: &machine.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
        }

        var items: [WCSelfTestItem] = []

        // 1. Host OS / Encore compatibility.
        let versionParts = hostVersion.split(separator: ".").compactMap { Int($0) }
        let major = versionParts.first ?? 0
        let minor = versionParts.count > 1 ? versionParts[1] : 0
        let hostLevel: String
        let hostDetail: String
        if major == 16 {
            hostLevel = "green"
            hostDetail = "iOS \(hostVersion) 位于 Encore 支持区间；仍需以实际漏洞和引擎资源为准。"
        } else if major == 17 && minor <= 3 {
            hostLevel = "yellow"
            hostDetail = "iOS \(hostVersion) 可匹配 17.0–17.3 引擎资源，但官方 TrollStore 安装兼容性取决于漏洞/签名环境。"
        } else if major == 15 {
            hostLevel = "yellow"
            hostDetail = "iOS \(hostVersion) 不支持 Encore 模式，但直注/签名与 RootHelper 流程仍可尝试。"
        } else if major >= 18 {
            hostLevel = "red"
            hostDetail = "iOS \(hostVersion) 高于当前固定引擎和 TrollStore 2.1.1 的验证范围。"
        } else {
            hostLevel = "red"
            hostDetail = "iOS \(hostVersion) 低于部署目标或不在当前验证范围内。"
        }
        items.append(WCSelfTestItem(
            id: "host-os",
            title: "宿主系统与引擎兼容性",
            level: hostLevel,
            detail: hostDetail,
            fixHint: "若使用 Encore，请使用 iOS 16.x 或已适配的 17.0–17.3；其他版本优先尝试直注模式。"
        ))

        // 2. TrollStore.
        let tsVersion = trollStoreVersion()
        let tsLevel: String
        let tsDetail: String
        if let tsVersion {
            if tsVersion.hasPrefix("2.") {
                tsLevel = "green"
                tsDetail = "检测到 TrollStore \(tsVersion)，与固定 RootHelper 2.1.1 命令模型兼容。"
            } else if tsVersion.hasPrefix("1.") {
                tsLevel = "yellow"
                tsDetail = "检测到 TrollStore \(tsVersion)（1.x）。已使用保守参数构造；如旧版命令不同，需要按实际 helper 输出调整。"
            } else {
                tsLevel = "yellow"
                tsDetail = "检测到 TrollStore 版本 \(tsVersion)，但不是已验证的 2.x 版本。"
            }
        } else {
            // LSApplicationProxy 在无 canmaplsdatabase 权限的沙箱下常返回 nil，
            // 第三方修改版 TrollStore 也可能使用自定义 Bundle ID。补查自身安装标记与 URL Scheme。
            let bundleDir = Bundle.main.bundlePath
            let containerDir = (bundleDir as NSString).deletingLastPathComponent
            let markers = [
                (bundleDir as NSString).appendingPathComponent("_TrollStore"),
                (bundleDir as NSString).appendingPathComponent("_TrollStoreLite"),
                (containerDir as NSString).appendingPathComponent("_TrollStore"),
                (containerDir as NSString).appendingPathComponent("_TrollStoreLite")
            ]
            let hasMarker = markers.contains { FileManager.default.fileExists(atPath: $0) }
            var schemeReachable = false
            let probeSchemes = {
                for s in ["apple-magnifier://", "trollstore://"] {
                    if let u = URL(string: s), UIApplication.shared.canOpenURL(u) {
                        schemeReachable = true
                        break
                    }
                }
            }
            if Thread.isMainThread {
                probeSchemes()
            } else {
                DispatchQueue.main.sync(execute: probeSchemes)
            }

            if hasMarker || schemeReachable {
                tsLevel = "green"
                tsDetail = hasMarker
                    ? "已检测到 TrollStore 安装标记（本外壳由 TrollStore 安装；LSApplicationProxy 未返回版本号不影响使用）。"
                    : "已通过 TrollStore URL Scheme 确认 TrollStore 可用（LSApplicationProxy 未返回版本号）。"
            } else {
                tsLevel = "yellow"
                tsDetail = "未通过 LSApplicationProxy 或安装标记确认 TrollStore（第三方魔改版可能使用自定义 ID 或沙箱限制查询）。安装失败时可使用分享/外部安装方式。"
            }
        }
        items.append(WCSelfTestItem(
            id: "trollstore",
            title: "TrollStore 安装与版本",
            level: tsLevel,
            detail: tsDetail,
            fixHint: "TrollStore 与官方安装器兼容即可；非 TrollStore 环境请使用分享导出 IPA 后手动安装。"
        ))

        // 3. Shell entitlements and runtime behavior.
        let entitlements = currentEntitlements()
        let fileManager = FileManager.default
        let canReadBundles = (try? fileManager.contentsOfDirectory(atPath: "/var/containers/Bundle/Application")) != nil
        let canReadDataContainers = (try? fileManager.contentsOfDirectory(atPath: "/var/mobile/Containers/Data/Application")) != nil

        func entitlementItem(id: String, title: String, key: String,
                             functionalOK: Bool?, successDetail: String,
                             failureDetail: String, fix: String) -> WCSelfTestItem {
            let hasEntitlement = (entitlements?[key] as? Bool) == true
            let level: String
            let detail: String
            if hasEntitlement && functionalOK != false {
                level = "green"
                detail = successDetail
            } else if hasEntitlement {
                level = "yellow"
                detail = failureDetail + "（签名中已包含 \(key)，但运行时探测未通过。）"
            } else {
                // 外壳故意使用 2 键基线签名以避免 lsd 拒绝注册（181 / Code=35）。
                // 沙箱内直注转换和 URL Scheme 安装兜底不依赖这些私有键，标黄而非标红。
                level = "yellow"
                detail = "当前签名采用基线权限（不含 \(key)）。App 内转换、校验与内置签名不受影响，安装失败自动回退 TrollStore URL Scheme；仅安装器特权直装不可用。"
            }
            return WCSelfTestItem(id: id, title: title, level: level, detail: detail, fixHint: fix)
        }

        let baselineHint = "基线签名下保持现状即可（故意不加私有权限以避免 181/Code=35）；转换在沙箱内完成，安装走 TrollStore URL Scheme 兜底。"
        items.append(entitlementItem(
            id: "ent-platform",
            title: "外壳权限：platform-application",
            key: "platform-application",
            functionalOK: true,
            successDetail: "代码签名包含 platform-application。",
            failureDetail: "platform-application 未生效。",
            fix: baselineHint
        ))
        items.append(entitlementItem(
            id: "ent-no-sandbox",
            title: "外壳权限：no-sandbox",
            key: "com.apple.private.security.no-sandbox",
            functionalOK: canReadBundles,
            successDetail: "no-sandbox 已包含，并且可读取 Bundle Application 容器目录。",
            failureDetail: "no-sandbox 已包含，但读取 /var/containers/Bundle/Application 失败。",
            fix: baselineHint
        ))
        items.append(entitlementItem(
            id: "ent-app-bundles",
            title: "外壳权限：storage.AppBundles",
            key: "com.apple.private.security.storage.AppBundles",
            functionalOK: canReadBundles,
            successDetail: "storage.AppBundles 已包含，Bundle 容器目录可枚举。",
            failureDetail: "storage.AppBundles 已包含，但 Bundle 容器枚举失败。",
            fix: baselineHint
        ))
        items.append(entitlementItem(
            id: "ent-data-containers",
            title: "外壳权限：storage.AppDataContainers",
            key: "com.apple.private.security.storage.AppDataContainers",
            functionalOK: canReadDataContainers,
            successDetail: "storage.AppDataContainers 已包含，Data 容器目录可枚举。",
            failureDetail: "storage.AppDataContainers 已包含，但 Data 容器枚举失败。",
            fix: baselineHint
        ))

        // 4. Helper binaries.
        let helperStatus = bundledExecutableStatus("install-helper")
        let patchStatus: ExecutableStatus = {
            if let explicitPath = patchHelperPath, !explicitPath.isEmpty {
                return executableStatus(at: explicitPath)
            }
            return bundledExecutableStatus("patch-helper")
        }()
        let ldidStatus = bundledExecutableStatus("ldid")

        func binaryItem(id: String, title: String, status: ExecutableStatus,
                        missingLevel: String, required: Bool) -> WCSelfTestItem {
            if !status.exists {
                return WCSelfTestItem(id: id, title: title, level: missingLevel,
                                      detail: "Bundle 根目录未找到可执行文件。",
                                      fixHint: "由构建脚本将二进制复制到 WhaleCompat.app 根目录。")
            }
            if !status.executable {
                return WCSelfTestItem(id: id, title: title, level: "yellow",
                                      detail: "魔改 TrollStore 解包未保留该工具的可执行权限（已尝试原地与私有目录恢复 0755）。直注转换与内置签名器不受影响。",
                                      fixHint: "安装自动走巨魔 URL Scheme，无需给外壳加私有权限。")
            }
            if status.minOSCompatible == false {
                return WCSelfTestItem(id: id, title: title, level: "red",
                                      detail: "最低系统版本 \(status.minOS ?? "未知") 高于宿主 \(hostVersion)。",
                                      fixHint: "使用 -miphoneos-version-min=15.0 重新编译。")
            }
            return WCSelfTestItem(
                id: id, title: title, level: "green",
                detail: "路径：\(status.path ?? "")；minOS：\(status.minOS ?? "未知")。",
                fixHint: required ? "保持随包二进制与签名完整。" : "可选工具，缺失时相关高级功能不可用。"
            )
        }

        items.append(binaryItem(id: "binary-install-helper", title: "install-helper",
                                status: helperStatus, missingLevel: "yellow", required: true))
        items.append(binaryItem(id: "binary-patch-helper", title: "patch-helper",
                                status: patchStatus, missingLevel: "yellow", required: false))
        items.append(binaryItem(id: "binary-ldid", title: "ldid",
                                status: ldidStatus, missingLevel: "yellow", required: false))

        // 5. Persona root and official command probe.
        var personaLevel = "yellow"
        var personaDetail = "基线签名下跳过特权直装自检，安装走巨魔 URL Scheme。"
        var personaFix = "无需处理，切勿给外壳补签私有权限（会触发 181/Code=35）。"

        if helperStatus.executable, let helperPath = helperStatus.path {
            // Read-only self-test runs without persona 99.  Elevation is
            // reserved for install and the one-time extract retry.
            let selftest = runCommand(
                executable: helperPath,
                arguments: WCInstallCommand.selfTestArguments(),
                rootPersona: false,
                environment: nil,
                timeout: 8,
                onOutput: nil
            )
            if selftest.exitCode == 0 {
                let uid = RootBridge.jsonObject(from: selftest.stdout)?["uid"] as? NSNumber
                personaLevel = "green"
                personaDetail = "mobile persona 只读自检成功（uid=\(uid?.intValue ?? -1)）：\(selftest.stdout.trimmingCharacters(in: .whitespacesAndNewlines))"
                personaFix = "只读列表/导出优先使用 mobile persona；仅安装和必要的只读提取重试临时使用安装器权限。"
            } else {
                personaLevel = "yellow"
                personaDetail = "mobile 只读自检未通过（code \(selftest.exitCode)）：\(selftest.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
                personaFix = "不影响内置签名器与沙箱内转换；安装时若 helper 环境受限会自动回退 TrollStore URL Scheme。"
            }
        }

        items.append(WCSelfTestItem(
            id: "persona-root",
            title: "install-helper 只读自检（mobile persona）",
            level: personaLevel,
            detail: personaDetail,
            fixHint: personaFix
        ))

        // 6. Disk space.
        let freeBytes = SafeVolumeCapacity.availableFreeBytes(forPath: NSHomeDirectory())
        let freeGBValue = Double(freeBytes) / 1_000_000_000.0
        let diskLevel: String
        if freeGBValue < 2 {
            diskLevel = "red"
        } else if freeGBValue < 5 {
            diskLevel = "yellow"
        } else {
            diskLevel = "green"
        }
        items.append(WCSelfTestItem(
            id: "disk-space",
            title: "剩余磁盘空间",
            level: diskLevel,
            detail: String(format: "约 %.1f GB 可用（与系统储存空间口径一致）。", freeGBValue),
            fixHint: diskLevel == "green" ? "空间充足。" : "转换 IPA 会占用多份解压副本；请先清理出至少 5GB（建议 10GB）可用空间再批量转换。"
        ))

        // 7. Engine pack.
        if let enginePackPath {
            let manifestURL = URL(fileURLWithPath: enginePackPath).appendingPathComponent("manifest.json")
            let librariesURL = URL(fileURLWithPath: enginePackPath).appendingPathComponent("libraries")
            let version17URL = URL(fileURLWithPath: enginePackPath).appendingPathComponent("17.0")
            let manifestExists = fileManager.fileExists(atPath: manifestURL.path)
            let librariesExists = fileManager.fileExists(atPath: librariesURL.path)
            let version17Exists = fileManager.fileExists(atPath: version17URL.path)

            if !engineSHAOK {
                items.append(WCSelfTestItem(
                    id: "engine-pack",
                    title: "Encore 引擎包完整性",
                    level: "red",
                    detail: "manifest 或文件 SHA-256 校验未通过。",
                    fixHint: "重新通过 Scripts/patcher/fetch_engine_pack.py 下载并校验引擎包。"
                ))
            } else if !manifestExists || !librariesExists || !version17Exists {
                items.append(WCSelfTestItem(
                    id: "engine-pack",
                    title: "Encore 引擎包完整性",
                    level: "yellow",
                    detail: "manifest=\(manifestExists) libraries=\(librariesExists) 17.0=\(version17Exists)。",
                    fixHint: "补齐 manifest.json、libraries/ 与默认 17.0/ 资源目录。"
                ))
            } else {
                items.append(WCSelfTestItem(
                    id: "engine-pack",
                    title: "Encore 引擎包完整性",
                    level: "green",
                    detail: "manifest、libraries 与 17.0 资源目录均存在，SHA 校验通过。",
                    fixHint: "无需处理。"
                ))
            }
        } else {
            items.append(WCSelfTestItem(
                id: "engine-pack",
                title: "Encore 引擎包完整性",
                level: "yellow",
                detail: "未配置 enginePackPath；直注模式仍可使用，Encore 模式不可用。",
                fixHint: "在设置中选择已下载并校验的 EnginePack 目录。"
            ))
        }

        let overall: String
        if items.contains(where: { $0.level == "red" }) {
            overall = "red"
        } else if items.contains(where: { $0.level == "yellow" }) {
            overall = "yellow"
        } else {
            overall = "green"
        }

        let formatter = ISO8601DateFormatter()
        return WCSelfTestReport(
            hostOSVersion: hostVersion,
            deviceModel: deviceModel,
            trollStoreVersion: tsVersion ?? "",
            items: items,
            overallLevel: overall,
            generatedAt: formatter.string(from: Date())
        )
    }

    // MARK: - Private helpers

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
            ?? scenes.first?.windows.first
    }

    private static func topViewController(from viewController: UIViewController? = nil) -> UIViewController? {
        let root = viewController ?? keyWindow()?.rootViewController
        guard let root else { return nil }

        if let navigation = root as? UINavigationController {
            return topViewController(from: navigation.visibleViewController)
        }
        if let tabBar = root as? UITabBarController {
            return topViewController(from: tabBar.selectedViewController)
        }
        if let presented = root.presentedViewController {
            return topViewController(from: presented)
        }
        return root
    }

    private static func stringValue(_ object: NSObject, _ selector: String) -> String? {
        let sel = NSSelectorFromString(selector)
        guard object.responds(to: sel) else { return nil }
        let result = object.perform(sel)?.takeUnretainedValue()
        if let string = result as? String { return string }
        if let number = result as? NSNumber { return number.stringValue }
        return nil
    }

    private static func jsonObject(from text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
        else { return nil }
        return object
    }

    private func listInstalledAppsViaLSApplicationProxy() -> [WCInstalledApp] {
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type else {
            return []
        }
        let defaultSelector = NSSelectorFromString("defaultWorkspace")
        guard workspaceClass.responds(to: defaultSelector),
              let workspace = workspaceClass.perform(defaultSelector)?.takeUnretainedValue() as? NSObject
        else { return [] }

        var proxies: [NSObject] = []
        for key in ["allApplications", "installedApplications", "applications"] {
            if workspace.responds(to: NSSelectorFromString(key)),
               let value = workspace.value(forKey: key) as? [NSObject] {
                proxies = value
                break
            }
        }

        let fileManager = FileManager.default
        var records: [WCInstalledApp] = []
        var seen = Set<String>()

        for proxy in proxies {
            guard let bundleId = Self.stringValue(proxy, "bundleIdentifier"),
                  !bundleId.isEmpty,
                  !seen.contains(bundleId) else { continue }
            seen.insert(bundleId)

            let bundleURL: URL? = {
                if proxy.responds(to: NSSelectorFromString("bundleURL")),
                   let url = proxy.perform(NSSelectorFromString("bundleURL"))?.takeUnretainedValue() as? URL {
                    return url
                }
                if let path = Self.stringValue(proxy, "bundlePath") {
                    return URL(fileURLWithPath: path)
                }
                return nil
            }()

            let path = bundleURL?.path ?? ""
            let name = Self.stringValue(proxy, "localizedName")
                ?? Self.stringValue(proxy, "bundleName")
                ?? bundleId
            let version = Self.stringValue(proxy, "shortVersionString")
                ?? Self.stringValue(proxy, "bundleShortVersionString")
                ?? ""
            let build = Self.stringValue(proxy, "bundleVersion") ?? ""
            let minOS = Self.stringValue(proxy, "minimumSystemVersion")
                ?? Self.stringValue(proxy, "minimumOSVersion")
                ?? ""

            var isTrollStore = false
            if !path.isEmpty {
                let container = (path as NSString).deletingLastPathComponent
                isTrollStore = fileManager.fileExists(atPath: (path as NSString).appendingPathComponent("_TrollStore"))
                    || fileManager.fileExists(atPath: (path as NSString).appendingPathComponent("_TrollStoreLite"))
                    || fileManager.fileExists(atPath: (container as NSString).appendingPathComponent("_TrollStore"))
                    || fileManager.fileExists(atPath: (container as NSString).appendingPathComponent("_TrollStoreLite"))
            }

            var encrypted = false
            if !path.isEmpty,
               let executable = Self.stringValueFromInfoPlist(appPath: path, key: "CFBundleExecutable") {
                encrypted = WCSubprocess.isEncryptedMachO(atPath: (path as NSString).appendingPathComponent(executable))
            }

            // AltList 同源保护口径：LSApplicationProxy.applicationType 与 bundle 容器路径双重判定。
            // 只有 /private/var/containers（或 /var/containers）下且 applicationType 非 System 的才视为普通第三方用户 App。
            let appType = (Self.stringValue(proxy, "applicationType") ?? "").lowercased()
            let inUserContainer = path.hasPrefix("/private/var/containers/") || path.hasPrefix("/var/containers/")
            let isSystemOrProtected = (appType == "system") || !inUserContainer

            records.append(WCInstalledApp(
                bundleId: bundleId,
                name: name,
                version: version,
                build: build,
                path: path,
                minOS: minOS,
                isTrollStore: isTrollStore,
                isEncrypted: encrypted,
                isSystem: isSystemOrProtected,
                sizeBytes: 0
            ))
        }

        return records.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private static func stringValueFromInfoPlist(appPath: String, key: String) -> String? {
        let plistPath = (appPath as NSString).appendingPathComponent("Info.plist")
        guard let info = NSDictionary(contentsOfFile: plistPath) else { return nil }
        return info[key] as? String
    }

    private func currentEntitlements() -> [String: Any]? {
        guard let execPath = Bundle.main.executablePath,
              let data = try? Data(contentsOf: URL(fileURLWithPath: execPath)),
              data.count > 32 else { return nil }
        func be32(_ o: Int) -> UInt32 {
            return (UInt32(data[o]) << 24) | (UInt32(data[o + 1]) << 16) | (UInt32(data[o + 2]) << 8) | UInt32(data[o + 3])
        }
        func le32(_ o: Int) -> UInt32 {
            return (UInt32(data[o + 3]) << 24) | (UInt32(data[o + 2]) << 16) | (UInt32(data[o + 1]) << 8) | UInt32(data[o])
        }
        var off = 0
        if be32(0) == 0xCAFEBABE && data.count >= 28 {
            let nfat = Int(be32(4))
            for i in 0..<nfat {
                let b = 8 + i * 20
                let cputype = be32(b)
                if cputype == 0x0100000C || cputype == 0x8100000C {
                    off = Int(be32(b + 8))
                    break
                }
            }
        }
        guard off >= 0, off + 32 <= data.count, le32(off) == 0xFEEDFACF else { return nil }
        let ncmds = Int(le32(off + 16))
        var lc = off + 32
        for _ in 0..<ncmds {
            guard lc + 16 <= data.count else { break }
            let cmd = le32(lc)
            let cmdsize = Int(le32(lc + 4))
            if cmd == 0x1d {
                let csOff = Int(le32(lc + 8))
                let csSize = Int(le32(lc + 12))
                guard csOff >= 0, csSize > 0, csOff + csSize <= data.count else { return nil }
                let cs = data.subdata(in: csOff..<(csOff + csSize))
                guard let sRange = cs.range(of: Data("<?xml".utf8)),
                      let eRange = cs.range(of: Data("</plist>".utf8)),
                      sRange.lowerBound < eRange.upperBound else { return nil }
                let xml = cs.subdata(in: sRange.lowerBound..<eRange.upperBound)
                return (try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil)) as? [String: Any]
            }
            if cmdsize <= 0 { break }
            lc += cmdsize
        }
        return nil
    }
}
