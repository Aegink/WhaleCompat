//
//  SafetyPolicyExtra.swift
//  WhaleCompat
//
//  安全收尾阶段新增的纯 Foundation 工具与可在 Linux 编译测试的安全解包核心。
//  不依赖 UIKit / AppPaths / 工程内其它类型，便于 Tests/security/app_runtime 直接编译。
//
//  说明：
//  - 归档条目名 / 符号链接目标的词法校验复用 AppSafetyPolicy；
//  - 真正的文件系统落盘（两阶段解包、父目录非链接检查、硬链接拒绝、解压炸弹上限）
//    集中在 SafeTarExtractor，EnginePackRuntime.TarArchive.extract 仅做薄封装；
//  - 178 恢复、磁盘边界、孤儿临时目录、基线去重、CoreKit 错误文案等决策均为无副作用纯函数。
//

import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - 路径包含判定

enum SafePath {
    /// 词法标准化后判断 child 是否位于 root 之内（root 自身也视为包含）。
    /// 注意：本函数只做路径字符串归一化，不解析符号链接；解析真实路径请用
    /// URL.resolvingSymlinksInPath 后再调用本函数。
    static func isWithin(_ root: String, child: String) -> Bool {
        let r = (root as NSString).standardizingPath
        let c = (child as NSString).standardizingPath
        guard !r.isEmpty, !c.isEmpty else { return false }
        if c == r { return true }
        let prefix = r.hasSuffix("/") ? r : r + "/"
        return c.hasPrefix(prefix)
    }

    /// 标准化后的绝对路径（用于拼接后二次确认）。
    static func standardized(_ path: String) -> String {
        (path as NSString).standardizingPath
    }
}

// MARK: - 引擎版本 / 目录名

extension AppSafetyPolicy {
    /// 校验通过后返回安全的 engineID 目录名（encore-<version>），否则 nil。
    static func safeEngineDirectoryName(version: String) -> String? {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeEngineVersion(trimmed) else { return nil }
        return "encore-\(trimmed)"
    }
}

// MARK: - 磁盘预检决策

struct ConversionDiskDecision: Equatable {
    let ok: Bool
    let peakNeedBytes: UInt64
    let safetyReserveBytes: UInt64
    let requiredFreeBytes: UInt64
    let freeBytes: UInt64
    let message: String
}

enum SafeDiskPolicy {
    /// 转换前磁盘预检：峰值 = input*4 + 512MiB，外加固定硬底线 8 GiB。
    /// 空间不足时返回可直接展示的中文提示（温柔提示清理，说明 178/存储耗尽风险）。
    static func conversionDecision(
        inputBytes: UInt64,
        freeBytes: UInt64,
        totalVolumeBytes: UInt64
    ) -> ConversionDiskDecision {
        guard let budget = AppSafetyPolicy.conversionDiskBudget(
            inputBytes: inputBytes,
            totalVolumeBytes: totalVolumeBytes
        ) else {
            return ConversionDiskDecision(
                ok: false,
                peakNeedBytes: 0,
                safetyReserveBytes: AppSafetyPolicy.minimumSafetyReserveBytes,
                requiredFreeBytes: 0,
                freeBytes: freeBytes,
                message: "无法估算转换所需空间（输入文件异常偏大或整数溢出）。请先清理空间或更换更小的 IPA 后重试。"
            )
        }

        if freeBytes >= budget.requiredFreeBytes {
            return ConversionDiskDecision(
                ok: true,
                peakNeedBytes: budget.peakNeedBytes,
                safetyReserveBytes: budget.safetyReserveBytes,
                requiredFreeBytes: budget.requiredFreeBytes,
                freeBytes: freeBytes,
                message: ""
            )
        }

        let message = """
        磁盘空间不足，已暂停转换以避免覆盖写入失败（错误 178）或系统存储耗尽。\
        本次转换峰值约需 \(AppSafetyPolicy.formatByteSize(budget.peakNeedBytes))，\
        并需保留至少 \(AppSafetyPolicy.formatByteSize(budget.safetyReserveBytes)) 的安全底线，\
        合计建议预留 \(AppSafetyPolicy.formatByteSize(budget.requiredFreeBytes))；\
        当前可用约 \(AppSafetyPolicy.formatByteSize(freeBytes))。\
        请清理缓存、旧输出或其他大文件后再试（不会删除你的原始 IPA）。
        """
        return ConversionDiskDecision(
            ok: false,
            peakNeedBytes: budget.peakNeedBytes,
            safetyReserveBytes: budget.safetyReserveBytes,
            requiredFreeBytes: budget.requiredFreeBytes,
            freeBytes: freeBytes,
            message: message
        )
    }
}

