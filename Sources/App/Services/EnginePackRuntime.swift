import Foundation
import Combine
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
final class EnginePackManager: NSObject, ObservableObject {
    @Published var packs: [EnginePackInfo] = []
    @Published var activeEngineId: String?
    @Published var isDownloading = false
    @Published var downloadProgress: Double = 0
    @Published var downloadStage = ""
    @Published var lastError: String?
    @Published var validationMessage: String?
    @Published var lastImportedDebSHA256: String?

    private let defaultsKey = "WhaleCompat.activeEngineId.v1"
    private var downloadSession: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var resumeData: Data?
    private var currentVersion = ""
    private var currentExpectedSHA = ""
    private var currentExpectedSize: Int64?
    private var currentDebURL: URL?
    private var retryCount = 0
    private var downloadCompletion: CheckedContinuation<URL, Error>?
    var downloadProgressHandler: ((String, Double) -> Void)?

    var activePack: EnginePackInfo? {
        packs.first { $0.id == activeEngineId } ?? packs.first { $0.isBuiltin }
    }

    var activeEnginePath: String? { activePack?.path }

    /// 仅返回 manifest 与必需 dylib 均存在、且 EnginePackValidator 未报硬错误的目录。
    var usableEnginePath: String? {
        guard let path = activeEnginePath,
              FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).appendingPathComponent("manifest.json").path) else {
            return nil
        }
        let manifestPath = URL(fileURLWithPath: path).appendingPathComponent("manifest.json").path
        let validation = EnginePackValidator.validate(manifestPath: manifestPath, helperApiVersion: 1)
        guard validation.valid else { return nil }
        return path
    }

    override init() {
        super.init()
        activeEngineId = UserDefaults.standard.string(forKey: defaultsKey)
    }

    func bootstrap() {
        scanBundledEngine()
        scanUserEngines()
        if activeEngineId == nil {
            activeEngineId = packs.first(where: { $0.isBuiltin })?.id ?? packs.first?.id
        }
    }

    private func scanBundledEngine() {
        let root = Bundle.main.resourceURL?.appendingPathComponent("EnginePack") ?? Bundle.main.bundleURL.appendingPathComponent("EnginePack")
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        if let info = makeInfo(from: root, source: "内置", isBuiltin: true) {
            packs.removeAll { $0.id == info.id }
            packs.insert(info, at: 0)
        }
    }

    private func scanUserEngines() {
        guard let directories = try? FileManager.default.contentsOfDirectory(at: AppPaths.engines, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return }
        var priorSHAOK: [String: Bool] = [:]
        for item in packs where item.shaOK != nil {
            priorSHAOK[item.id] = item.shaOK!
        }
        var infos: [EnginePackInfo] = []
        for directory in directories where directory.lastPathComponent != ".DS_Store" {
            guard directory.hasDirectoryPath else { continue }
            if var info = makeInfo(from: directory, source: "用户导入", isBuiltin: false) {
                if let knownSHA = priorSHAOK[info.id] {
                    info.shaOK = knownSHA
                }
                infos.append(info)
            }
        }
        // 同 engineId 存在多个目录时，规范目录（encore-<版本>）后写入以覆盖旧时间戳副本。
        infos.sort { lhs, rhs in
            let lCanonical = lhs.path.hasSuffix("/" + lhs.engineId)
            let rCanonical = rhs.path.hasSuffix("/" + rhs.engineId)
            if lCanonical != rCanonical { return !lCanonical }
            return lhs.installedAt < rhs.installedAt
        }
        for info in infos {
            packs.removeAll { $0.id == info.id }
            packs.append(info)
        }
        packs.sort { $0.installedAt > $1.installedAt }
    }

    private func makeInfo(from directory: URL, source: String, isBuiltin: Bool) -> EnginePackInfo? {
        let manifestURL = directory.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path),
              let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(EnginePackManifest.self, from: data) else {
            return nil
        }
        var total: Int64 = 0
        var fileCount = 0
        if let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) {
            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }
                fileCount += 1
                total += Int64(values.fileSize ?? 0)
            }
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path)
        let date = attributes?[.creationDate] as? Date ?? Date()
        let id = manifest.engineId.isEmpty ? directory.lastPathComponent : manifest.engineId
        return EnginePackInfo(
            id: id,
            engineId: manifest.engineId,
            version: manifest.version,
            upstreamCommit: manifest.upstreamCommit,
            debVersion: manifest.debVersion,
            arch: manifest.arch,
            helperApiMin: manifest.helperApiMin,
            helperApiMax: manifest.helperApiMax,
            path: directory.path,
            source: source,
            isBuiltin: isBuiltin,
            fileCount: fileCount,
            totalBytes: total,
            shaOK: nil,
            installedAt: date,
            downloadURL: nil,
            expectedSHA256: manifest.debSHA256
        )
    }

    func setActive(_ id: String) {
        activeEngineId = id
        UserDefaults.standard.set(id, forKey: defaultsKey)
        validationMessage = "已切换引擎；正在运行或排队中的转换会在下次启动任务时使用新引擎。"
    }

    func deletePack(_ id: String) {
        guard let pack = packs.first(where: { $0.id == id }), !pack.isBuiltin else { return }
        try? FileManager.default.removeItem(atPath: pack.path)
        packs.removeAll { $0.id == id }
        if activeEngineId == id {
            activeEngineId = packs.first(where: { $0.isBuiltin })?.id ?? packs.first?.id
            if let activeEngineId { UserDefaults.standard.set(activeEngineId, forKey: defaultsKey) }
        }
        scanUserEngines()
    }

    func verifyActiveEngine() {
        guard let pack = activePack else {
            validationMessage = "尚未选择引擎包。"
            return
        }
        let manifestPath = URL(fileURLWithPath: pack.path).appendingPathComponent("manifest.json").path
        let result = EnginePackValidator.validate(manifestPath: manifestPath, helperApiVersion: 1)
        let summary = EnginePackValidationSummary.summarize(valid: result.valid, errors: result.errors, warnings: result.warnings, checkedFiles: result.checkedFiles)
        if let index = packs.firstIndex(where: { $0.id == pack.id }) {
            packs[index].shaOK = summary.passed
        }
        validationMessage = summary.message
    }

    // MARK: - Remote download

    func downloadOfficialEngine(version: String = "0.6.10") {
        Task {
            do {
                _ = try await downloadOfficialEngineAsync(version: version)
            } catch {
                await finishDownloadFailure(error)
            }
        }
    }

    func downloadOfficialEngineAsync(version: String = "0.6.10") async throws -> URL {
        guard !isDownloading else {
            throw WhaleError("引擎包正在下载中，请等待当前任务完成。")
        }
        currentVersion = version
        retryCount = 0
        isDownloading = true
        downloadProgress = 0
        downloadStage = "正在通过 HTTPS 读取官方软件源 Packages…"
        lastError = nil
        currentExpectedSHA = ""
        currentExpectedSize = nil

        let package = try await fetchPackageMetadata(version: version)
        currentExpectedSHA = package.sha256
        currentExpectedSize = package.size
        currentDebURL = package.url

        return try await withCheckedThrowingContinuation { continuation in
            downloadCompletion = continuation
            Task { await startDownload(url: package.url) }
        }
    }

    /// 转换链路在缺少可用 Encore 包时调用；成功返回已解包且 manifest 校验通过的引擎根目录。
    func ensureOfficialEngineIfNeeded(
        version: String = "0.6.10",
        progress: (@Sendable (String, Double) -> Void)? = nil
    ) async throws -> String {
        if let existing = usableEnginePath {
            progress?("已使用本地引擎包", 1)
            return existing
        }

        downloadProgressHandler = progress
        defer { downloadProgressHandler = nil }
        let path = try await downloadOfficialEngineAsync(version: version).path
        progress?("引擎包校验与导入完成", 1)
        return path
    }

    private func fetchPackageMetadata(version: String) async throws -> OfficialEnginePackage {
        let packagesURL = EnginePackageSecurity.officialPackagesURL
        var request = URLRequest(url: packagesURL)
        request.timeoutInterval = 60
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw WhaleError("官方软件源返回异常，请检查网络或稍后重试。")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw WhaleError("Packages 索引不是 UTF-8 文本。")
        }
        let packages = try EnginePackageSecurity.parsePackages(text)
        let matches = packages.filter {
            $0.package == "dev.px86.encore-lite" &&
            $0.architecture == "iphoneos-arm64" &&
            (version == "latest" || $0.version == version)
        }
        guard let package = matches.last else {
            throw WhaleError("未在官方源找到 \(version) 的 iphoneos-arm64 包；为避免使用无哈希来源，已中止下载。")
        }
        let url = try EnginePackageSecurity.secureDownloadURL(filename: package.filename)
        return OfficialEnginePackage(
            url: url,
            sha256: package.sha256,
            size: package.size,
            filename: package.filename,
            version: package.version
        )
    }

    private func startDownload(url: URL) async {
        downloadTask?.cancel()
        await MainActor.run {
            downloadStage = resumeData == nil ? "正在下载引擎 deb…" : "正在断点续传…"
        }
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForResource = 1800
        configuration.timeoutIntervalForRequest = 120
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        downloadSession = session
        if let resumeData {
            downloadTask = session.downloadTask(withResumeData: resumeData)
        } else {
            downloadTask = session.downloadTask(with: url)
        }
        downloadTask?.resume()
    }

    func cancelDownload() {
        downloadTask?.cancel(byProducingResumeData: { [weak self] data in
            self?.resumeData = data
        })
        downloadSession?.invalidateAndCancel()
        isDownloading = false
        downloadStage = "已暂停，可稍后继续。"
        completeDownload(with: .failure(WhaleError("下载已取消。")))
    }

    func resumeDownload() {
        guard let url = currentDebURL, !isDownloading else { return }
        isDownloading = true
        Task { await startDownload(url: url) }
    }

    private func finishDownloadFailure(_ error: Error) async {
        await MainActor.run {
            self.isDownloading = false
            self.lastError = error.localizedDescription
            self.downloadStage = "下载失败：\(error.localizedDescription)"
            self.completeDownload(with: .failure(error))
        }
    }

    private func completeDownload(with result: Result<URL, Error>) {
        guard let continuation = downloadCompletion else { return }
        downloadCompletion = nil
        continuation.resume(with: result)
    }

    // MARK: - Local deb import

    func importDeb(from url: URL) async throws {
        await MainActor.run {
            isDownloading = true
            downloadProgress = 0.1
            downloadStage = "正在校验并解包本地 deb…"
            lastError = nil
        }
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        let destination = AppPaths.temp.appendingPathComponent("engine-\(UUID().uuidString).deb")
        try FileSecurity.copySecurityScopedURL(url, to: destination)
        // destination 是本函数复制到缓存的副本；无论成功失败都清理。
        // 注意：绝不删除用户原始导入文件 url（安全域资源）。
        defer { try? FileManager.default.removeItem(at: destination) }
        let sha: String
        do {
            sha = try PureSHA256.hexOfFile(at: destination.path)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw WhaleError("无法计算本地 deb 的 SHA-256：\(error.localizedDescription)")
        }
        await MainActor.run {
            self.lastImportedDebSHA256 = sha
            self.downloadStage = "本地 deb SHA-256：\(sha)"
        }
        if !currentExpectedSHA.isEmpty,
           !EnginePackageSecurity.sha256Matches(actual: sha, expected: currentExpectedSHA) {
            try? FileManager.default.removeItem(at: destination)
            throw WhaleError("SHA-256 不匹配，已删除并拒绝导入：\(sha)")
        }
        let packURL = try await extractDebToEngineAsync(destination, requestedVersion: currentVersion)
        await MainActor.run {
            self.isDownloading = false
            self.downloadProgress = 1
            self.downloadStage = "引擎包已安装；本地 deb SHA-256 已记录。"
            self.scanUserEngines()
            if let info = packs.first(where: { $0.path == packURL.path }) {
                setActive(info.id)
            }
            self.verifyActiveEngine()
        }
    }

    nonisolated private func extractDebToEngineAsync(_ debURL: URL, requestedVersion: String) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try EnginePackManager.extractDebToEngineWork(debURL, currentVersion: requestedVersion)
        }.value
    }

    nonisolated private static func extractDebToEngineWork(_ debURL: URL, currentVersion: String) throws -> URL {
        // 解包前预留至少 250MB 可用空间，避免在低剩余空间设备上写坏半成品目录。
        let freeBytes = SafeVolumeCapacity.availableFreeBytes(forPath: NSHomeDirectory())
        if freeBytes < 250 * 1_048_576 {
            throw WhaleError("剩余磁盘空间不足 250 MB，无法安全解包引擎。请先清理设备存储空间后重试。")
        }

        let work = AppPaths.temp.appendingPathComponent("deb-\(UUID().uuidString)", isDirectory: true)
        AppPaths.ensure(work)
        // 解包工作目录只在本函数内使用，退出时无条件清理（失败也不残留）。
        defer { try? FileManager.default.removeItem(at: work) }

        let members = try DebArchive.readMembers(from: debURL)
        guard let dataMember = members.first(where: { $0.name.hasPrefix("data.tar") }) else {
            throw WhaleError("deb 中没有 data.tar 压缩包。")
        }
        let tarData = try decompressDebMember(dataMember)

        let extracted = work.appendingPathComponent("root", isDirectory: true)
        AppPaths.ensure(extracted)
        try TarArchive.extract(tarData, to: extracted)

        var controlText: String?
        if let controlMember = members.first(where: { $0.name.hasPrefix("control.tar") }) {
            let controlTarData = try decompressDebMember(controlMember)
            let controlRoot = work.appendingPathComponent("control", isDirectory: true)
            AppPaths.ensure(controlRoot)
            try TarArchive.extract(controlTarData, to: controlRoot)
            controlText = EnginePackVersionReader.controlText(in: controlRoot)
        }

        // 优先使用 deb control 内真实版本号，避免用上次下载的 currentVersion 误标本地导入的其他版本 deb。
        let detectedVersion = try detectVersion(dataRoot: extracted, controlText: controlText, debURL: debURL, fallbackVersion: currentVersion)
        let version: String
        if AppSafetyPolicy.isSafeEngineVersion(detectedVersion), !detectedVersion.isEmpty {
            version = detectedVersion
        } else if !currentVersion.isEmpty, AppSafetyPolicy.isSafeEngineVersion(currentVersion) {
            version = currentVersion
        } else {
            version = detectedVersion
        }
        guard let engineID = AppSafetyPolicy.safeEngineDirectoryName(version: version) else {
            throw WhaleError("引擎版本号非法（仅允许数字点分版本，如 0.6.10），已中止安装。")
        }

        let enginesRoot = AppPaths.engines.standardizedFileURL.path
        let target = AppPaths.engines.appendingPathComponent(engineID, isDirectory: true)
        let targetPath = target.standardizedFileURL.path
        // 双保险：engineID 已无路径分隔符，这里再确认最终目录确实位于 Engines 根内。
        guard SafePath.isWithin(enginesRoot, child: targetPath) else {
            throw WhaleError("引擎安装目录越出 Engines 根，已中止且未删除任何文件：\(targetPath)")
        }

        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: targetPath) {
            // 同版本已存在：先在 Engines/.backups 内安全备份，确认备份路径仍在根内后再移走，
            // 绝不直接 removeItem 一个可能被构造为越界/符号链接的目标。
            let backupDir = AppPaths.engines.appendingPathComponent(".backups", isDirectory: true)
            AppPaths.ensure(backupDir)
            let stamp = Int(Date().timeIntervalSince1970)
            let backup = backupDir.appendingPathComponent("\(engineID).\(stamp)", isDirectory: true)
            let backupPath = backup.standardizedFileURL.path
            guard SafePath.isWithin(enginesRoot, child: backupPath) else {
                throw WhaleError("引擎备份目录越界，已中止：\(backupPath)")
            }
            try fileManager.moveItem(at: target, to: backup)
        }
        AppPaths.ensure(target)
        do {
            try EnginePackLayoutMapper.materialize(from: extracted, to: target)
            let debSHA = (try? PureSHA256.hexOfFile(at: debURL.path)) ?? FileSecurity.sha256(of: debURL)
            try writeManifest(for: target, version: version, debSHA: debSHA)
            // 清理早期版本留下的 "<engineID>-<时间戳>" 残留目录（可能带坏清单），只删严格匹配数字后缀的同级目录。
            let legacyPrefix = "\(engineID)-"
            if let children = try? fileManager.contentsOfDirectory(atPath: AppPaths.engines.path) {
                for childName in children {
                    guard childName.hasPrefix(legacyPrefix) else { continue }
                    let stamp = String(childName.dropFirst(legacyPrefix.count))
                    guard !stamp.isEmpty, stamp.allSatisfy({ $0.isNumber }) else { continue }
                    let stale = AppPaths.engines.appendingPathComponent(childName, isDirectory: true)
                    guard SafePath.isWithin(enginesRoot, child: stale.standardizedFileURL.path) else { continue }
                    try? fileManager.removeItem(at: stale)
                }
            }
            return target
        } catch {
            try? fileManager.removeItem(at: target)
            throw error
        }
    }

    nonisolated private static func decompressDebMember(_ member: DebMember) throws -> Data {
        if member.name.hasSuffix(".xz") {
            var out: UnsafeMutableRawPointer?
            var outLen = 0
            var err: UnsafeMutablePointer<CChar>?
            let code = member.data.withUnsafeBytes { bytes in
                WCXZExtractMemory(bytes.baseAddress, bytes.count, &out, &outLen, &err)
            }
            guard code == 0, let out, outLen > 0 else {
                let message = err.map { String(cString: $0) } ?? "xz 解压失败"
                if let err { free(err) }
                throw WhaleError(message)
            }
            defer { free(out) }
            return Data(bytes: out, count: outLen)
        }
        if member.name.hasSuffix(".gz") {
            return try GZipDecompressor.decompress(member.data)
        }
        if member.name.hasSuffix(".zst") {
            throw WhaleError("当前 deb 使用 zstd 压缩。请使用官方 xz 版本，或通过开发机构建脚本预解包；App 内不会执行未签名安装脚本。")
        }
        return member.data
    }

    nonisolated private static func detectVersion(dataRoot: URL, controlText: String?, debURL: URL, fallbackVersion: String) throws -> String {
        if let controlVersion = try EnginePackVersionReader.version(fromControlText: controlText),
           !controlVersion.isEmpty {
            return controlVersion
        }

        let controlURL = dataRoot.appendingPathComponent("control")
        if let text = try? String(contentsOf: controlURL, encoding: .utf8),
           let controlVersion = try EnginePackVersionReader.version(fromControlText: text),
           !controlVersion.isEmpty {
            return controlVersion
        }

        let filename = debURL.lastPathComponent
        if let range = filename.range(of: #"_(\d+\.\d+(?:\.\d+)?)(?:[-_]|$)"#, options: .regularExpression) {
            let matched = String(filename[range])
            let digits = matched.trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
            let candidate: String
            if let dot = digits.firstIndex(where: { $0.isNumber == false && $0 != "." }) {
                candidate = String(digits[..<dot])
            } else {
                candidate = digits
            }
            if AppSafetyPolicy.isSafeEngineVersion(candidate) {
                return candidate
            }
        }
        // 兜底只允许安全版本；"latest" 等选择器不能作为引擎目录名。
        if AppSafetyPolicy.isSafeEngineVersion(fallbackVersion) {
            return fallbackVersion
        }
        throw WhaleError("无法从 deb 解析出合法的数字点分引擎版本（如 0.6.10），已中止安装以避免越界目录。")
    }

    nonisolated private static func writeManifest(for directory: URL, version: String, debSHA: String) throws {
        var files: [String: String] = [:]
        let rootURL = directory.resolvingSymlinksInPath().standardizedFileURL
        let enumerator = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey])
        while let url = enumerator?.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]), values.isDirectory == false else { continue }
            guard let relative = EnginePackManifestPaths.relativePath(of: url, under: rootURL) else { continue }
            files[relative] = try PureSHA256.hexOfFile(at: url.path)
        }
        let manifest: [String: Any] = [
            "schemaVersion": 1,
            "engineId": "encore-\(version)",
            "version": version,
            "upstreamCommit": "21b9b75374254f456eb44e32f0ff9b6282a5fef8",
            "debVersion": version,
            "debSHA256": debSHA.lowercased(),
            "arch": "iphoneos-arm64",
            "helperApiMin": 1,
            "helperApiMax": 1,
            "files": files
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes])
        try data.write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
    }
}

