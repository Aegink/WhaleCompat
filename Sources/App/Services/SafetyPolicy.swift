//
//  SafetyPolicy.swift
//  小鲸兼容集中式安全策略（纯 Foundation，可在 iOS 与 Linux 上独立编译测试）。
//  所有函数均为无副作用纯函数，供安装协调、工作区、引擎解包与推荐层统一调用。
//

import Foundation

enum AppSafetyPolicy {
    static let kibibyte: UInt64 = 1024
    static let mebibyte: UInt64 = 1024 * 1024
    static let gibibyte: UInt64 = 1024 * 1024 * 1024

    /// 8 GiB 硬性安全底线基值（与 CoreKit `check_disk_budget_with_reserve` 完全一致）。
    static let minimumSafetyReserveBytes: UInt64 = 8 * 1024 * 1024 * 1024

    struct DiskBudget: Equatable {
        let peakNeedBytes: UInt64
        let safetyReserveBytes: UInt64
        let requiredFreeBytes: UInt64
    }

    // MARK: - 受保护 Bundle ID 与已装目标判定

    /// 受保护/系统/安装器本体 Bundle ID：导入 IPA 侧预检与安装前核验共用。
    static func isProtectedBundleId(_ bundleId: String) -> Bool {
        let trimmed = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.isEmpty { return true }
        if lower.hasPrefix("com.apple.") { return true }
        if lower == "com.opa334.trollstore" || lower.hasPrefix("com.opa334.trollstore.") { return true }
        if protectedExactBundleIds.contains(lower) { return true }
        return false
    }

    /// 受保护的额外精确标识（常见系统包名防御性兜底；前缀已覆盖绝大部分）。
    static let protectedExactBundleIds: Set<String> = [
        "com.apple.springboard",
        "com.apple.preferences",
        "com.apple.mobilephone",
        "com.apple.mobilesafari",
        "com.apple.mobilesms",
        "com.apple.appstore",
        "com.opa334.trollstore"
    ]

    /// 仅 `/private/var/containers/`（或 `/var/containers/`）下、无 `..` 段的 bundle 路径才算第三方用户 App 容器。
    static func isUserContainerBundlePath(_ path: String) -> Bool {
        if path.isEmpty { return false }
        if path.hasPrefix("/") == false { return false }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if segments.contains("..") { return false }
        return path.hasPrefix("/private/var/containers/") || path.hasPrefix("/var/containers/")
    }

    /// 已装侧二次保护：结合 LSApplicationProxy.applicationType / isSystem 与 bundle 容器路径。
    /// 返回 true 表示受保护，禁止覆盖安装（任何弹窗也不得绕过）。
    static func isProtectedInstalledTarget(bundleId: String, isSystem: Bool, bundlePath: String) -> Bool {
        if isProtectedBundleId(bundleId) { return true }
        if isSystem { return true }
        if !isUserContainerBundlePath(bundlePath) { return true }
        return false
    }

    /// 171 冲突下是否允许执行 force 覆盖：
    /// 必须已安装列表里找到该 Bundle ID，且它是普通第三方用户 App（路径在容器内、非系统、非保护 ID）。
    static func evaluateForceInstall(bundleId: String, installedCandidates: [(isSystem: Bool, path: String)]) -> (allowed: Bool, reason: String) {
        if isProtectedBundleId(bundleId) {
            return (false, "目标是系统内置 App、TrollStore 本体或受保护标识，禁止强制覆盖安装。")
        }
        guard !installedCandidates.isEmpty else {
            return (false, "未在已装用户应用列表中确认到目标 Bundle ID，出于安全考虑不允许强制覆盖。请选择“共存分身”试装。")
        }
        for candidate in installedCandidates {
            if isProtectedInstalledTarget(bundleId: bundleId, isSystem: candidate.isSystem, bundlePath: candidate.path) {
                return (false, "已装应用位于系统或非标准用户容器路径（\(candidate.path.isEmpty ? "未知路径" : candidate.path)），禁止强制覆盖。")
            }
        }
        return (true, "已核验目标为普通第三方用户应用。")
    }

