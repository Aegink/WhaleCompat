//
//  InstallCommandLogic.swift
//  WhaleCompat
//
//  Pure Foundation logic for install-helper command construction, exit-code
//  mapping and TrollStore 1.x/2.x argument compatibility.
//
//  This file intentionally imports only Foundation so it can be compiled and
//  unit-tested on Linux with the Swift toolchain.
//
//  Upstream source of truth:
//  TrollStore 2.1.1 commit 88424f683b2a08f34a3f88985f790f97d84ce1df
//  RootHelper/main.m:
//    - command parsing: MAIN_NAME(), around lines 1522-1729
//    - installIpa(): lines 1193-1217
//    - installApp(): lines 868-1088
//    - signApp(): lines 552-807
//

import Foundation

public enum WCInstallMethod: String, Sendable {
    /// TrollStore's default custom MobileContainerManager installation path.
    /// Official TSApplicationsManager.m defaults installationMethod to 1.
    case custom
    /// Placeholder installation through installd, followed by custom fixes.
    case installd
}

public enum WCInstallCommand {
    /// Exit codes produced by our own `install-helper` extension commands.
    /// They deliberately use 200+ so they never collide with upstream 166-185.
    public static let helperOK: Int32 = 0
    public static let helperBadArguments: Int32 = 200
    public static let helperAppNotFound: Int32 = 201
    public static let helperCopyFailed: Int32 = 202
    public static let helperArchiveFailed: Int32 = 203
    public static let helperUnsupportedCommand: Int32 = 204
    public static let helperEncryptedApp: Int32 = 180

    // MARK: - Argument construction

    /// Build the TrollStore 2.1.1 `install` argv.
    ///
    /// Official parsing (`RootHelper/main.m` around 1543-1551) uses
    /// `[args containsObject:@"force"]`, `containsObject:@"installd"` and
    /// `containsObject:@"skip-uicache"`, and always treats `args.lastObject`
    /// as the IPA path.  The option order is therefore not semantically
    /// important in 2.1.1, but the IPA must remain the final positional value.
    ///
    /// `custom` is accepted for compatibility with TrollStore's own app-side
    /// invocation.  The RootHelper only explicitly checks `installd`; when
    /// `custom` is present, the default custom MCM path is used.
    public static func installArguments(
        ipaPath: String,
        force: Bool = false,
        method: WCInstallMethod = .custom,
        skipUICache: Bool = false
    ) -> [String] {
        var args: [String] = ["install"]
        if force { args.append("force") }
        args.append(method.rawValue)
        if skipUICache { args.append("skip-uicache") }
        args.append(ipaPath)
        return args
    }

    /// Conservative TrollStore 1.x positional fallback.
    ///
    /// The local pinned reference is TrollStore 2.1.1 and does not contain the
    /// 1.x parser.  This variant deliberately omits `installd`, `custom` and
    /// `skip-uicache`; it is used only when a helper reports that an optional
    /// token/command is unsupported.  It should not be treated as a verified
    /// replacement for a specific 1.x build's complete CLI.
    public static func legacyPositionalInstallArguments(
        ipaPath: String,
        force: Bool = false
    ) -> [String] {
        var args: [String] = ["install"]
        if force { args.append("force") }
        args.append(ipaPath)
        return args
    }

    /// Candidate argv arrays, preferred first, for compatibility probing.
    public static func installArgumentVariants(
        ipaPath: String,
        force: Bool = false,
        method: WCInstallMethod = .custom
    ) -> [[String]] {
        [
            installArguments(ipaPath: ipaPath, force: force, method: method),
            legacyPositionalInstallArguments(ipaPath: ipaPath, force: force)
        ]
    }

    /// Defense-in-depth persona policy for the single process exit in
    /// `RootBridge.runCommand`.  The helper's C argv filter is the final
    /// command boundary; this policy prevents an upper-layer caller from
    /// requesting root for another executable or a read-only command.
    ///
    /// `install` is the only mutating privileged operation.  `extract` is a
    /// read-only installed-app extraction that may need one elevated retry
    /// after mobile-persona access fails.
    public static func allowsElevatedPersona(executable: String,
                                             arguments: [String]) -> Bool {
        let executableName = (executable as NSString).lastPathComponent
        guard executableName == "install-helper" else { return false }
        guard let command = arguments.first else { return false }
        return command == "install" || command == "extract"
    }

