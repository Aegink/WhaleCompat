import Foundation

public struct ArchiveRule: Codable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var detail: String
    public var recommendedMode: ConversionMode
    public var confidence: Double
    public var featureFlags: [String]
    public var bundleIdContains: [String]
    public var minOSAtLeast: String?

    public init(
        id: String,
        title: String,
        detail: String,
        recommendedMode: ConversionMode,
        confidence: Double,
        featureFlags: [String] = [],
        bundleIdContains: [String] = [],
        minOSAtLeast: String? = nil
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.recommendedMode = recommendedMode
        self.confidence = confidence
        self.featureFlags = featureFlags
        self.bundleIdContains = bundleIdContains
        self.minOSAtLeast = minOSAtLeast
    }
}

public struct ArchiveOutcome: Codable, Equatable, Identifiable {
    public var id: String
    public var bundleId: String
    public var versionKey: String
    public var mode: String
    public var pluginSHA256s: [String]
    public var success: Bool
    public var note: String
    public var recordedAt: Date

    public init(
        id: String = UUID().uuidString,
        bundleId: String,
        versionKey: String,
        mode: String,
        pluginSHA256s: [String],
        success: Bool,
        note: String = "",
        recordedAt: Date = Date()
    ) {
        self.id = id
        self.bundleId = bundleId
        self.versionKey = versionKey
        self.mode = mode
        self.pluginSHA256s = pluginSHA256s
        self.success = success
        self.note = note
        self.recordedAt = recordedAt
    }
}

public struct ArchiveProfile: Codable, Equatable {
    public var bundleId: String
    public var minOS: String?
    public var successCount: Int
    public var failureCount: Int
    public var successRate: Double
    public var recommendedMode: String?
    public var recommendedPluginSHA256s: [String]
    public var matchedRuleIDs: [String]
    public var note: String

    public init(
        bundleId: String,
        minOS: String? = nil,
        successCount: Int = 0,
        failureCount: Int = 0,
        successRate: Double = 0,
        recommendedMode: String? = nil,
        recommendedPluginSHA256s: [String] = [],
        matchedRuleIDs: [String] = [],
        note: String = ""
    ) {
        self.bundleId = bundleId
        self.minOS = minOS
        self.successCount = successCount
        self.failureCount = failureCount
        self.successRate = successRate
        self.recommendedMode = recommendedMode
        self.recommendedPluginSHA256s = recommendedPluginSHA256s
        self.matchedRuleIDs = matchedRuleIDs
        self.note = note
    }

    public var hasSuccessfulRecipe: Bool { successCount > 0 && recommendedMode != nil }
}

/// 本地兼容档案。通用规则只描述公开可见的特征组合，不包含任何专有文件、链接或盗版资源。
public final class CompatibilityArchive {
    public let directory: URL
    public let fileURL: URL
    public let genericRules: [ArchiveRule]