extension EnginePackManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let destination = AppPaths.temp.appendingPathComponent("engine-download-\(UUID().uuidString).deb")
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: location, to: destination)
            Task { @MainActor in
                do {
                    guard !currentExpectedSHA.isEmpty else {
                        throw WhaleError("官方 Packages 缺少 SHA-256 字段，已中止安装；不会使用未校验的下载文件。")
                    }
                    downloadStage = "正在校验 SHA-256 与文件大小…"
                    try EnginePackageSecurity.verifyFile(
                        at: destination,
                        expectedSHA256: currentExpectedSHA,
                        expectedSize: currentExpectedSize
                    )
                    downloadProgress = 1
                    downloadStage = "SHA-256 校验通过，正在解包并生成引擎清单…"
                    let packURL = try await extractDebToEngineAsync(destination, requestedVersion: currentVersion)
                    // 解包成功后删除下载到缓存的临时 deb（失败分支已在 catch 中清理）。
                    try? FileManager.default.removeItem(at: destination)
                    isDownloading = false
                    downloadStage = "引擎包校验、解包与导入完成。"
                    scanUserEngines()
                    if let info = packs.first(where: { $0.path == packURL.path }) { setActive(info.id) }
                    verifyActiveEngine()
                    completeDownload(with: .success(packURL))
                } catch {
                    // verifyFile 在大小/SHA 不匹配时会主动删除文件；据此识别“传输损坏/截断”并自动重下，
                    // 解包或磁盘空间类失败不盲目重下，直接给出真实错误。
                    let rejectedByVerifier = !FileManager.default.fileExists(atPath: destination.path)
                    try? FileManager.default.removeItem(at: destination)
                    if rejectedByVerifier, retryCount < 3, let url = currentDebURL {
                        retryCount += 1
                        downloadProgress = 0
                        downloadStage = "下载文件大小或哈希校验未通过，正在第 \(retryCount) 次重新下载…"
                        await startDownload(url: url)
                    } else {
                        await finishDownloadFailure(error)
                    }
                }
            }
        } catch {
            Task { @MainActor in await finishDownloadFailure(error) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let progress = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        Task { @MainActor in
            self.downloadProgress = progress
            self.downloadStage = "正在下载引擎… \(Formatters.bytes(totalBytesWritten))"
            self.downloadProgressHandler?(self.downloadStage, progress)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        Task { @MainActor in
            guard let error else { return }
            let nsError = error as NSError
            if nsError.code == NSUserCancelledError { return }
            if retryCount < 3 {
                retryCount += 1
                resumeData = (error as NSError).userInfo["NSURLSessionDownloadTaskResumeData"] as? Data
                downloadStage = "网络中断，正在第 \(retryCount) 次重试…"
                if let url = currentDebURL { await startDownload(url: url) }
            } else {
                await finishDownloadFailure(error)
            }
        }
    }
}

enum EnginePackVersionReader {
    static func controlText(in directory: URL) -> String? {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return nil }

        for case let url as URL in enumerator where url.lastPathComponent == "control" {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                return text
            }
        }
        return nil
    }

    /// 解析 control 文本中的 Version 字段。版本必须是纯数字点分形式
    /// （如 0.6.10），拒绝 `/`、`\`、`..`、空格等可能用于路径穿越的内容。
    static func version(fromControlText text: String?) throws -> String? {
        guard let text else { return nil }
        for line in text.components(separatedBy: .newlines) where line.hasPrefix("Version:") {
            let value = String(line.dropFirst("Version:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            guard AppSafetyPolicy.isSafeEngineVersion(value) else {
                throw WhaleError("引擎 control 中的版本号非法（仅允许数字点分版本，如 0.6.10），已拒绝解包：\(value)")
            }
            return value
        }
        return nil
    }
}