    /// `uninstall <bundleId> [custom|installd]`.
    ///
    /// Security policy: the compiled `install-helper` allowlist rejects
    /// `uninstall` and `uninstall-path`; `RootBridge.uninstallApp` no longer
    /// spawns these arguments.  The constructors remain as compatibility,
    /// audit and negative-test helpers, but must not be used by a new App
    /// uninstall flow.
    ///
    /// In 2.1.1 only `custom` is checked (`RootHelper/main.m` around
    /// 1553-1560); `installd` is retained as a documented compatibility
    /// token and is ignored when the system uninstall path is desired.
    public static func uninstallArguments(
        bundleId: String,
        customMethod: Bool = false
    ) -> [String] {
        ["uninstall", customMethod ? "custom" : "installd", bundleId]
    }

    /// `uninstall-path <appPath> [custom|installd]`.
    ///
    /// Like `uninstallArguments`, this is retained only for compatibility and
    /// negative allowlist tests.  The helper must reject it and RootBridge must
    /// not invoke it because it can remove an app/data container by path.
    public static func uninstallPathArguments(
        appPath: String,
        customMethod: Bool = false
    ) -> [String] {
        ["uninstall-path", customMethod ? "custom" : "installd", appPath]
    }

    public static func listInstalledArguments() -> [String] {
        ["list-installed"]
    }

    public static func extractArguments(bundleId: String, outputIpaPath: String) -> [String] {
        ["extract", bundleId, outputIpaPath]
    }

    public static func versionArguments() -> [String] {
        ["version"]
    }

    public static func selfTestArguments() -> [String] {
        ["selftest"]
    }

    // MARK: - Exit-code classification

    /// True for 171: an existing non-TrollStore app has the same bundle ID and
    /// the user has not yet confirmed overwrite.  RootBridge must not silently
    /// force the second attempt.
    public static func isForceConflict(_ exitCode: Int32) -> Bool {
        exitCode == 171
    }

    /// 182 and 184 are non-fatal warnings in `installApp` (lines 898-908,
    /// 1064-1085).  `WCCommandResult.succeeded` remains false because the
    /// interface defines success strictly as exit code 0; UI can use this
    /// helper to show a warning state.
    public static func isNonFatalWarning(_ exitCode: Int32) -> Bool {
        exitCode == 182 || exitCode == 184
    }

    /// Codes that indicate the bundled helper/root persona is unavailable or
    /// that the invoked extension subcommand is unsupported.  Other upstream
    /// errors are returned verbatim so the UI can offer force/retry/share.
    public static func isEnvironmentUnsupported(
        exitCode: Int32,
        stdout: String = "",
        stderr: String = "",
        spawnError: Int32 = 0
    ) -> Bool {
        if spawnError == ENOENT || spawnError == EACCES || spawnError == EPERM {
            return true
        }
        if exitCode == helperUnsupportedCommand {
            return true
        }
        // Official main.m returns -1 when getuid() != 0 or argc <= 1.
        if exitCode == -1 {
            let combined = (stdout + "\n" + stderr).lowercased()
            return combined.contains("has to be run as root")
                || combined.contains("root")
                || combined.contains("permission denied")
        }
        return false
    }

