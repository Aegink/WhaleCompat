import Foundation

// 安全收尾：app_runtime 纯 Foundation 测试。
// 编译：SafetyPolicy.swift + SafetyPolicyExtra.swift + main.swift（见 run_tests.sh）。

var failures = 0
var passed = 0

func check(_ condition: Bool, _ label: String) {
    if condition {
        passed += 1
    } else {
        failures += 1
        print("  ✗ FAIL: \(label)")
    }
}

func expectThrow(_ label: String, _ body: () throws -> Void) {
    do {
        try body()
        failures += 1
        print("  ✗ FAIL: \(label) — 预期抛错但成功了")
    } catch {
        passed += 1
    }
}

// MARK: - 最小 tar 构造器（USTAR 风格 512 字节头）

enum TarType {
    // 真实 POSIX tar typeflag 为 ASCII 编码字节（'0'=48, '1'=49, '2'=50, '5'=53 等），不再误用十进制数字。
    static let regular: UInt8 = 48
    static let regularNull: UInt8 = 0
    static let symlink: UInt8 = 50
    static let hardlink: UInt8 = 49
    static let charDevice: UInt8 = 51
    static let blockDevice: UInt8 = 52
    static let fifo: UInt8 = 54
    static let directory: UInt8 = 53
}

struct TarEntry {
    var name: String
    var type: UInt8
    var link: String = ""
    var content: Data = Data()
    var prefix: String = ""
}

func tarBlock(_ entry: TarEntry) -> Data {
    var header = Data(count: 512)
    func put(_ text: String, at offset: Int, length: Int) {
        let bytes = Array(text.utf8.prefix(length))
        header.replaceSubrange(offset..<offset + bytes.count, with: bytes)
    }
    put(entry.name, at: 0, length: 100)
    put(String(entry.content.count, radix: 8), at: 124, length: 12)
    header[156] = entry.type
    put(entry.link, at: 157, length: 100)
    put(entry.prefix, at: 345, length: 155)
    var block = header
    block.append(entry.content)
    let padding = (512 - entry.content.count % 512) % 512
    block.append(Data(count: padding))
    return block
}

func makeTar(_ entries: [TarEntry], endBlocks: Int = 2) -> Data {
    var data = Data()
    for entry in entries { data.append(tarBlock(entry)) }
    data.append(Data(count: 512 * endBlocks))
    return data
}

func parsedHeader(_ data: Data, offset: Int = 0) throws -> SafeTarHeader {
    guard let header = try SafeTarExtractor.parseHeader(in: data, offset: offset) else {
        throw NSError(domain: "test", code: 1)
    }
    return header
}

// MARK: - 1. 条目名 / 链接词法校验（纯函数）

let maliciousNames = [
    "/etc/passwd",
    "../evil",
    "../../evil",
    "usr/../../evil",
    "..\\..\\Windows\\x",
    "C:/Windows/system32",
    "C:\\Windows\\x",
    "usr/\0evil",
    "usr/\u{01}evil",
]
for name in maliciousNames {
    check(!AppSafetyPolicy.isSafeArchiveEntryName(name), "拒绝恶意条目名: \(name)")
}

let benignNames = [
    "usr/bin/foo",
    "./usr/bin/foo",
    "usr/lib/foo.dylib",
    "com.example.app/Info.plist",
    "usr/bin/foo..bar",
]
for name in benignNames {
    check(AppSafetyPolicy.isSafeArchiveEntryName(name), "允许正常条目名: \(name)")
}

// 符号链接目标
check(AppSafetyPolicy.isSafeArchiveSymlinkTarget("../lib/foo", entryName: "usr/bin/link"),
      "包内相对链接 ../lib/foo 允许")
check(AppSafetyPolicy.isSafeArchiveSymlinkTarget("../../lib/foo", entryName: "usr/bin/link"),
      "较深但仍在根内的相对链接允许")
check(!AppSafetyPolicy.isSafeArchiveSymlinkTarget("/tmp/evil", entryName: "evil"),
      "绝对链接拒绝")
check(!AppSafetyPolicy.isSafeArchiveSymlinkTarget("../../outside", entryName: "evil"),
      "顶层逃逸链接拒绝")
check(!AppSafetyPolicy.isSafeArchiveSymlinkTarget("../../../outside", entryName: "usr/bin/evil"),
      "深层三级 .. 逃逸拒绝")