    private var outcomesByBundle: [String: [ArchiveOutcome]]
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directory: URL) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent("local_archive.json")
        self.genericRules = CompatibilityArchive.builtInRules()
        self.outcomesByBundle = [:]

        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        load()
    }

    public static func defaultDirectory() -> URL? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return base?.appendingPathComponent("WhaleCompat/Archive", isDirectory: true)
    }

    public static func builtInRules() -> [ArchiveRule] {
        [
            ArchiveRule(
                id: "observation-synchronization-high-os",
                title: "Observation/Synchronization 新框架缺口",
                detail: "App 依赖 Observation 或 Synchronization，而宿主版本较低；仅改 minOS 不能补齐系统框架，优先 Encore 或混合兼容方案。",
                recommendedMode: .hybrid,
                confidence: 0.78,
                featureFlags: ["observation", "synchronization"]
            ),
            ArchiveRule(
                id: "appintents-swiftui-high-os",
                title: "AppIntents/SwiftUI 新运行时风险",
                detail: "App 使用 AppIntents 或新版 SwiftUI 能力，低版本宿主可能在启动或界面阶段缺少运行时符号；建议 Encore 兜底并按需加入用户兼容垫片。",
                recommendedMode: .hybrid,
                confidence: 0.72,
                featureFlags: ["appIntents", "swiftui"]
            ),
            ArchiveRule(
                id: "eventkit-hover-version-check",
                title: "EventKit/HoverStyle 版本自检",
                detail: "特征组合常见于依赖系统版本分支的界面或提醒能力；轻量直注加版本模拟通常比全量 Encore 更稳，但不能替代真实系统框架。",
                recommendedMode: .directInject,
                confidence: 0.66,
                featureFlags: ["eventKit", "hoverStyle"]
            ),
            ArchiveRule(
                id: "liquid-glass-high-minos",
                title: "新视觉 API 与高部署版本",
                detail: "liquidGlass 等新界面能力伴随较高部署版本；版本欺骗只能通过自检，真实缺失框架仍需 Encore/混合方案。",
                recommendedMode: .hybrid,
                confidence: 0.58,
                featureFlags: ["liquidGlass"],
                minOSAtLeast: "26.0"
            ),
            ArchiveRule(
                id: "known-hatch-family",
                title: "已知版本检测家族经验",
                detail: "公开特征显示该家族会在启动阶段查询系统版本；优先保守模拟版本并避免同时注入多个版本 Hook。",
                recommendedMode: .directInject,
                confidence: 0.62,
                bundleIdContains: ["com.facebook.hatch"]
            )
        ]
    }

    @discardableResult
    public func recordOutcome(
        bundleId: String,
        versionKey: String,
        mode: String,
        pluginSHA256s: [String],
        success: Bool,
        note: String = ""
    ) -> ArchiveOutcome {
        lock.lock()
        defer { lock.unlock() }

        let outcome = ArchiveOutcome(
            bundleId: bundleId,
            versionKey: versionKey,
            mode: mode,
            pluginSHA256s: pluginSHA256s.sorted(),
            success: success,
            note: note
        )
        var list = outcomesByBundle[bundleId] ?? []
        list.append(outcome)
        outcomesByBundle[bundleId] = list
        persistLocked()
        return outcome
    }

    public func outcomes(forBundleId bundleId: String) -> [ArchiveOutcome] {
        lock.lock()
        defer { lock.unlock() }
        return outcomesByBundle[bundleId] ?? []
    }

    public func profile(forBundleId bundleId: String, minOS: String? = nil) -> ArchiveProfile {
        lock.lock()
        defer { lock.unlock() }

        var list = outcomesByBundle[bundleId] ?? []
        if let minOS, !minOS.isEmpty {
            list = list.filter { $0.versionKey == minOS || $0.versionKey.hasPrefix(minOS + ".") }
        }

        let successes = list.filter { $0.success }
        let failures = list.count - successes.count
        let rate = list.isEmpty ? 0 : Double(successes.count) / Double(list.count)

        var modeCounts: [String: Int] = [:]
        var hashCounts: [[String]: Int] = [:]
        for item in successes {
            modeCounts[item.mode, default: 0] += 1
            let hashes = item.pluginSHA256s.sorted()
            hashCounts[hashes, default: 0] += 1
        }

        let recommendedMode = modeCounts.max(by: { $0.value < $1.value })?.key
        let recommendedHashes = hashCounts.max(by: { $0.value < $1.value })?.key ?? []
        let matched = matchedRules(forBundleId: bundleId, featureFlags: [:], minOS: minOS).map { $0.id }

        let note: String
        if successes.isEmpty && !list.isEmpty {
            note = "本机已有失败记录，建议优先尝试回退链中的替代模式或移除第三方插件。"
        } else if !successes.isEmpty {
            note = "本机存在成功配方，可提升推荐置信度；仍需核对当前 IPA 的哈希与插件哈希是否一致。"
        } else {
            note = "暂无本机实测记录，使用通用规则与保守默认值。"
        }

        return ArchiveProfile(
            bundleId: bundleId,
            minOS: minOS,
            successCount: successes.count,
            failureCount: failures,
            successRate: rate,
            recommendedMode: recommendedMode,
            recommendedPluginSHA256s: recommendedHashes,
            matchedRuleIDs: matched,
            note: note
        )
    }

    public func successfulRecipe(
        bundleId: String,
        mode: ConversionMode,
        pluginSHA256s: [String]
    ) -> ArchiveOutcome? {
        lock.lock()
        defer { lock.unlock() }
        let wanted = Set(pluginSHA256s.map { $0.lowercased() })
        return (outcomesByBundle[bundleId] ?? [])
            .filter { $0.success && $0.mode == mode.rawValue }
            .filter { Set($0.pluginSHA256s.map { $0.lowercased() }) == wanted }
            .max(by: { $0.recordedAt < $1.recordedAt })
    }

    public func matchedRules(
        forBundleId bundleId: String,
        featureFlags: [String: Bool],
        minOS: String?
    ) -> [ArchiveRule] {
        genericRules.filter { rule in
            let bundleMatch = rule.bundleIdContains.isEmpty ||
                rule.bundleIdContains.contains { bundleId.localizedCaseInsensitiveContains($0) }
            let featureMatch = rule.featureFlags.isEmpty ||
                rule.featureFlags.allSatisfy { featureFlags[$0] == true }
            let versionMatch: Bool
            if let threshold = rule.minOSAtLeast, let minOS, !minOS.isEmpty {
                versionMatch = VersionComparator.isAtLeast(minOS, threshold)
            } else {
                versionMatch = true
            }
            return bundleMatch && featureMatch && versionMatch
        }
    }

    public func allOutcomes() -> [ArchiveOutcome] {
        lock.lock()
        defer { lock.unlock() }
        return outcomesByBundle.values.flatMap { $0 }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoded = try decoder.decode([String: [ArchiveOutcome]].self, from: data)
            outcomesByBundle = decoded
        } catch {
            let backup = directory.appendingPathComponent(
                "local_archive.corrupt-\(Int(Date().timeIntervalSince1970)).json"
            )
            try? FileManager.default.moveItem(at: fileURL, to: backup)
            outcomesByBundle = [:]
        }
    }

    private func persistLocked() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encoder.encode(outcomesByBundle)
            try AtomicFileWriter.write(data, to: fileURL)
        } catch {
            // 档案写入失败不应阻断转换；内存中的本次结果仍可由上层重试。
            NSLog("WhaleCompat archive persist failed: \(error)")
        }
    }
}

/// 同目录临时文件 + 原子替换；Linux 下 replaceItemAt 不可用时先删除目标再 move。
public enum AtomicFileWriter {
    public static func write(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let temp = dir.appendingPathComponent(".tmp-\(UUID().uuidString)-\(url.lastPathComponent)")
        try data.write(to: temp, options: [])
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: url.path) {
                try fm.removeItem(at: url)
            }
            try fm.moveItem(at: temp, to: url)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }
}