    /// Parse a single-line JSON error emitted by our extension commands.
    public static func helperJSONError(from output: String) -> [String: Any]? {
        guard let data = output.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments]) as? [String: Any]
        else { return nil }
        return object
    }

    // MARK: - Chinese user messages

    /// Human-readable Chinese mapping for verified upstream and local codes.
    ///
    /// Line references are to the pinned TrollStore 2.1.1 `RootHelper/main.m`.
    public static func humanMessage(
        exitCode: Int32,
        stdout: String = "",
        stderr: String = ""
    ) -> String {
        if exitCode == 0 {
            return "安装完成。"
        }

        if let json = helperJSONError(from: stdout),
           let message = json["message"] as? String,
           !message.isEmpty {
            return message
        }

        let trimmedStderr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix: String = {
            guard !trimmedStderr.isEmpty else { return "" }
            let lines = trimmedStderr.split(separator: "\n").map(String.init)
            return "\n\n诊断日志：\n" + lines.suffix(6).joined(separator: "\n")
        }()

        let base: String
        switch exitCode {
        case -3:
            base = "安装器参数不完整或参数顺序不正确。"
        case -200:
            base = "无法启动 install-helper（二进制不存在、不可执行或进程创建失败）。"
        case -222:
            base = "等待 install-helper 退出时失败。"
        case 166:
            base = "IPA 文件不存在或当前进程无法读取。"
        case 167:
            base = "IPA 中没有找到 Payload/*.app 应用包。"
        case 168:
            base = "解压 IPA 失败，文件可能已损坏或不是标准 ZIP/IPA。"
        case 169:
            base = "解压 TrollStore 更新包失败。"
        case 170:
            base = "创建应用容器失败；可能是磁盘空间、容器权限或系统服务异常。"
        case 171:
            base = "已存在同名 Bundle ID 的非 TrollStore 应用。确认覆盖后可使用强制安装；覆盖通常会保留原有数据，但仍建议先备份。"
        case 172:
            base = "应用包缺少有效的 Info.plist。"
        case 173:
            base = "应用未正确签名，且 ldid 不存在或无法运行；请先在自检中修复 ldid。"
        case 174:
            base = "Info.plist 中声明的主可执行文件不存在。"
        case 175:
            base = "ldid 签名失败，请查看诊断日志中的 ldid 输出。"
        case 176:
            base = "应用缺少 CFBundleIdentifier，或无法从 Info.plist 读取必要信息。"
        case 177:
            base = "创建 TrollStore 安装标记失败，应用可能未被正确识别为巨魔应用。"
        case 178:
            base = "覆盖安装写入失败（退出码 178）：旧版 App 本体已移除但新版本写入未完成（最常见原因是存储空间不足）。数据容器保留。小鲸将尝试用留存的原版本/基线包自动恢复图标。"
        case 179:
            base = "目标属于系统内置 App 或受保护的 TrollStore 本体，官方安装器已拦截（179，未做任何修改）。"
        case 180:
            base = "主二进制仍处于 FairPlay 加密状态，TrollStore 无法直接签名/绕过；请使用已解密的 IPA。"
        case 181:
            base = "安装已复制，但 LaunchServices 注册或图标缓存刷新失败。"
        case 182:
            base = "非致命警告，但安装器返回非零退出码（未视为成功）：应用已安装，但系统要求启用开发者模式；按提示完成开发者模式启用并可能需要重启。"
        case 183:
            base = "开发者模式启用失败。请在系统设置中确认开发者模式开关，并在重启后重试。"
        case 184:
            base = "非致命警告，但安装器返回非零退出码（未视为成功）：主程序已安装，但部分扩展或内嵌二进制仍加密，相关扩展可能无法运行。"
        case 185:
            base = "CoreTrust 绕过失败，通常是二进制架构、文件格式或签名处理异常。"
        case helperAppNotFound:
            base = "未在已安装应用容器中找到指定 Bundle ID 的应用。"
        case helperCopyFailed:
            base = "复制已安装应用包失败，可能是权限、磁盘空间或符号链接问题。"
        case helperArchiveFailed:
            base = "打包导出 IPA 失败，请检查输出路径和磁盘空间。"
        case helperUnsupportedCommand:
            base = "install-helper 拒绝了该命令（退出码 204）：当前仅允许 version、selftest、list-installed、extract 与 install；卸载、持久化助手、重启和系统注册修改等命令已被安全策略禁用。"
        default:
            if exitCode < 0 {
                base = "install-helper 启动或运行失败（错误码 \(exitCode)）。"
            } else {
                base = "install-helper 返回未映射的退出码 \(exitCode)。"
            }
        }
        return base + suffix
    }
}

// MARK: - Linux/POSIX errno constants used by process spawn classification.
//
// These are duplicated here rather than importing Darwin so the pure logic
// file remains Linux-testable.  Values are stable for the platforms where
// the iOS helper runs.

private let ENOENT: Int32 = 2
private let EACCES: Int32 = 13
private let EPERM: Int32 = 1