// MARK: - 178 自动恢复决策

enum SafeRecoveryPolicy {
    /// 仅当：首次 178（非恢复尝试）、基线存在、大小一致；若提供了哈希，则哈希也必须一致。
    /// 任何一项不满足都不应自动覆盖恢复，避免用损坏/错误文件再次写入。
    static func shouldAttempt178Recovery(
        exitCode: Int,
        isRecoveryAttempt: Bool,
        baselineExists: Bool,
        sizeMatches: Bool,
        hashMatches: Bool?
    ) -> Bool {
        guard AppSafetyPolicy.shouldAutoRecoverFrom178(
            exitCode: exitCode,
            isRecoveryAttempt: isRecoveryAttempt
        ) else { return false }
        guard baselineExists, sizeMatches else { return false }
        if let hashMatches, !hashMatches { return false }
        return true
    }

    /// 171 是否需要弹窗让用户显式决定（force 重试不得在无确认时自动发生）。
    static func shouldPromptForceConfirmation(exitCode: Int, force: Bool) -> Bool {
        exitCode == 171 && !force
    }

    /// 是否为“共存分身”安装（bundleId 被改写为独立 ID）。分身安装不覆盖原版，
    /// 因此不要求覆盖前基线；正式覆盖同名 App 前必须已有基线。
    static func isSiblingBundleInstall(
        bundleIdMode: String,
        siblingBundleId: String,
        originalBundleId: String
    ) -> Bool {
        guard bundleIdMode == "sibling" else { return false }
        let sibling = siblingBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        return !sibling.isEmpty && sibling != originalBundleId
    }
}

// MARK: - 基线去重与校验

enum SafeBaselinePolicy {
    /// 两个基线是否指向同一个原始 IPA 内容：大小一致，且（同 inode，或 SHA-256 一致）。
    static func isDuplicate(
        candidateSize: UInt64,
        originalSize: UInt64,
        candidateSHA256: String?,
        originalSHA256: String?,
        sameInode: Bool
    ) -> Bool {
        guard originalSize > 0, candidateSize == originalSize else { return false }
        if sameInode { return true }
        guard let c = candidateSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let o = originalSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !c.isEmpty, !o.isEmpty else { return false }
        return c == o
    }

    /// 恢复前核对：文件存在、大小一致；哈希可选（传入非 nil 时必须一致）。
    static func verify(
        exists: Bool,
        sizeMatches: Bool,
        hashMatches: Bool?
    ) -> Bool {
        guard exists, sizeMatches else { return false }
        if let hashMatches, !hashMatches { return false }
        return true
    }
}

// MARK: - 孤儿临时目录清理决策

enum SafeTempCleanup {
    /// 仅允许删除明确属于小鲸自身的临时前缀：
    /// - 解包工作目录 `deb-*`（目录）；
    /// - 自行复制/下载的引擎 deb 临时文件 `engine-*.deb` / `engine-download-*.deb`。
    /// 跳过当前仍在运行任务使用的路径；绝不触碰 Documents、Engines、Workspaces 正式目录与成品 IPA。
    static func isOrphanTempItem(
        atPath path: String,
        isDirectory: Bool,
        activeTempPaths: [String] = []
    ) -> Bool {
        let name = (path as NSString).lastPathComponent
        let isDebWorkDir = isDirectory && name.hasPrefix("deb-")
        let isEngineTempDeb = !isDirectory
            && name.hasPrefix("engine-")
            && name.hasSuffix(".deb")
        guard isDebWorkDir || isEngineTempDeb else { return false }

        let normalized = SafePath.standardized(path)
        for active in activeTempPaths {
            if SafePath.standardized(active) == normalized { return false }
        }
        return true
    }
}

// MARK: - CoreKit 错误码中文解释

