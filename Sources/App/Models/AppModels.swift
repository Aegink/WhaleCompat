import Foundation
import Combine
import SwiftUI

enum WorkspaceStatus: String, Codable, CaseIterable {
    case imported = "已导入"
    case probing = "体检中"
    case draft = "草稿就绪"
    case planReady = "推荐已生成"
    case converting = "转换中"
    case installReady = "待安装"
    case installed = "已安装"
    case available = "已验证可用"
    case failed = "需要处理"
    case interrupted = "上次中断"

    var color: Color {
        switch self {
        case .available, .installed: return .whaleGood
        case .failed, .interrupted: return .whaleRisk
        case .converting, .installReady: return .whalePrimary
        default: return .whaleWarn
        }
    }
}

struct WorkspaceItem: Identifiable, Codable {
    var id: String
    var bundleId: String
    var displayName: String
    var originalIPAPath: String
    var originalSHA256: String
    var baseVersion: String
    var baseBuild: String
    var baseMinOS: String
    var probeData: Data?
    var pendingPlan: CompatibilityPlan?
    var manualOverrideNote: String
    var selectedPluginIDs: [String]
    var pluginOrder: [String]
    var weakPluginIDs: [String]
    var targetsByPlugin: [String: [String]]
    var targetMinOS: String?
    var modifyMachOMinOS: Bool?
    var allowExperimentalHighMinOS: Bool?
    var bundleIdMode: String
    var siblingBundleId: String
    var unknownExtensionPolicy: String
    var stripGetTaskAllow: Bool
    var stripPlatformApplication: Bool
    var stripRunUnsignedCode: Bool
    var stripRestrictedIOS15: Bool
    var status: WorkspaceStatus
    var createdAt: Date
    var updatedAt: Date
    var lastGoodOutputIPAPath: String?
    var baselineBackupIPAPath: String?
    var lastOutputIPAPath: String?
    var lastError: String?
    var lastInstallMessage: String?
    var lastInstallExitCode: Int32?

    init(
        id: String = UUID().uuidString,
        bundleId: String,
        displayName: String,
        originalIPAPath: String,
        originalSHA256: String,
        baseVersion: String = "",
        baseBuild: String = "",
        baseMinOS: String = "",
        probeData: Data? = nil,
        pendingPlan: CompatibilityPlan? = nil,
        manualOverrideNote: String = "",
        selectedPluginIDs: [String] = [],
        pluginOrder: [String] = [],
        weakPluginIDs: [String] = [],
        targetsByPlugin: [String: [String]] = [:],
        targetMinOS: String? = nil,
        modifyMachOMinOS: Bool? = nil,
        allowExperimentalHighMinOS: Bool? = nil,
        bundleIdMode: String = "keep",
        siblingBundleId: String = "",
        unknownExtensionPolicy: String = "remove",
        stripGetTaskAllow: Bool = true,
        stripPlatformApplication: Bool = true,
        stripRunUnsignedCode: Bool = true,
        stripRestrictedIOS15: Bool = true,
        status: WorkspaceStatus = .imported,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastGoodOutputIPAPath: String? = nil,
        baselineBackupIPAPath: String? = nil,
        lastOutputIPAPath: String? = nil,
        lastError: String? = nil,
        lastInstallMessage: String? = nil,
        lastInstallExitCode: Int32? = nil
    ) {
        self.id = id
        self.bundleId = bundleId
        self.displayName = displayName
        self.originalIPAPath = originalIPAPath
        self.originalSHA256 = originalSHA256
        self.baseVersion = baseVersion
        self.baseBuild = baseBuild
        self.baseMinOS = baseMinOS
        self.probeData = probeData
        self.pendingPlan = pendingPlan
        self.manualOverrideNote = manualOverrideNote
        self.selectedPluginIDs = selectedPluginIDs
        self.pluginOrder = pluginOrder
        self.weakPluginIDs = weakPluginIDs
        self.targetsByPlugin = targetsByPlugin
        self.targetMinOS = targetMinOS
        self.modifyMachOMinOS = modifyMachOMinOS
        self.allowExperimentalHighMinOS = allowExperimentalHighMinOS
        self.bundleIdMode = bundleIdMode
        self.siblingBundleId = siblingBundleId
        self.unknownExtensionPolicy = unknownExtensionPolicy
        self.stripGetTaskAllow = stripGetTaskAllow
        self.stripPlatformApplication = stripPlatformApplication
        self.stripRunUnsignedCode = stripRunUnsignedCode
        self.stripRestrictedIOS15 = stripRestrictedIOS15
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastGoodOutputIPAPath = lastGoodOutputIPAPath
        self.baselineBackupIPAPath = baselineBackupIPAPath
        self.lastOutputIPAPath = lastOutputIPAPath
        self.lastError = lastError
        self.lastInstallMessage = lastInstallMessage
        self.lastInstallExitCode = lastInstallExitCode
    }

    var probe: IPAProbeReport? {
        guard let probeData else { return nil }
        return try? JSONCodec.decode(IPAProbeReport.self, from: probeData)
    }