check(!AppSafetyPolicy.isSafeArchiveSymlinkTarget("..\\..\\x", entryName: "evil"),
      "反斜杠链接拒绝")
check(!AppSafetyPolicy.isSafeArchiveSymlinkTarget("", entryName: "evil"),
      "空链接拒绝")

// 版本校验
for bad in ["../../evil", "/etc/passwd", "0.6.10/../x", "0.6.10 x", "latest", "0.6.10.1.2", "v0.6.10", ""] {
    check(!AppSafetyPolicy.isSafeEngineVersion(bad), "拒绝非法版本: \(bad)")
}
for good in ["0.6.10", "1.0", "2.1.0", "10.20.30", "0.6"] {
    check(AppSafetyPolicy.isSafeEngineVersion(good), "允许数字点分版本: \(good)")
}
check(AppSafetyPolicy.isSafeEngineVersion("  0.6.10  "), "首尾空白经 trim 后接受（control 解析已 trim）")
check(AppSafetyPolicy.safeEngineDirectoryName(version: "0.6.10") == "encore-0.6.10",
      "安全引擎目录名")
check(AppSafetyPolicy.safeEngineDirectoryName(version: "../x") == nil,
      "非法版本不产生目录名")

// 路径包含
check(SafePath.isWithin("/tmp/root", child: "/tmp/root/usr/bin"), "子路径在根内")
check(SafePath.isWithin("/tmp/root", child: "/tmp/root"), "根自身包含")
check(!SafePath.isWithin("/tmp/root", child: "/tmp/root2/x"), "前缀相似的兄弟目录不算包含")
check(!SafePath.isWithin("/tmp/root", child: "/etc/passwd"), "根外路径拒绝")

// MARK: - 2. tar 头解析与条目类型拒绝

expectThrow("绝对路径条目解析后校验抛错") {
    let data = makeTar([TarEntry(name: "/etc/passwd", type: TarType.regular, content: Data("x".utf8))])
    let h = try parsedHeader(data)
    try SafeTarExtractor.validateEntry(h)
}
expectThrow(".. 穿越条目抛错") {
    let data = makeTar([TarEntry(name: "../evil", type: TarType.regular)])
    try SafeTarExtractor.validateEntry(try parsedHeader(data))
}
expectThrow("十进制 5（非 ASCII '5' 的控制字节）目录类型拒绝") {
    let data = makeTar([TarEntry(name: "wrong-dir/", type: 5)])
    try SafeTarExtractor.validateEntry(try parsedHeader(data))
}
expectThrow("十进制 2（非 ASCII '2' 的控制字节）软链类型拒绝") {
    let data = makeTar([TarEntry(name: "wrong-link", type: 2, link: "a")])
    try SafeTarExtractor.validateEntry(try parsedHeader(data))
}
expectThrow("hardlink 类型拒绝") {
    let data = makeTar([TarEntry(name: "a", type: TarType.hardlink, link: "b")])
    try SafeTarExtractor.validateEntry(try parsedHeader(data))
}
expectThrow("字符设备拒绝") {
    let data = makeTar([TarEntry(name: "a", type: TarType.charDevice)])
    try SafeTarExtractor.validateEntry(try parsedHeader(data))
}
expectThrow("块设备拒绝") {
    let data = makeTar([TarEntry(name: "a", type: TarType.blockDevice)])
    try SafeTarExtractor.validateEntry(try parsedHeader(data))
}
expectThrow("FIFO 拒绝") {
    let data = makeTar([TarEntry(name: "a", type: TarType.fifo)])
    try SafeTarExtractor.validateEntry(try parsedHeader(data))
}
expectThrow("内容越界 size 拒绝") {
    // 声明一个远超实际数据的 size
    let data = makeTar([TarEntry(name: "a", type: TarType.regular, content: Data("x".utf8))])
    // 手工把 size 字段改大
    var mutated = data
    let big = String(9_999_999_999, radix: 8)
    let bytes = Array(big.utf8.prefix(12))
    mutated.replaceSubrange(124..<124 + bytes.count, with: bytes)
    _ = try parsedHeader(mutated)
}