enum SafeCoreKitMessages {
    /// 对 CoreKit 硬拦截码给出中文说明；非 28/29/30/31 返回 nil（由调用方使用原始错误）。
    static func blockMessage(code: Int?, rawError: String?, bundleId: String?) -> String? {
        guard let code else { return nil }
        let detail = rawError?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch code {
        case 28:
            return "磁盘空间不足（CoreKit 错误 28）：转换/安装需要足够的峰值空间与安全底线，否则可能在覆盖写入时失败（178）或耗尽系统存储。请清理空间后重试。\(detail.isEmpty ? "" : "\n底层信息：\(detail)")"
        case 29:
            let id = bundleId?.isEmpty == false ? "（Bundle ID：\(bundleId!)）" : ""
            return "目标属于受保护的系统内置 App 或 TrollStore 本体（CoreKit 错误 29），小鲸已拒绝转换/覆盖以保护设备。\(id)\(detail.isEmpty ? "" : "\n底层信息：\(detail)")"
        case 30:
            return "高危扩展禁止注入（CoreKit 错误 30）：键盘、凭证、VPN、文件提供等扩展可能被系统跨 App 拉起，CoreKit 已硬拦截。请在方案中移除相关扩展后重试。\(detail.isEmpty ? "" : "\n底层信息：\(detail)")"
        case 31:
            return "Info.plist 无法解析或缺少 Bundle ID（CoreKit 错误 31）：请确认这是完整有效的 IPA。\(detail.isEmpty ? "" : "\n底层信息：\(detail)")"
        default:
            return nil
        }
    }
}

// MARK: - 安全 tar 解析与两阶段解包

enum SafeTarError: Error, Equatable, LocalizedError {
    case truncatedHeader(offset: Int)
    case invalidSize
    case sizeOverflow
    case contentOutOfBounds
    case unsafeEntryName(String)
    case unsafeSymlinkTarget(String)
    case unsupportedTypeFlag(UInt8)
    case extractionBomb(bytes: UInt64, limit: UInt64)
    case pathEscapesRoot(String)
    case symlinkParentIsLink(String)
    case existingDirectoryConflict(String)

    var errorDescription: String? {
        switch self {
        case .truncatedHeader:
            return "tar 归档头不完整，已停止解包。"
        case .invalidSize:
            return "tar 条目的大小字段非法，已停止解包。"
        case .sizeOverflow:
            return "tar 条目大小溢出，已停止解包。"
        case .contentOutOfBounds:
            return "tar 条目内容超出归档范围，已停止解包。"
        case .unsafeEntryName(let name):
            return "tar 包含不安全的路径（绝对路径、反斜杠、盘符、控制字符或 .. 穿越），已拒绝解包：\(name)"
        case .unsafeSymlinkTarget(let target):
            return "tar 符号链接目标越界或为绝对路径，已拒绝创建：\(target)"
        case .unsupportedTypeFlag(let flag):
            let asciiPart: String = (flag >= 0x20 && flag < 0x7F) ? "（字符 '" + (String(bytes: [flag], encoding: .ascii) ?? "?") + "'）" : ""
            return "tar 包含不支持的特殊条目类型（字节 \(flag)\(asciiPart)，硬链接/设备/管道等），已拒绝解包。"
        case .extractionBomb(let bytes, let limit):
            return "解压输出超过安全上限（\(AppSafetyPolicy.formatByteSize(bytes)) / \(AppSafetyPolicy.formatByteSize(limit))），疑似解压炸弹，已中止。"
        case .pathEscapesRoot(let path):
            return "tar 条目解析后越出解包根目录，已拒绝：\(path)"
        case .symlinkParentIsLink(let path):
            return "符号链接的父目录本身是符号链接（可能形成路径穿越），已拒绝：\(path)"
        case .existingDirectoryConflict(let path):
            return "tar 条目类型与已存在目录冲突，为避免递归删除已中止：\(path)"
        }
    }
}

struct SafeTarHeader: Equatable {
    let name: String
    let prefix: String
    let linkName: String
    let size: UInt64
    let typeFlag: UInt8
    let contentStart: Int
    let contentEnd: Int
    let nextOffset: Int
    let fullName: String
}

enum SafeTarExtractor {
    static let blockSize = 512