    // MARK: - 安装结果判定与 178 自动恢复

    /// 安装器退出码严格成功口径：只有 0 算成功（182/184 等非致命警告也不写入已安装状态）。
    static func isInstallSuccess(exitCode: Int) -> Bool {
        return exitCode == 0
    }

    /// 仅首次遇到退出码 178（旧 App 已删、新 App 拷贝失败）时允许自动恢复一次，防止恢复死循环。
    static func shouldAutoRecoverFrom178(exitCode: Int, isRecoveryAttempt: Bool) -> Bool {
        return exitCode == 178 && !isRecoveryAttempt
    }

    // MARK: - 磁盘安全底线（与 CoreKit check_disk_budget_with_reserve 对齐）

    /// 硬安全底线固定为 8 GiB（不再叠加卷总容量 10%，避免 256GB 机型被要求剩余 25.6GB 才允许转换/安装）。
    static func safetyReserveBytes(totalVolumeBytes: UInt64) -> UInt64 {
        _ = totalVolumeBytes
        return minimumSafetyReserveBytes
    }

    /// 转换磁盘预算：峰值估算 = input * 4 + 512 MiB，再加固定 8 GiB 硬安全底线。
    static func conversionDiskBudget(inputBytes: UInt64, totalVolumeBytes: UInt64) -> DiskBudget? {
        let extra: UInt64 = 512 * mebibyte
        guard inputBytes <= (UInt64.max - extra) / 4 else { return nil }
        let peak = inputBytes * 4 + extra
        let reserve = safetyReserveBytes(totalVolumeBytes: totalVolumeBytes)
        guard peak <= UInt64.max - reserve else { return nil }
        return DiskBudget(peakNeedBytes: peak, safetyReserveBytes: reserve, requiredFreeBytes: peak + reserve)
    }

    /// 安装阶段磁盘预算：工作目录副本 + 安装器暂存副本（input * 2 + 256 MiB）+ 同一硬安全底线。
    static func installDiskBudget(inputBytes: UInt64, totalVolumeBytes: UInt64) -> DiskBudget? {
        let extra: UInt64 = 256 * mebibyte
        guard inputBytes <= (UInt64.max - extra) / 2 else { return nil }
        let peak = inputBytes * 2 + extra
        let reserve = safetyReserveBytes(totalVolumeBytes: totalVolumeBytes)
        guard peak <= UInt64.max - reserve else { return nil }
        return DiskBudget(peakNeedBytes: peak, safetyReserveBytes: reserve, requiredFreeBytes: peak + reserve)
    }

    static func hasSufficientConversionSpace(inputBytes: UInt64, freeBytes: UInt64, totalVolumeBytes: UInt64) -> Bool {
        guard let budget = conversionDiskBudget(inputBytes: inputBytes, totalVolumeBytes: totalVolumeBytes) else { return false }
        return freeBytes >= budget.requiredFreeBytes
    }

    static func hasSufficientInstallSpace(inputBytes: UInt64, freeBytes: UInt64, totalVolumeBytes: UInt64) -> Bool {
        guard let budget = installDiskBudget(inputBytes: inputBytes, totalVolumeBytes: totalVolumeBytes) else { return false }
        return freeBytes >= budget.requiredFreeBytes
    }

    static func formatByteSize(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / Double(gibibyte)
        return String(format: "%.2f GB", gb)
    }

    // MARK: - 高危扩展默认排除与警示