// 正常类型通过
do {
    let data = makeTar([
        TarEntry(name: "usr/", type: TarType.directory),
        TarEntry(name: "usr/bin/foo", type: TarType.regular, content: Data("hello".utf8)),
        TarEntry(name: "usr/bin/link", type: TarType.symlink, link: "../lib/foo"),
    ])
    var offset = 0
    var count = 0
    while offset + 512 <= data.count {
        guard let h = try SafeTarExtractor.parseHeader(in: data, offset: offset) else { break }
        try SafeTarExtractor.validateEntry(h)
        offset = h.nextOffset
        count += 1
    }
    check(count == 3, "三个正常条目均通过校验")
} catch {
    check(false, "正常条目校验不应抛错: \(error)")
}

// 解压炸弹上限
let limit = SafeTarExtractor.extractionLimit(tarDataCount: 1_000_000)
check(limit == 512 * AppSafetyPolicy.mebibyte, "小归档下限为 512MiB")
check(SafeTarExtractor.exceedsExtractionLimit(current: limit, adding: 1, limit: limit),
      "累计超上限判定")
check(!SafeTarExtractor.exceedsExtractionLimit(current: limit - 1, adding: 1, limit: limit),
      "恰好等于上限不判定超限")
check(SafeTarExtractor.exceedsExtractionLimit(current: UInt64.max, adding: 1, limit: UInt64.max),
      "UInt64 溢出安全判定")

// MARK: - 3. 真实文件系统攻击：哨兵文件不被创建/删除