    // POSIX tar typeflag 存储的是 ASCII 编码字节，不是十进制数字：
    // '0'=48(普通文件)、'1'=49(硬链接)、'2'=50(符号链接)、'5'=53(目录)、'7'=55(连续文件)，另有旧式 NUL(0)。
    static let flagRegularNull: UInt8 = 0
    static let flagRegular: UInt8 = 48
    static let flagSymlink: UInt8 = 50
    static let flagDirectory: UInt8 = 53
    static let flagContiguous: UInt8 = 55

    /// 累计解压字节上限：至少 512MiB，或归档数据本身的 4 倍（防小 tar 大空洞）。
    static func extractionLimit(tarDataCount: Int) -> UInt64 {
        let fourX = UInt64(tarDataCount) * 4
        return max(512 * AppSafetyPolicy.mebibyte, fourX)
    }

    /// 累加 add 后是否超出 limit（含 UInt64 溢出判断）。
    static func exceedsExtractionLimit(current: UInt64, adding: UInt64, limit: UInt64) -> Bool {
        current > UInt64.max - adding || current + adding > limit
    }

    /// 解析位于 offset 的 512 字节 tar 头；全零块（归档结束）返回 nil。
    static func parseHeader(in data: Data, offset: Int) throws -> SafeTarHeader? {
        guard offset + blockSize <= data.count else { return nil }
        let header = data.subdata(in: offset..<offset + blockSize)

        func field(_ range: Range<Int>) -> String {
            guard range.upperBound <= header.count else { return "" }
            return String(data: header.subdata(in: range), encoding: .ascii)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? ""
        }

        let rawName = field(0..<100)
        // 归档结束块：name 为空。
        if rawName.isEmpty { return nil }

        let prefix = field(345..<500)
        // USTAR/GNU tar：typeflag 在 156，linkname 在 157..<257（100 字节）。
        let linkName = field(157..<257)
        let sizeRaw = field(124..<136)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let size = parseOctalSize(sizeRaw) else { throw SafeTarError.invalidSize }
        guard size <= UInt64(Int.max) else { throw SafeTarError.sizeOverflow }

        let typeFlag = header[156]
        let fullName = prefix.isEmpty ? rawName : "\(prefix)/\(rawName)"

        let contentStart = offset + blockSize
        let sizeInt = Int(size)
        let contentEnd = contentStart + sizeInt
        guard contentEnd <= data.count else { throw SafeTarError.contentOutOfBounds }
        let padding = (blockSize - sizeInt % blockSize) % blockSize
        let nextOffset = contentEnd + padding

        return SafeTarHeader(
            name: rawName,
            prefix: prefix,
            linkName: linkName,
            size: size,
            typeFlag: typeFlag,
            contentStart: contentStart,
            contentEnd: contentEnd,
            nextOffset: nextOffset,
            fullName: fullName
        )
    }

