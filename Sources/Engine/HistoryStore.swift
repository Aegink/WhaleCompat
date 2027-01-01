import Foundation

public struct HistoryEntry: Codable, Identifiable, Equatable {
    public var id: String
    public var bundleId: String
    public var name: String
    public var inputSHA256: String
    public var outputSHA256: String
    public var mode: String
    public var engineId: String
    public var pluginSHA256s: [String]
    /// 兼容旧字段：历史中保存的计划 JSON（可能是完整 CompatibilityPlan，也可能是核心执行参数）。
    public var planJSON: String?
    /// 完整 CompatibilityPlan 编码，包含推荐理由、回退链等，便于一键复现。
    public var planDataJSON: String?
    /// 仅 §3.2 执行参数 JSON，便于直接交给 C++ 转换流水线。
    public var corePlanJSON: String?
    public var startedAt: Date
    public var durationSec: Double
    public var status: String
    public var installExitCode: Int?
    public var outputIPAPath: String
    public var logFilePath: String
    public var note: String

    public init(
        id: String = UUID().uuidString,
        bundleId: String,
        name: String = "",
        inputSHA256: String = "",
        outputSHA256: String = "",
        mode: String = "",
        engineId: String = "",
        pluginSHA256s: [String] = [],
        planJSON: String? = nil,
        planDataJSON: String? = nil,
        corePlanJSON: String? = nil,
        startedAt: Date = Date(),
        durationSec: Double = 0,
        status: String = "unknown",
        installExitCode: Int? = nil,
        outputIPAPath: String = "",
        logFilePath: String = "",
        note: String = ""
    ) {
        self.id = id
        self.bundleId = bundleId
        self.name = name
        self.inputSHA256 = inputSHA256
        self.outputSHA256 = outputSHA256
        self.mode = mode
        self.engineId = engineId
        self.pluginSHA256s = pluginSHA256s
        self.planJSON = planJSON
        self.planDataJSON = planDataJSON
        self.corePlanJSON = corePlanJSON
        self.startedAt = startedAt
        self.durationSec = durationSec
        self.status = status
        self.installExitCode = installExitCode
        self.outputIPAPath = outputIPAPath
        self.logFilePath = logFilePath
        self.note = note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        bundleId = try c.decodeIfPresent(String.self, forKey: .bundleId) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        inputSHA256 = try c.decodeIfPresent(String.self, forKey: .inputSHA256) ?? ""
        outputSHA256 = try c.decodeIfPresent(String.self, forKey: .outputSHA256) ?? ""
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? ""
        engineId = try c.decodeIfPresent(String.self, forKey: .engineId) ?? ""
        pluginSHA256s = try c.decodeIfPresent([String].self, forKey: .pluginSHA256s) ?? []
        planJSON = try c.decodeIfPresent(String.self, forKey: .planJSON)
        planDataJSON = try c.decodeIfPresent(String.self, forKey: .planDataJSON)
        corePlanJSON = try c.decodeIfPresent(String.self, forKey: .corePlanJSON)
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date()
        durationSec = try c.decodeIfPresent(Double.self, forKey: .durationSec) ?? 0
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "unknown"
        installExitCode = try c.decodeIfPresent(Int.self, forKey: .installExitCode)
        outputIPAPath = try c.decodeIfPresent(String.self, forKey: .outputIPAPath) ?? ""
        logFilePath = try c.decodeIfPresent(String.self, forKey: .logFilePath) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }

    private enum CodingKeys: String, CodingKey {
        case id, bundleId, name, inputSHA256, outputSHA256, mode, engineId
        case pluginSHA256s, planJSON, planDataJSON, corePlanJSON, startedAt
        case durationSec, status, installExitCode, outputIPAPath, logFilePath, note
    }
}

public final class HistoryStore {
    public let fileURL: URL
    private var entries: [HistoryEntry]
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(fileURL: URL) {
        self.fileURL = fileURL
        self.entries = []
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        load()
    }

    @discardableResult
    public func load() -> [HistoryEntry] {
        lock.lock()
        defer { lock.unlock() }

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            entries = []
            return []
        }

        do {
            let data = try Data(contentsOf: fileURL)
            entries = try decoder.decode([HistoryEntry].self, from: data)
            return entries
        } catch {
            let backup = fileURL.deletingLastPathComponent()
                .appendingPathComponent("history.corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.moveItem(at: fileURL, to: backup)
            entries = []
            return []
        }
    }

    public func upsert(_ entry: HistoryEntry) {
        lock.lock()
        defer { lock.unlock() }
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = entry
        } else {
            entries.insert(entry, at: 0)
        }
        persistLocked()
    }

    public func delete(id: String) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { $0.id == id }
        persistLocked()
    }

    public func entries(filterBundleId bundleId: String? = nil, status: String? = nil) -> [HistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries.filter { item in
            let bundleOK = bundleId == nil || bundleId?.isEmpty == true || item.bundleId == bundleId
            let statusOK = status == nil || status?.isEmpty == true ||
                item.status.uppercased() == status?.uppercased()
            return bundleOK && statusOK
        }
    }

    public func allEntries() -> [HistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    public func lastSuccessfulEntry(forBundleId bundleId: String) -> HistoryEntry? {
        entries(filterBundleId: bundleId, status: "SUCCEEDED")
            .sorted { $0.startedAt > $1.startedAt }
            .first
    }

    public func lastSuccessfulPlan(forBundleId bundleId: String) -> CompatibilityPlan? {
        let successful = entries(filterBundleId: bundleId, status: "SUCCEEDED")
            .sorted { $0.startedAt > $1.startedAt }

        for entry in successful {
            if let json = entry.planDataJSON,
               let data = json.data(using: .utf8),
               let plan = try? JSONDecoder().decode(CompatibilityPlan.self, from: data) {
                return plan
            }
            if let json = entry.planJSON,
               let data = json.data(using: .utf8),
               let plan = try? JSONDecoder().decode(CompatibilityPlan.self, from: data) {
                return plan
            }
            // 兼容只保存 §3.2 核心 JSON 的旧记录：核心字段可被 CompatibilityPlan 自定义解码器接受。
            if let json = entry.corePlanJSON,
               let data = json.data(using: .utf8),
               let plan = try? JSONDecoder().decode(CompatibilityPlan.self, from: data) {
                return plan
            }
        }
        return nil
    }

    private func persistLocked() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try encoder.encode(entries)
            try AtomicFileWriter.write(data, to: fileURL)
        } catch {
            // 索引写入失败不影响当前转换；下次启动可从损坏备份恢复。
            NSLog("WhaleCompat history persist failed: \(error)")
        }
    }
}