let fm = FileManager.default
let work = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("app_runtime_\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: work, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: work) }

let outside = work.appendingPathComponent("outside", isDirectory: true)
try fm.createDirectory(at: outside, withIntermediateDirectories: true)
let sentinel = outside.appendingPathComponent("sentinel")
try "keep-me".write(to: sentinel, atomically: true, encoding: .utf8)
let sentinelBefore = try Data(contentsOf: sentinel)

func attackRoot(_ index: Int) -> URL {
    work.appendingPathComponent("root_\(index)", isDirectory: true)
}

let fsAttacks: [(String, Data, String?)] = [
    ("absolute-symlink",
     makeTar([TarEntry(name: "evil", type: TarType.symlink, link: sentinel.path)]),
     "evil"),
    ("relative-escape",
     makeTar([TarEntry(name: "evil", type: TarType.symlink, link: "../outside/sentinel")]),
     "evil"),
    ("deep-escape",
     makeTar([TarEntry(name: "usr/bin/evil", type: TarType.symlink, link: "../../../outside/sentinel")]),
     "usr/bin/evil"),
    ("absolute-regular",
     makeTar([TarEntry(name: "/tmp/should-not-exist-\(UUID().uuidString)", type: TarType.regular, content: Data("x".utf8))]),
     nil),
    ("dotdot-regular",
     makeTar([TarEntry(name: "../escaped.txt", type: TarType.regular, content: Data("x".utf8))]),
     nil),
    ("hardlink",
     makeTar([TarEntry(name: "a", type: TarType.hardlink, link: sentinel.path)]),
     "a"),
]

for (i, attack) in fsAttacks.enumerated() {
    let root = attackRoot(i)
    expectThrow("文件系统攻击被拒: \(attack.0)") {
        try SafeTarExtractor.extract(attack.1, to: root)
    }
    // 沙盒外哨兵保持不变
    let after = (try? Data(contentsOf: sentinel)) ?? Data()
    check(after == sentinelBefore, "哨兵未被修改/删除: \(attack.0)")
    if let createdRelative = attack.2 {
        check(!fm.fileExists(atPath: root.appendingPathComponent(createdRelative).path),
              "攻击条目未在解包根内落地: \(attack.0)")
    }
}

// 逃逸到 work 根的普通文件不应被创建
check(!fm.fileExists(atPath: work.appendingPathComponent("escaped.txt").path),
      "../escaped.txt 未写到解包根外")

// MARK: - 4. 正常 deb 结构可解包，包内相对链接可用

do {
    let root = attackRoot(100)
    let deb = makeTar([
        TarEntry(name: "./", type: TarType.directory),
        TarEntry(name: "./README", type: TarType.regular, content: Data("readme".utf8)),
        TarEntry(name: "usr/", type: TarType.directory),
        TarEntry(name: "usr/lib/", type: TarType.directory),
        TarEntry(name: "usr/lib/foo", type: TarType.regular, content: Data("libcontent".utf8)),
        TarEntry(name: "usr/bin/", type: TarType.directory),
        TarEntry(name: "usr/bin/link", type: TarType.symlink, link: "../lib/foo"),
    ])
    try SafeTarExtractor.extract(deb, to: root)

    let readme = root.appendingPathComponent("README")
    check((try? String(contentsOf: readme, encoding: .utf8)) == "readme", "正常文件内容正确")

    let link = root.appendingPathComponent("usr/bin/link")
    var isDir: ObjCBool = false
    _ = fm.fileExists(atPath: link.path, isDirectory: &isDir)
    let attrs = try fm.attributesOfItem(atPath: link.path)
    check(attrs[.type] as? FileAttributeType == .typeSymbolicLink, "相对符号链接被创建")
    let resolved = try String(contentsOfFile: link.path, encoding: .utf8)
    check(resolved == "libcontent", "包内相对符号链接可解析到内容")
    let linkTarget = try fm.destinationOfSymbolicLink(atPath: link.path)
    check(linkTarget == "../lib/foo", "符号链接保持相对目标: \(linkTarget)")
} catch {
    check(false, "正常 deb 解包失败: \(error)")
}

// MARK: - 5. 磁盘预算与底线

let smallTotal: UInt64 = 100 * AppSafetyPolicy.mebibyte
let reserveSmall = AppSafetyPolicy.safetyReserveBytes(totalVolumeBytes: smallTotal)
check(reserveSmall == AppSafetyPolicy.minimumSafetyReserveBytes, "小卷采用 8GiB 硬底线")

let input1MiB: UInt64 = AppSafetyPolicy.mebibyte
if let budget = AppSafetyPolicy.conversionDiskBudget(inputBytes: input1MiB, totalVolumeBytes: smallTotal) {
    let peak = input1MiB * 4 + 512 * AppSafetyPolicy.mebibyte
    check(budget.peakNeedBytes == peak, "峰值 = input*4+512MiB")
    check(budget.requiredFreeBytes == peak + reserveSmall, "所需 = 峰值+底线")

    let ok = SafeDiskPolicy.conversionDecision(
        inputBytes: input1MiB, freeBytes: budget.requiredFreeBytes, totalVolumeBytes: smallTotal)
    check(ok.ok, "恰好满足时放行")

    let short = SafeDiskPolicy.conversionDecision(
        inputBytes: input1MiB, freeBytes: budget.requiredFreeBytes - 1, totalVolumeBytes: smallTotal)
    check(!short.ok && !short.message.isEmpty, "差 1 字节也拒绝且有中文提示")
} else {
    check(false, "常规输入应能算出预算")
}

let huge = SafeDiskPolicy.conversionDecision(
    inputBytes: UInt64.max, freeBytes: 0, totalVolumeBytes: UInt64.max)
check(!huge.ok, "整数溢出输入安全失败")

let bigTotal: UInt64 = 1_000_000_000_000 // ~1TB
let reserveBig = AppSafetyPolicy.safetyReserveBytes(totalVolumeBytes: bigTotal)
check(reserveBig == AppSafetyPolicy.minimumSafetyReserveBytes, "大卷仍采用固定 8GiB 安全底线")

// MARK: - 6. 178 恢复决策 / 171 弹窗 / 分身判定

check(SafeRecoveryPolicy.shouldAttempt178Recovery(
    exitCode: 178, isRecoveryAttempt: false, baselineExists: true, sizeMatches: true, hashMatches: nil),
    "首次 178 且基线大小一致可自动恢复")
check(!SafeRecoveryPolicy.shouldAttempt178Recovery(
    exitCode: 178, isRecoveryAttempt: true, baselineExists: true, sizeMatches: true, hashMatches: nil),
    "恢复尝试中防重入")
check(!SafeRecoveryPolicy.shouldAttempt178Recovery(
    exitCode: 178, isRecoveryAttempt: false, baselineExists: false, sizeMatches: true, hashMatches: nil),
    "基线缺失不恢复")
check(!SafeRecoveryPolicy.shouldAttempt178Recovery(
    exitCode: 178, isRecoveryAttempt: false, baselineExists: true, sizeMatches: false, hashMatches: nil),
    "大小不一致不恢复")
check(!SafeRecoveryPolicy.shouldAttempt178Recovery(
    exitCode: 178, isRecoveryAttempt: false, baselineExists: true, sizeMatches: true, hashMatches: false),
    "哈希不一致不恢复")
check(SafeRecoveryPolicy.shouldAttempt178Recovery(
    exitCode: 178, isRecoveryAttempt: false, baselineExists: true, sizeMatches: true, hashMatches: true),
    "哈希一致可恢复")
check(!SafeRecoveryPolicy.shouldAttempt178Recovery(
    exitCode: 171, isRecoveryAttempt: false, baselineExists: true, sizeMatches: true, hashMatches: nil),
    "171 不走 178 恢复")

check(SafeRecoveryPolicy.shouldPromptForceConfirmation(exitCode: 171, force: false), "171 非强装需弹窗")
check(!SafeRecoveryPolicy.shouldPromptForceConfirmation(exitCode: 171, force: true), "已确认强装不再弹窗")
check(!SafeRecoveryPolicy.shouldPromptForceConfirmation(exitCode: 0, force: false), "成功不弹窗")

check(SafeRecoveryPolicy.isSiblingBundleInstall(
    bundleIdMode: "sibling", siblingBundleId: "com.x.whale", originalBundleId: "com.x"),
    "分身安装识别")
check(!SafeRecoveryPolicy.isSiblingBundleInstall(
    bundleIdMode: "keep", siblingBundleId: "com.x.whale", originalBundleId: "com.x"),
    "keep 模式不是分身")
check(!SafeRecoveryPolicy.isSiblingBundleInstall(
    bundleIdMode: "sibling", siblingBundleId: "com.x", originalBundleId: "com.x"),
    "分身 ID 与原版相同不算分身")

// MARK: - 7. 基线去重身份

check(SafeBaselinePolicy.isDuplicate(
    candidateSize: 100, originalSize: 100, candidateSHA256: "abc", originalSHA256: "abc", sameInode: false),
    "同大小同 SHA 判定重复")
check(!SafeBaselinePolicy.isDuplicate(
    candidateSize: 100, originalSize: 100, candidateSHA256: "abc", originalSHA256: "abd", sameInode: false),
    "SHA 不同不算重复")
check(SafeBaselinePolicy.isDuplicate(
    candidateSize: 100, originalSize: 100, candidateSHA256: nil, originalSHA256: nil, sameInode: true),
    "同 inode（硬链接）即使无哈希也算同一内容")
check(!SafeBaselinePolicy.isDuplicate(
    candidateSize: 100, originalSize: 100, candidateSHA256: nil, originalSHA256: nil, sameInode: false),
    "无哈希且不同 inode 不贸然判重")
check(!SafeBaselinePolicy.isDuplicate(
    candidateSize: 99, originalSize: 100, candidateSHA256: "abc", originalSHA256: "abc", sameInode: false),
    "大小不同不算重复")
check(SafeBaselinePolicy.verify(exists: true, sizeMatches: true, hashMatches: nil), "恢复校验通过")
check(!SafeBaselinePolicy.verify(exists: false, sizeMatches: true, hashMatches: nil), "文件不存在校验失败")
check(!SafeBaselinePolicy.verify(exists: true, sizeMatches: true, hashMatches: false), "哈希不符校验失败")

// MARK: - 8. 孤儿临时目录清理

let tempRoot = work.appendingPathComponent("temp", isDirectory: true)
try? fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
let debDir = tempRoot.appendingPathComponent("deb-1234", isDirectory: true)
check(SafeTempCleanup.isOrphanTempItem(atPath: debDir.path, isDirectory: true), "deb-* 解包目录可清理")
check(!SafeTempCleanup.isOrphanTempItem(
    atPath: debDir.path, isDirectory: true, activeTempPaths: [debDir.path]),
    "正在使用的任务目录跳过")
check(!SafeTempCleanup.isOrphanTempItem(
    atPath: tempRoot.appendingPathComponent("Documents").path, isDirectory: true),
    "非临时前缀目录不动")
check(SafeTempCleanup.isOrphanTempItem(
    atPath: tempRoot.appendingPathComponent("engine-abcd.deb").path, isDirectory: false),
    "引擎临时 deb 可清理")
check(SafeTempCleanup.isOrphanTempItem(
    atPath: tempRoot.appendingPathComponent("engine-download-efgh.deb").path, isDirectory: false),
    "下载临时 deb 可清理")
check(!SafeTempCleanup.isOrphanTempItem(
    atPath: tempRoot.appendingPathComponent("finished.ipa").path, isDirectory: false),
    "成品 IPA 不清理")
check(!SafeTempCleanup.isOrphanTempItem(
    atPath: tempRoot.appendingPathComponent("deb-file.deb").path, isDirectory: false),
    "非目录的 deb 前缀文件不按解包目录清理")

// MARK: - 9. CoreKit 错误码中文解释

check((SafeCoreKitMessages.blockMessage(code: 29, rawError: nil, bundleId: "com.x") ?? "").contains("保护"),
      "29 保护 Bundle 文案")
check((SafeCoreKitMessages.blockMessage(code: 30, rawError: nil, bundleId: nil) ?? "").contains("扩展"),
      "30 高危扩展文案")
check((SafeCoreKitMessages.blockMessage(code: 31, rawError: nil, bundleId: nil) ?? "").contains("Bundle"),
      "31 Info.plist/Bundle ID 文案")
check((SafeCoreKitMessages.blockMessage(code: 28, rawError: nil, bundleId: nil) ?? "").contains("磁盘"),
      "28 磁盘文案")
check(SafeCoreKitMessages.blockMessage(code: 99, rawError: "x", bundleId: nil) == nil,
      "未知错误码不臆造文案")

// MARK: - 结果

print("app_runtime tests: \(passed) assertions passed, \(failures) failed")
if failures > 0 { exit(1) }
exit(0)

// MARK: - manifest 相对路径剥前缀回归测试（符号链接根路径场景）
do {
    let fm = FileManager.default
    let tmpBase = fm.temporaryDirectory.appendingPathComponent("wc-rel-" + UUID().uuidString)
    let realDir = tmpBase.appendingPathComponent("real", isDirectory: true)
    let fileInLib = realDir.appendingPathComponent("libraries/test.dylib")
    try fm.createDirectory(at: fileInLib.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("abc".utf8).write(to: fileInLib)
    let linkDir = tmpBase.appendingPathComponent("link")
    try fm.createSymbolicLink(at: linkDir, withDestinationURL: realDir)
    let r1 = EnginePackManifestPaths.relativePath(of: fileInLib, under: linkDir)
    let r2 = EnginePackManifestPaths.relativePath(of: fileInLib.resolvingSymlinksInPath(), under: linkDir)
    let r3 = EnginePackManifestPaths.relativePath(of: linkDir.appendingPathComponent("libraries/test.dylib"), under: realDir)
    check(r1 == "libraries/test.dylib", "manifest relativePath mismatch r1=\(String(describing: r1))")
    check(r2 == "libraries/test.dylib", "manifest relativePath mismatch r2=\(String(describing: r2))")
    check(r3 == "libraries/test.dylib", "manifest relativePath mismatch r3=\(String(describing: r3))")
    check(EnginePackManifestPaths.relativePath(of: realDir.appendingPathComponent("manifest.json"), under: realDir) == nil, "manifest.json 自身不应入 files")
    check(EnginePackManifestPaths.relativePath(of: tmpBase.appendingPathComponent("outside.txt"), under: realDir) == nil, "包外路径不应生成相对路径")
} catch {
    check(false, "manifest 相对路径测试抛出异常: \(error)")
}

// MARK: - 引擎校验结果汇总回归测试（空 errors/warnings 不得误判失败）
let sumOK = EnginePackValidationSummary.summarize(valid: true, errors: [], warnings: [], checkedFiles: 64)
check(sumOK.passed, "空错误列表时 valid=true 应判定通过")
check(sumOK.message.contains("64"), "通过摘要应包含已核对文件数")
let sumWarn = EnginePackValidationSummary.summarize(valid: true, errors: [], warnings: ["轻微提示"], checkedFiles: 10)
check(sumWarn.passed && sumWarn.message.contains("轻微提示"), "仅有 warning 不应判失败且应展示提示")
let sumBad = EnginePackValidationSummary.summarize(valid: false, errors: ["SHA-256 不匹配：libraries/x"], warnings: [], checkedFiles: 1)
check(!sumBad.passed && sumBad.message.contains("SHA-256 不匹配"), "真实错误应判失败并展示原因")
let sumIgnoreEmpty = EnginePackValidationSummary.summarize(valid: true, errors: ["  ", ""], warnings: [""], checkedFiles: 3)
check(sumIgnoreEmpty.passed, "空白占位字符串不应误判为错误")