    /// 解析 tar 八进制大小字段（允许前导零与空格）。拒绝 base-256 等非八进制编码。
    static func parseOctalSize(_ raw: String) -> UInt64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        // 高位为 1 表示 GNU base-256 编码；引擎 deb 不使用，直接拒绝。
        if let first = trimmed.utf8.first, first >= 0x80 { return nil }
        return UInt64(trimmed, radix: 8)
    }

    /// 校验单个条目（根目录标记 "." 跳过）。
    static func validateEntry(_ header: SafeTarHeader) throws {
        if isRootMarker(header.fullName) { return }
        guard AppSafetyPolicy.isSafeArchiveEntryName(header.fullName) else {
            throw SafeTarError.unsafeEntryName(header.fullName)
        }

        switch header.typeFlag {
        case flagRegularNull, flagRegular, flagContiguous, flagDirectory:
            // 普通文件（ASCII '0'=48 / NUL=0）、连续文件（ASCII '7'=55）、目录（ASCII '5'=53）。
            break
        case flagSymlink:
            // 符号链接（ASCII '2'=50）
            guard AppSafetyPolicy.isSafeArchiveSymlinkTarget(
                header.linkName,
                entryName: header.fullName
            ) else {
                throw SafeTarError.unsafeSymlinkTarget(header.linkName)
            }
        case 49:
            // hardlink（ASCII '1'=49）：deb 正常不需要，且可能被用来引用包外路径，一律拒绝。
            throw SafeTarError.unsupportedTypeFlag(header.typeFlag)
        default:
            // 字符设备（'3'=51）、块设备（'4'=52）、FIFO（'6'=54）等特殊类型。
            throw SafeTarError.unsupportedTypeFlag(header.typeFlag)
        }
    }

    static func isRootMarker(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty || trimmed == "."
    }

    /// 用 lstat 判断路径自身是否为符号链接（不跟随）。路径不存在返回 false。
    static func isSymlink(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    /// 从 child 的父目录向上到 root，逐级检查是否存在符号链接；返回首个越界链接路径。
    static func firstSymlinkAncestor(of childPath: String, root: String) -> String? {
        let rootStd = SafePath.standardized(root)
        var current = SafePath.standardized((childPath as NSString).deletingLastPathComponent)
        while true {
            if isSymlink(atPath: current) { return current }
            if current == rootStd { break }
            let parent = SafePath.standardized((current as NSString).deletingLastPathComponent)
            if parent == current { break }
            current = parent
        }
        return nil
    }

    /// 确保 target 的所有真实父目录存在，且中间没有符号链接（防止 symlink pivot）。
    static func ensureRealParent(for target: URL, root: String, fileManager: FileManager) throws {
        let parentPath = target.deletingLastPathComponent().path
        if let linkPath = firstSymlinkAncestor(of: target.path, root: root) {
            throw SafeTarError.symlinkParentIsLink(linkPath)
        }
        if !fileManager.fileExists(atPath: parentPath) {
            try fileManager.createDirectory(
                atPath: parentPath,
                withIntermediateDirectories: true,
                attributes: nil
            )
        }
    }

    /// 删除目标处已存在的普通文件或符号链接；若为真实目录则拒绝递归删除。
    static func removeExistingFileOrLink(at target: URL, fileManager: FileManager) throws {
        var isDir = ObjCBool(false)
        guard fileManager.fileExists(atPath: target.path, isDirectory: &isDir) else { return }
        if isSymlink(atPath: target.path) {
            try fileManager.removeItem(atPath: target.path)
        } else if isDir.boolValue {
            throw SafeTarError.existingDirectoryConflict(target.path)
        } else {
            try fileManager.removeItem(atPath: target.path)
        }
    }

    /// 两阶段安全解包：先写全部普通文件与目录，再统一创建相对符号链接。
    /// 这样任何符号链接都不会成为后续文件的父目录，杜绝 symlink pivot。
    static func extract(_ data: Data, to destination: URL) throws {
        let fileManager = FileManager.default
        let root = SafePath.standardized(destination.path)
        try fileManager.createDirectory(atPath: root, withIntermediateDirectories: true)

        let limit = extractionLimit(tarDataCount: data.count)
        var extractedBytes: UInt64 = 0
        var pendingSymlinks: [(target: URL, link: String, name: String)] = []

        var offset = 0
        while offset + blockSize <= data.count {
            guard let header = try parseHeader(in: data, offset: offset) else { break }
            defer { offset = header.nextOffset }

            if isRootMarker(header.fullName) { continue }
            try validateEntry(header)

            let target = URL(fileURLWithPath: root)
                .appendingPathComponent(header.fullName)
                .standardizedFileURL
            guard SafePath.isWithin(root, child: target.path) else {
                throw SafeTarError.pathEscapesRoot(target.path)
            }

            switch header.typeFlag {
            case flagDirectory:
                try ensureRealParent(for: target, root: root, fileManager: fileManager)
                if !fileManager.fileExists(atPath: target.path) {
                    try fileManager.createDirectory(
                        at: target,
                        withIntermediateDirectories: true,
                        attributes: nil
                    )
                }

            case flagSymlink:
                // 延迟到第二阶段；记录时再次确认目标仍在根内（链接目标词法校验已通过）。
                pendingSymlinks.append((target: target, link: header.linkName, name: header.fullName))

            case flagRegularNull, flagRegular, flagContiguous:
                try ensureRealParent(for: target, root: root, fileManager: fileManager)
                try removeExistingFileOrLink(at: target, fileManager: fileManager)

                if exceedsExtractionLimit(current: extractedBytes, adding: header.size, limit: limit) {
                    throw SafeTarError.extractionBomb(bytes: extractedBytes + header.size, limit: limit)
                }
                extractedBytes += header.size

                let content = data.subdata(in: header.contentStart..<header.contentEnd)
                try content.write(to: target, options: .atomic)

            default:
                // validateEntry 已对 '1'(硬链接)/'3'(字符设备)/'4'(块设备)/'6'(FIFO) 等抛出；这里兜底。
                throw SafeTarError.unsupportedTypeFlag(header.typeFlag)
            }
        }

        // 第二阶段：统一创建符号链接。创建前逐级确认父目录不是链接。
        for item in pendingSymlinks {
            try ensureRealParent(for: item.target, root: root, fileManager: fileManager)
            try removeExistingFileOrLink(at: item.target, fileManager: fileManager)

            // 仅允许相对链接（validateEntry 已拒绝绝对路径与反斜杠）。
            try fileManager.createSymbolicLink(
                atPath: item.target.path,
                withDestinationPath: item.link
            )
        }
    }
}