    var displayVersion: String {
        baseVersion.isEmpty ? "版本未知" : "v\(baseVersion)\(baseBuild.isEmpty ? "" : " (\(baseBuild))")"
    }

    var targetDescription: String {
        if let targetMinOS, !targetMinOS.isEmpty { return "iOS \(baseMinOS) → \(targetMinOS)" }
        return "原 minOS \(baseMinOS.isEmpty ? "未知" : baseMinOS)"
    }

    var modeTitle: String {
        pendingPlan.map { WhaleModeUI.title($0.mode) } ?? "待推荐"
    }

    var isEncrypted: Bool {
        probe?.cryptidCount ?? 0 > 0
    }

    var estimatedDiskBytes: Int64 {
        pendingPlan?.estimatedDiskBytes ?? 0
    }
}

final class TaskViewModel: Identifiable, ObservableObject {
    let id: String
    let workspaceId: String
    @Published var state: String
    @Published var phase: String
    @Published var progressPercent: Double
    @Published var currentStage: String
    @Published var logs: [String]
    @Published var resultIPAPath: String?
    @Published var resultSummary: String
    @Published var errorMessage: String?
    @Published var installMessage: String?
    @Published var installExitCode: Int32?
    @Published var isRunning: Bool
    @Published var canCancel: Bool
    @Published var canInstall: Bool
    @Published var canRollback: Bool
    @Published var startedAt: Date
    @Published var finishedAt: Date?
    @Published var fallbackAttempts: [String]
    @Published var planJSON: String?
    var activePlan: CompatibilityPlan?
    @Published var inputIPAPath: String = ""
    @Published var inputSHA256: String?
    @Published var outputSHA256: String?

    init(workspaceId: String, state: String = "IDLE", phase: String = "准备中") {
        self.id = UUID().uuidString
        self.workspaceId = workspaceId
        self.state = state
        self.phase = phase
        self.progressPercent = 0
        self.currentStage = phase
        self.logs = []
        self.resultSummary = ""
        self.isRunning = false
        self.canCancel = false
        self.canInstall = false
        self.canRollback = false
        self.startedAt = Date()
        self.fallbackAttempts = []
    }

    var duration: TimeInterval {
        (finishedAt ?? Date()).timeIntervalSince(startedAt)
    }

    func appendLog(_ line: String) {
        let timestamp = Formatters.shortDate.string(from: Date())
        let formatted = "[\(timestamp)] \(line)"
        if logs.count >= 1000 {
            logs.removeFirst(logs.count - 999)
        }
        logs.append(formatted)
    }

    func appendFallback(_ title: String) {
        fallbackAttempts.append(title)
        appendLog("已记录自动回退尝试：\(title)")
    }
}

struct PresetItem: Codable, Identifiable {
    var id: String
    var name: String
    var note: String
    var createdAt: Date
    var updatedAt: Date
    var pluginIDs: [String]
    var order: [String]
    var weakIDs: [String]
    var targets: [String: [String]]
    var mode: String
    var targetMinOS: String?
    var bundleIdMode: String
    var siblingBundleId: String
    var extensionPolicy: String
    var simConfig: [String: [String: String]]

    init(
        id: String = UUID().uuidString,
        name: String,
        note: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        pluginIDs: [String] = [],
        order: [String] = [],
        weakIDs: [String] = [],
        targets: [String: [String]] = [:],
        mode: String = "hybrid",
        targetMinOS: String? = nil,
        bundleIdMode: String = "keep",
        siblingBundleId: String = "",
        extensionPolicy: String = "remove",
        simConfig: [String: [String: String]] = [:]
    ) {
        self.id = id
        self.name = name
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.pluginIDs = pluginIDs
        self.order = order
        self.weakIDs = weakIDs
        self.targets = targets
        self.mode = mode
        self.targetMinOS = targetMinOS
        self.bundleIdMode = bundleIdMode
        self.siblingBundleId = siblingBundleId
        self.extensionPolicy = extensionPolicy
        self.simConfig = simConfig
    }
}

struct EnginePackInfo: Identifiable, Codable, Equatable {
    var id: String
    var engineId: String
    var version: String
    var upstreamCommit: String
    var debVersion: String
    var arch: String
    var helperApiMin: Int
    var helperApiMax: Int
    var path: String
    var source: String
    var isBuiltin: Bool
    var fileCount: Int
    var totalBytes: Int64
    var shaOK: Bool?
    var installedAt: Date
    var downloadURL: String?
    var expectedSHA256: String?

    var displayTitle: String {
        "Encore-Lite \(version)"
    }

    var helperText: String {
        "helper API \(helperApiMin)–\(helperApiMax)"
    }
}

struct PluginConflict: Identifiable {
    let id = UUID().uuidString
    let pluginA: String
    let pluginB: String
    let method: String
    let explanation: String
}

struct CrashRepairAction: Identifiable {
    let id = UUID().uuidString
    let title: String
    let detail: String
    let action: String
}