enum EnginePackLayoutMapper {
    private static let versionPattern = #"^\d+\.\d+(?:\.\d+)?$"#

    /// 与 Patcher `fetch_engine_pack.py: map_member` 对齐：
    /// 先去除 jailbreak 前缀和前导 `./`，再按 doc/share/lib 规则映射。
    static func mapMember(_ debRel: String) -> String? {
        var rel = debRel
        if rel.hasPrefix("/") { return nil }

        while rel.hasPrefix("./") {
            rel = String(rel.dropFirst(2))
        }
        for prefix in ["var/jb/", "/var/jb/"] where rel.hasPrefix(prefix) {
            rel = String(rel.dropFirst(prefix.count))
            break
        }

        guard !rel.hasPrefix("/"), !rel.contains("..") else { return nil }

        let docsPrefix = "usr/share/doc/encore-lite/"
        if rel.hasPrefix(docsPrefix) {
            let rest = String(rel.dropFirst(docsPrefix.count))
            guard !rest.isEmpty else { return nil }
            return "licenses/\(rest)"
        }

        let sharePrefix = "usr/share/encore-lite/"
        if rel.hasPrefix(sharePrefix) {
            let rest = String(rel.dropFirst(sharePrefix.count))
            guard !rest.isEmpty else { return nil }
            let parts = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if let version = parts.first, isVersionDirectory(version) {
                let tail = parts.dropFirst().joined(separator: "/")
                guard !tail.isEmpty else { return nil }
                return "\(version)/data/\(tail)"
            }
            return "data/\(rest)"
        }

        let libPrefix = "usr/lib/encore-lite/"
        if rel.hasPrefix(libPrefix) {
            let rest = String(rel.dropFirst(libPrefix.count))
            guard !rest.isEmpty else { return nil }
            let parts = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if let version = parts.first, isVersionDirectory(version) {
                let tail = parts.dropFirst().joined(separator: "/")
                guard !tail.isEmpty else { return nil }
                return "\(version)/libraries/\(tail)"
            }
            return "libraries/\(rest)"
        }

        if rel.hasSuffix("EncoreUIKit16.dylib"), rel.contains("/DynamicLibraries/") {
            return "libraries/EncoreUIKit16.dylib"
        }

        return nil
    }