/// iOS 可用磁盘空间读取口径：`systemFreeSize`（statfs f_bavail，不含系统可清除缓存）在 iOS 17 沙箱下
/// 常严重低估（例如实际约 15GB 可用却只报 2.2GB）；取它与系统「重要用途可用容量 / 可用容量」的最大值，
/// 与「设置 → iPhone 储存空间」口径对齐，避免误判空间不足。
enum SafeVolumeCapacity {
    static func availableFreeBytes(forPath path: String) -> UInt64 {
        var best: UInt64 = 0
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: path),
           let free = (attrs[.systemFreeSize] as? NSNumber)?.uint64Value {
            best = max(best, free)
        }
        let url = URL(fileURLWithPath: path)
        var keys: Set<URLResourceKey> = [.volumeAvailableCapacityKey]
        #if canImport(Darwin)
        keys.insert(.volumeAvailableCapacityForImportantUsageKey)
        #endif
        if let values = try? url.resourceValues(forKeys: keys) {
            #if canImport(Darwin)
            if let imp = values.volumeAvailableCapacityForImportantUsage, imp > 0 {
                best = max(best, UInt64(imp))
            }
            #endif
            if let cap = values.volumeAvailableCapacity, cap > 0 {
                best = max(best, UInt64(cap))
            }
        }
        return best
    }
}


/// 引擎包 manifest 相对路径计算：两侧 URL 统一解析符号链接（iOS 上 /var 与 /private/var 易混用），
/// 用 hasPrefix 判断并 dropFirst 剥前缀，绝不用全局 replacingOccurrences（避免残留 /private 拼出 /privatelibraries/...）。
enum EnginePackManifestPaths {
    static func relativePath(of fileURL: URL, under rootURL: URL) -> String? {
        var rootPath = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        while rootPath.count > 1 && rootPath.hasSuffix("/") {
            rootPath = String(rootPath.dropLast())
        }
        let filePath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = rootPath + "/"
        guard filePath.hasPrefix(prefix) else { return nil }
        let relative = String(filePath.dropFirst(prefix.count))
        guard !relative.isEmpty, relative != "manifest.json", !relative.hasPrefix("/"),
              AppSafetyPolicy.isSafeArchiveEntryName(relative) else { return nil }
        return relative
    }
}


/// 引擎包校验结果汇总（纯函数）：替代原 Mirror 字符串探测，避免空数组被转成空字符串而误判失败。
enum EnginePackValidationSummary {
    static func summarize(valid: Bool, errors: [String], warnings: [String], checkedFiles: Int) -> (passed: Bool, message: String) {
        let cleanErrors = errors.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let cleanWarnings = warnings.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let passed = valid && cleanErrors.isEmpty
        if passed {
            let base = "引擎完整性校验通过（已核对 \(checkedFiles) 个文件）。"
            if cleanWarnings.isEmpty { return (true, base) }
            return (true, "\(base)\n提示：" + cleanWarnings.prefix(5).joined(separator: "\n提示："))
        }
        if cleanErrors.isEmpty {
            return (false, "引擎校验未通过，请重新导入官方 deb。")
        }
        let shown = Array(cleanErrors.prefix(6))
        var message = shown.joined(separator: "\n")
        if cleanErrors.count > shown.count {
            message += "\n…共 \(cleanErrors.count) 个问题"
        }
        return (false, message)
    }
}