    /// 会被系统自动拉起或跨 App 调用的高危扩展点：默认不勾选、不推荐，CoreKit 也硬拒绝注入。
    static func isHighRiskExtensionPoint(_ extensionPointIdentifier: String, extensionAttributes: [String: Any]? = nil) -> Bool {
        let lower = extensionPointIdentifier.lowercased()
        if lower.isEmpty { return false }
        let exactOrPrefixes = [
            "com.apple.keyboard-service",
            "com.apple.authentication-services-credential-provider",
            "com.apple.fileprovider",
            "com.apple.networkextension",
            "com.apple.identitylookup",
            "com.apple.callkit.call-directory",
            "com.apple.callkit.call-directory-ui"
        ]
        for prefix in exactOrPrefixes where lower.hasPrefix(prefix) {
            return true
        }
        // 兼容第三方自定义字符串中的明确高危关键字
        if lower.contains("credential") || lower.contains("keyboard") || lower.contains("networkextension") || lower.contains("fileprovider") || lower.contains("identitylookup") || lower.contains("vpn") || lower.contains("callkit") {
            return true
        }
        return false
    }

    static func highRiskExtensionWarning(for extensionPointIdentifier: String) -> String {
        let lower = extensionPointIdentifier.lowercased()
        if lower.contains("keyboard") {
            return "键盘扩展会被所有 App 输入框拉起运行，注入后可能导致系统输入卡顿或反复触发。小鲸默认排除注入。"
        }
        if lower.contains("credential") {
            return "凭证提供（自动填充）扩展由系统密码服务跨 App 拉起，注入风险极高。小鲸默认排除注入。"
        }
        if lower.contains("fileprovider") {
            return "文件提供扩展会被系统“文件”及跨 App 文档访问自动拉起，可能导致文件访问异常。小鲸默认排除注入。"
        }
        if lower.contains("networkextension") || lower.contains("vpn") {
            return "网络/VPN 扩展由系统在全局网络路径拉起，故障时会影响整机联网。小鲸默认排除注入。"
        }
        return "该扩展由系统跨 App 自动拉起，注入故障可能影响系统服务。小鲸默认排除注入。"
    }

    // MARK: - 引擎版本与归档路径校验（供 Swift TarArchive / EnginePackRuntime 调用）

    /// 引擎版本仅允许纯数字段版本（如 0.6.10、1.0、2.1.0），严禁 `/`、`\`、`..` 或控制字符，防路径穿越与误删目录。
    static func isSafeEngineVersion(_ version: String) -> Bool {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.count > 32 { return false }
        let pattern = #"^[0-9]+(\.[0-9]+){1,3}$"#
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    /// 归档条目路径校验：兼容 `./usr/...` 前缀，拒绝空、NUL/控制字符、反斜杠、绝对路径、盘符与任何 `..` 段。
    static func isSafeArchiveEntryName(_ name: String) -> Bool {
        if name.isEmpty || name.utf8.count > 4096 { return false }
        for scalar in name.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
        }
        if name.contains("\\") || name.hasPrefix("/") { return false }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // 盘符形态如 C:/... 或首段带冒号
        if let firstNonDot = parts.first(where: { $0 != "." && !$0.isEmpty }), firstNonDot.contains(":") {
            return false
        }
        for part in parts where part == ".." { return false }
        // 去掉空段和 "." 后不能全为空（例如纯 "." 或 "///"）
        let effective = parts.filter { !$0.isEmpty && $0 != "." }
        return !effective.isEmpty
    }

    /// 符号链接目标校验：必须非空、相对路径、无 NUL/控制字符，解析后的词法位置仍在解包根目录内。
    static func isSafeArchiveSymlinkTarget(_ linkTarget: String, entryName: String) -> Bool {
        if linkTarget.isEmpty || linkTarget.utf8.count > 4096 { return false }
        if linkTarget.hasPrefix("/") || linkTarget.contains("\\") { return false }
        for scalar in linkTarget.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
        }
        // 词法展开 entry 所在目录 + linkTarget
        let entryParts = entryName.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." }
        var stack = entryParts.isEmpty ? [] : Array(entryParts.dropLast())
        for part in linkTarget.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            if part == "." { continue }
            if part == ".." {
                if stack.isEmpty { return false }
                stack.removeLast()
            } else {
                stack.append(part)
            }
        }
        return true
    }
}