    static func materialize(from root: URL, to target: URL) throws {
        let fileManager = FileManager.default
        let rootPath = root.standardizedFileURL.path
        var visitedDirectories = Set<URL>()

        func walk(physical directory: URL, virtual virtualDirectory: URL) throws {
            let canonical = directory.resolvingSymlinksInPath().standardizedFileURL
            guard visitedDirectories.insert(canonical).inserted else { return }

            let entries = try fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
            )

            for entry in entries {
                let virtualChild = virtualDirectory.appendingPathComponent(entry.lastPathComponent)
                let resolved = entry.resolvingSymlinksInPath()

                // 安全闸：符号链接解析后的真实路径必须仍在当前解包根内，
                // 否则可能指向系统文件/包外目录，直接跳过，绝不复制进引擎包。
                guard SafePath.isWithin(rootPath, child: resolved.standardizedFileURL.path) else {
                    continue
                }

                let values = try? resolved.resourceValues(
                    forKeys: [.isDirectoryKey, .isRegularFileKey]
                )

                if values?.isDirectory == true {
                    try walk(physical: resolved, virtual: virtualChild)
                    continue
                }

                guard values?.isRegularFile == true else {
                    let relative = relativePath(of: virtualChild, fromRootPath: rootPath)
                    throw WhaleError("引擎包包含无法解析的符号链接或非普通文件：\(relative)")
                }

                let relative = relativePath(of: virtualChild, fromRootPath: rootPath)
                guard let mapped = mapMember(relative) else { continue }

                let destination = target.appendingPathComponent(mapped)
                try fileManager.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }

                // 复制解析后的真实文件，使目录/文件符号链接在最终 Engine Pack 中物化。
                try fileManager.copyItem(at: resolved, to: destination)

                let sourceAttributes = try? fileManager.attributesOfItem(atPath: resolved.path)
                let mode = (sourceAttributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
                let executable = (mode & 0o111) != 0 || mapped.hasSuffix(".dylib")
                try fileManager.setAttributes(
                    [.posixPermissions: executable ? 0o755 : 0o644],
                    ofItemAtPath: destination.path
                )
            }
        }

        try walk(physical: root, virtual: root)
    }

    private static func isVersionDirectory(_ value: String) -> Bool {
        value.range(
            of: versionPattern,
            options: .regularExpression
        ) != nil
    }

    private static func relativePath(of url: URL, fromRootPath rootPath: String) -> String {
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath) else { return path }
        return String(path.dropFirst(rootPath.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

enum EngineValidationReflection {
    struct Summary { let passed: Bool; let message: String }

    static func summary(_ result: Any) -> Summary {
        let mirror = Mirror(reflecting: result)
        var passed = true
        var errors: [String] = []
        var warnings: [String] = []
        for child in mirror.children {
            guard let label = child.label?.lowercased() else { continue }
            if label.contains("valid") || label.contains("passed") || label == "ok" || label == "success" {
                if let bool = child.value as? Bool { passed = bool }
            }
            if label.contains("error") {
                if let text = textValue(child.value) { errors.append(text) }
            }
            if label.contains("warning") {
                if let text = textValue(child.value) { warnings.append(text) }
            }
        }
        if errors.isEmpty && warnings.isEmpty {
            return Summary(passed: passed, message: passed ? "引擎完整性校验通过。" : "引擎校验未通过，请重新下载或导入官方 deb。")
        }
        return Summary(passed: passed && errors.isEmpty, message: (errors + warnings).joined(separator: "\n"))
    }

    private static func textValue(_ value: Any) -> String? {
        if let text = value as? String { return text }
        if let array = value as? [String] { return array.joined(separator: "\n") }
        if let array = value as? [Any] {
            return array.compactMap { item in
                if let s = item as? String { return s }
                let m = Mirror(reflecting: item)
                return m.children.compactMap { $0.value as? String }.first
            }.joined(separator: "\n")
        }
        return nil
    }
}

struct DebMember {
    let name: String
    let data: Data
}

enum DebArchive {
    static func readMembers(from url: URL) throws -> [DebMember] {
        let data = try Data(contentsOf: url)
        guard data.prefix(8) == Data("!<arch>\n".utf8) else {
            throw WhaleError("不是合法的 ar/deb 文件。")
        }
        var offset = 8
        var members: [DebMember] = []
        while offset + 60 <= data.count {
            let header = data.subdata(in: offset..<offset + 60)
            guard let nameRaw = String(data: header.subdata(in: 0..<16), encoding: .ascii) else { break }
            let name = nameRaw.trimmingCharacters(in: CharacterSet(charactersIn: " \n/"))
            guard let sizeRaw = String(data: header.subdata(in: 48..<58), encoding: .ascii),
                  let size = Int(sizeRaw.trimmingCharacters(in: .whitespaces)) else { break }
            let dataStart = offset + 60
            let dataEnd = dataStart + size
            guard dataEnd <= data.count else { break }
            let memberData = data.subdata(in: dataStart..<dataEnd)
            members.append(DebMember(name: name, data: memberData))
            offset = dataEnd + (size % 2)
        }
        return members
    }
}

enum TarArchive {
    /// 安全解包：条目名/链接目标词法校验、拒绝 hardlink/设备/FIFO、大小与解压总量上限、
    /// 两阶段创建符号链接（父目录不得为链接），杜绝路径穿越与 symlink pivot。
    /// 可测的纯逻辑与落盘实现位于 SafetyPolicyExtra.swift 的 SafeTarExtractor。
    static func extract(_ data: Data, to destination: URL) throws {
        do {
            try SafeTarExtractor.extract(data, to: destination)
        } catch let error as SafeTarError {
            throw WhaleError(error.localizedDescription)
        }
    }
}

enum GZipDecompressor {
    static func decompress(_ data: Data) throws -> Data {
        // 运行时优先使用系统 zlib；若链接器未包含 -lz，这里给出明确错误而不是伪造解压结果。
        var outLen = 0
        guard let compressed = data.withUnsafeBytes({ $0.baseAddress }),
              let output = WCZlibInflate(compressed, data.count, &outLen) else {
            throw WhaleError("gzip 解压失败；请确认 Build 已链接 zlib（-lz）。")
        }
        defer { free(output) }
        return Data(bytes: output, count: outLen)
    }
}

struct OfficialEnginePackage: Equatable {
    let url: URL
    let sha256: String
    let size: Int64?
    let filename: String
    let version: String
}

struct PackageIndexEntry: Equatable {
    let package: String
    let version: String
    let architecture: String
    let filename: String
    let sha256: String
    let size: Int64?
}

enum EnginePackageSecurity {
    static let officialBaseURL = URL(string: "https://repo.px86.dev/")!
    static let officialPackagesURL = URL(string: "https://repo.px86.dev/Packages")!
    private static let sha256Pattern = "^[0-9a-f]{64}$"

    static func parsePackages(_ text: String) throws -> [PackageIndexEntry] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let stanzas = normalized.components(separatedBy: "\n\n")
        var entries: [PackageIndexEntry] = []

        for stanza in stanzas where !stanza.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let fields = parseRFC822(stanza)
            guard let package = fields["Package"], !package.isEmpty,
                  let version = fields["Version"], !version.isEmpty,
                  let architecture = fields["Architecture"], !architecture.isEmpty,
                  let filename = fields["Filename"], !filename.isEmpty else {
                continue
            }
            guard let sha256 = fields["SHA256"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !sha256.isEmpty else {
                throw WhaleError("Packages 索引中的 \(package) \(version) 缺少 SHA256 字段，已拒绝下载。")
            }
            let normalizedSHA = try normalizedSHA256(sha256)
            let size = fields["Size"].flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
            entries.append(PackageIndexEntry(
                package: package,
                version: version,
                architecture: architecture,
                filename: filename,
                sha256: normalizedSHA,
                size: size
            ))
        }
        guard !entries.isEmpty else {
            throw WhaleError("Packages 索引中没有可解析的软件包段落。")
        }
        return entries
    }

    static func parseRFC822(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var currentKey: String?
        var currentValue = ""
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                currentValue += line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                if let key = currentKey { result[key] = currentValue }
                currentKey = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                currentValue = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        if let key = currentKey { result[key] = currentValue }
        return result
    }

    static func normalizedSHA256(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard value.range(of: sha256Pattern, options: .regularExpression) != nil else {
            throw WhaleError("SHA-256 不是有效的 64 位十六进制字符串。")
        }
        return value
    }

    static func sha256Matches(actual: String, expected: String) -> Bool {
        let actual = actual.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let expected = expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard actual.count == 64, expected.count == 64 else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(actual.utf8, expected.utf8) {
            difference |= a ^ b
        }
        return difference == 0
    }

    static func secureDownloadURL(
        filename: String,
        base: URL = officialBaseURL,
        allowedHost: String = "repo.px86.dev"
    ) throws -> URL {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw WhaleError("Packages 中的 Filename 为空。")
        }

        if let absolute = URL(string: trimmed), absolute.scheme != nil {
            guard absolute.scheme?.lowercased() == "https",
                  let host = absolute.host?.lowercased(),
                  !host.isEmpty,
                  host == allowedHost else {
                throw WhaleError("拒绝非 HTTPS 或非官方主机的下载地址：\(trimmed)")
            }
            return absolute
        }

        guard let resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL else {
            throw WhaleError("无法安全解析 Packages 中的 Filename：\(trimmed)")
        }
        guard resolved.scheme?.lowercased() == "https",
              resolved.host?.lowercased() == allowedHost,
              !resolved.path.isEmpty else {
            throw WhaleError("拒绝非 HTTPS 或非官方主机的下载地址：\(trimmed)")
        }

        let basePath = base.path.hasSuffix("/") ? base.path : base.path + "/"
        let standardizedPath = resolved.standardizedFileURL.path
        guard standardizedPath == String(basePath.dropLast()) || standardizedPath.hasPrefix(basePath) else {
            throw WhaleError("Packages 中的相对路径越出官方源目录：\(trimmed)")
        }
        return resolved
    }

    static func verifyFile(at url: URL, expectedSHA256: String, expectedSize: Int64? = nil) throws {
        let expected = try normalizedSHA256(expectedSHA256)
        if let expectedSize {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            if let actualSize = attributes[.size] as? NSNumber, actualSize.int64Value != expectedSize {
                try? FileManager.default.removeItem(at: url)
                throw WhaleError("下载文件大小与 Packages 的 Size 字段不一致，已删除。")
            }
        }
        let actual: String
        do {
            actual = try PureSHA256.hexOfFile(at: url.path)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw WhaleError("无法计算下载文件 SHA-256：\(error.localizedDescription)")
        }
        guard sha256Matches(actual: actual, expected: expected) else {
            try? FileManager.default.removeItem(at: url)
            throw WhaleError("SHA-256 校验失败，损坏或被篡改的 deb 已删除。")
        }
    }
}
