import Foundation

// MARK: - Probe report

public struct MachOMinOSInfo: Codable, Equatable {
    public var path: String
    public var minOS: String
    public var sdk: String
    public var archs: [String]

    public init(path: String = "", minOS: String = "", sdk: String = "", archs: [String] = []) {
        self.path = path
        self.minOS = minOS
        self.sdk = sdk
        self.archs = archs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        minOS = try c.decodeIfPresent(String.self, forKey: .minOS) ?? ""
        sdk = try c.decodeIfPresent(String.self, forKey: .sdk) ?? ""
        archs = try c.decodeIfPresent([String].self, forKey: .archs) ?? []
    }

    private enum CodingKeys: String, CodingKey { case path, minOS, sdk, archs }
}

public struct ProbeExtension: Codable, Equatable {
    public var path: String
    public var bundleId: String
    public var kind: String
    public var minOS: String
    public var pointIdentifier: String

    public init(path: String = "", bundleId: String = "", kind: String = "", minOS: String = "", pointIdentifier: String = "") {
        self.path = path
        self.bundleId = bundleId
        self.kind = kind
        self.minOS = minOS
        self.pointIdentifier = pointIdentifier
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        bundleId = try c.decodeIfPresent(String.self, forKey: .bundleId) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        minOS = try c.decodeIfPresent(String.self, forKey: .minOS) ?? ""
        pointIdentifier = try c.decodeIfPresent(String.self, forKey: .pointIdentifier) ?? ""
    }

    private enum CodingKeys: String, CodingKey {
        case path, bundleId, kind, minOS, pointIdentifier
    }
}

/// 与 INTERFACES.md §3.1 对齐。所有可选/可能缺失字段均在自定义解码中给默认值。
public struct IPAProbeReport: Codable, Equatable {
    public var ok: Bool
    public var ipaPath: String
    public var sizeBytes: Int64
    public var sha256: String
    public var bundleId: String
    public var executable: String
    public var displayName: String
    public var version: String
    public var build: String
    public var minOSPlist: String
    public var minOSMachOMax: String
    public var sdkVersion: String
    public var machOMinOSList: [MachOMinOSInfo]
    public var cryptidCount: Int
    public var encryptedFiles: [String]
    public var archs: [String]
    public var isAppleApp: Bool
    public var alreadyConverted: Bool
    public var loadCommandFreeSpaceMain: Int
    public var mainDependencies: [String]
    public var extensions: [ProbeExtension]
    public var embeddedFrameworks: [String]
    public var featureFlags: [String: Bool]
    public var highRiskSymbols: [String]
    public var rpathMain: [String]

    public init(
        ok: Bool = true,
        ipaPath: String = "",
        sizeBytes: Int64 = 0,
        sha256: String = "",
        bundleId: String = "",
        executable: String = "",
        displayName: String = "",
        version: String = "",
        build: String = "",
        minOSPlist: String = "",
        minOSMachOMax: String = "",
        sdkVersion: String = "",
        machOMinOSList: [MachOMinOSInfo] = [],
        cryptidCount: Int = 0,
        encryptedFiles: [String] = [],
        archs: [String] = [],
        isAppleApp: Bool = false,
        alreadyConverted: Bool = false,
        loadCommandFreeSpaceMain: Int = 0,
        mainDependencies: [String] = [],
        extensions: [ProbeExtension] = [],
        embeddedFrameworks: [String] = [],
        featureFlags: [String: Bool] = [:],
        highRiskSymbols: [String] = [],
        rpathMain: [String] = []
    ) {
        self.ok = ok
        self.ipaPath = ipaPath
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.bundleId = bundleId
        self.executable = executable
        self.displayName = displayName
        self.version = version
        self.build = build
        self.minOSPlist = minOSPlist
        self.minOSMachOMax = minOSMachOMax
        self.sdkVersion = sdkVersion
        self.machOMinOSList = machOMinOSList
        self.cryptidCount = cryptidCount
        self.encryptedFiles = encryptedFiles
        self.archs = archs
        self.isAppleApp = isAppleApp
        self.alreadyConverted = alreadyConverted
        self.loadCommandFreeSpaceMain = loadCommandFreeSpaceMain
        self.mainDependencies = mainDependencies
        self.extensions = extensions
        self.embeddedFrameworks = embeddedFrameworks
        self.featureFlags = featureFlags
        self.highRiskSymbols = highRiskSymbols
        self.rpathMain = rpathMain
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        ipaPath = try c.decodeIfPresent(String.self, forKey: .ipaPath) ?? ""
        sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        bundleId = try c.decodeIfPresent(String.self, forKey: .bundleId) ?? ""
        executable = try c.decodeIfPresent(String.self, forKey: .executable) ?? ""
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        build = try c.decodeIfPresent(String.self, forKey: .build) ?? ""
        minOSPlist = try c.decodeIfPresent(String.self, forKey: .minOSPlist) ?? ""
        minOSMachOMax = try c.decodeIfPresent(String.self, forKey: .minOSMachOMax) ?? ""
        sdkVersion = try c.decodeIfPresent(String.self, forKey: .sdkVersion) ?? ""
        machOMinOSList = try c.decodeIfPresent([MachOMinOSInfo].self, forKey: .machOMinOSList) ?? []
        cryptidCount = try c.decodeIfPresent(Int.self, forKey: .cryptidCount) ?? 0
        encryptedFiles = try c.decodeIfPresent([String].self, forKey: .encryptedFiles) ?? []
        archs = try c.decodeIfPresent([String].self, forKey: .archs) ?? []
        isAppleApp = try c.decodeIfPresent(Bool.self, forKey: .isAppleApp) ?? false
        alreadyConverted = try c.decodeIfPresent(Bool.self, forKey: .alreadyConverted) ?? false
        loadCommandFreeSpaceMain = try c.decodeIfPresent(Int.self, forKey: .loadCommandFreeSpaceMain) ?? 0
        mainDependencies = try c.decodeIfPresent([String].self, forKey: .mainDependencies) ?? []
        extensions = try c.decodeIfPresent([ProbeExtension].self, forKey: .extensions) ?? []
        embeddedFrameworks = try c.decodeIfPresent([String].self, forKey: .embeddedFrameworks) ?? []
        featureFlags = try c.decodeIfPresent([String: Bool].self, forKey: .featureFlags) ?? [:]
        highRiskSymbols = try c.decodeIfPresent([String].self, forKey: .highRiskSymbols) ?? []
        rpathMain = try c.decodeIfPresent([String].self, forKey: .rpathMain) ?? []
    }

    public static func from(dictionary: [String: Any]) throws -> IPAProbeReport {
        let data = try JSONSerialization.data(withJSONObject: dictionary, options: [])
        return try JSONDecoder().decode(IPAProbeReport.self, from: data)
    }

    public var effectiveMinOS: String {
        let plist = VersionComparator.normalized(minOSPlist)
        let macho = VersionComparator.normalized(minOSMachOMax)
        if VersionComparator.compare(plist, macho) == .orderedAscending { return macho }
        if !plist.isEmpty { return plist }
        return macho
    }

    private enum CodingKeys: String, CodingKey {
        case ok, ipaPath, sizeBytes, sha256, bundleId, executable, displayName, version, build
        case minOSPlist, minOSMachOMax, sdkVersion, machOMinOSList, cryptidCount, encryptedFiles
        case archs, isAppleApp, alreadyConverted, loadCommandFreeSpaceMain, mainDependencies
        case extensions, embeddedFrameworks, featureFlags, highRiskSymbols, rpathMain
    }
}

// MARK: - Plugin item

public struct PluginItem: Codable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var filePath: String
    public var sha256: String
    public var kind: String
    public var sizeBytes: Int64
    public var archs: [String]
    public var minOS: String
    public var linkedLibs: [String]
    public var usesSubstrate: Bool
    public var usesElleKit: Bool
    public var requiresJailbreak: Bool
    public var behaviorTags: [String]
    public var methodTargets: [String]
    public var isBuiltin: Bool
    public var notes: String

    public init(
        id: String = UUID().uuidString,
        name: String = "",
        filePath: String = "",
        sha256: String = "",
        kind: String = "dylib",
        sizeBytes: Int64 = 0,
        archs: [String] = [],
        minOS: String = "",
        linkedLibs: [String] = [],
        usesSubstrate: Bool = false,
        usesElleKit: Bool = false,
        requiresJailbreak: Bool = false,
        behaviorTags: [String] = [],
        methodTargets: [String] = [],
        isBuiltin: Bool = false,
        notes: String = ""
    ) {
        self.id = id
        self.name = name
        self.filePath = filePath
        self.sha256 = sha256
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.archs = archs
        self.minOS = minOS
        self.linkedLibs = linkedLibs
        self.usesSubstrate = usesSubstrate
        self.usesElleKit = usesElleKit
        self.requiresJailbreak = requiresJailbreak
        self.behaviorTags = behaviorTags
        self.methodTargets = methodTargets
        self.isBuiltin = isBuiltin
        self.notes = notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        filePath = try c.decodeIfPresent(String.self, forKey: .filePath) ?? ""
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "dylib"
        sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        archs = try c.decodeIfPresent([String].self, forKey: .archs) ?? []
        minOS = try c.decodeIfPresent(String.self, forKey: .minOS) ?? ""
        linkedLibs = try c.decodeIfPresent([String].self, forKey: .linkedLibs) ?? []
        usesSubstrate = try c.decodeIfPresent(Bool.self, forKey: .usesSubstrate) ?? false
        usesElleKit = try c.decodeIfPresent(Bool.self, forKey: .usesElleKit) ?? false
        requiresJailbreak = try c.decodeIfPresent(Bool.self, forKey: .requiresJailbreak) ?? false
        behaviorTags = try c.decodeIfPresent([String].self, forKey: .behaviorTags) ?? []
        methodTargets = try c.decodeIfPresent([String].self, forKey: .methodTargets) ?? []
        isBuiltin = try c.decodeIfPresent(Bool.self, forKey: .isBuiltin) ?? false
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    public init(fromPluginProbeDict dict: [String: Any], filePath: String, id: String? = nil) {
        self.id = id ?? PluginItem.string(dict, "id") ?? UUID().uuidString
        self.name = PluginItem.string(dict, "name") ?? (filePath as NSString).lastPathComponent
        self.filePath = filePath
        self.sha256 = PluginItem.string(dict, "sha256") ?? ""
        self.kind = PluginItem.string(dict, "kind") ?? "dylib"
        self.sizeBytes = PluginItem.int64(dict, "sizeBytes") ?? 0
        self.archs = PluginItem.stringArray(dict, "archs")
        self.minOS = PluginItem.string(dict, "minOS") ?? ""
        self.linkedLibs = PluginItem.stringArray(dict, "linkedLibs")
        self.usesSubstrate = PluginItem.bool(dict, "usesSubstrate") ?? false
        self.usesElleKit = PluginItem.bool(dict, "usesElleKit") ?? false
        self.requiresJailbreak = PluginItem.bool(dict, "requiresJailbreak") ?? false
        self.behaviorTags = PluginItem.stringArray(dict, "behaviorTags")
        self.methodTargets = PluginItem.stringArray(dict, "methodTargets")
        self.isBuiltin = PluginItem.bool(dict, "isBuiltin") ?? false
        self.notes = PluginItem.string(dict, "notes") ?? ""
    }

    private static func string(_ dict: [String: Any], _ key: String) -> String? {
        if let value = dict[key] as? String { return value }
        if let number = dict[key] as? NSNumber { return number.stringValue }
        return nil
    }

    private static func int64(_ dict: [String: Any], _ key: String) -> Int64? {
        if let number = dict[key] as? NSNumber { return number.int64Value }
        if let value = dict[key] as? Int64 { return value }
        return nil
    }

    private static func bool(_ dict: [String: Any], _ key: String) -> Bool? {
        if let value = dict[key] as? Bool { return value }
        if let number = dict[key] as? NSNumber { return number.boolValue }
        return nil
    }

    private static func stringArray(_ dict: [String: Any], _ key: String) -> [String] {
        guard let raw = dict[key] as? [Any] else { return [] }
        return raw.compactMap { item in
            if let s = item as? String { return s }
            if let n = item as? NSNumber { return n.stringValue }
            return nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, filePath, sha256, kind, sizeBytes, archs, minOS, linkedLibs
        case usesSubstrate, usesElleKit, requiresJailbreak, behaviorTags, methodTargets
        case isBuiltin, notes
    }
}

// MARK: - User preferences

public struct UserPreferences: Codable, Equatable {
    public var autoPilotEnabled: Bool
    public var hostOSVersion: String
    public var targetMinOSOverride: String?
    public var allowExperimentalHighMinOS: Bool
    public var preferDirectInstall: Bool
    public var siblingFirstForLowConfidence: Bool
    public var modifyMachOMinOSByDefault: Bool
    public var maxAutoPlugins: Int

    public init(
        autoPilotEnabled: Bool = true,
        hostOSVersion: String,
        targetMinOSOverride: String? = nil,
        allowExperimentalHighMinOS: Bool = false,
        preferDirectInstall: Bool = false,
        siblingFirstForLowConfidence: Bool = true,
        modifyMachOMinOSByDefault: Bool = true,
        maxAutoPlugins: Int = 4
    ) {
        self.autoPilotEnabled = autoPilotEnabled
        self.hostOSVersion = hostOSVersion
        self.targetMinOSOverride = targetMinOSOverride
        self.allowExperimentalHighMinOS = allowExperimentalHighMinOS
        self.preferDirectInstall = preferDirectInstall
        self.siblingFirstForLowConfidence = siblingFirstForLowConfidence
        self.modifyMachOMinOSByDefault = modifyMachOMinOSByDefault
        self.maxAutoPlugins = maxAutoPlugins
    }

    public static func standard(forHostOS hostOSVersion: String) -> UserPreferences {
        UserPreferences(hostOSVersion: hostOSVersion)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoPilotEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoPilotEnabled) ?? true
        hostOSVersion = try c.decodeIfPresent(String.self, forKey: .hostOSVersion) ?? "17.0"
        targetMinOSOverride = try c.decodeIfPresent(String.self, forKey: .targetMinOSOverride)
        allowExperimentalHighMinOS = try c.decodeIfPresent(Bool.self, forKey: .allowExperimentalHighMinOS) ?? false
        preferDirectInstall = try c.decodeIfPresent(Bool.self, forKey: .preferDirectInstall) ?? false
        siblingFirstForLowConfidence = try c.decodeIfPresent(Bool.self, forKey: .siblingFirstForLowConfidence) ?? true
        modifyMachOMinOSByDefault = try c.decodeIfPresent(Bool.self, forKey: .modifyMachOMinOSByDefault) ?? true
        maxAutoPlugins = try c.decodeIfPresent(Int.self, forKey: .maxAutoPlugins) ?? 4
    }

    private enum CodingKeys: String, CodingKey {
        case autoPilotEnabled, hostOSVersion, targetMinOSOverride
        case allowExperimentalHighMinOS, preferDirectInstall, siblingFirstForLowConfidence
        case modifyMachOMinOSByDefault, maxAutoPlugins
    }
}

// MARK: - Compatibility plan

public enum ConversionMode: String, Codable, Equatable, CaseIterable {
    case encore
    case directInject = "directInject"
    case hybrid
}

public struct PlannedPlugin: Codable, Equatable {
    public var pluginId: String
    public var pluginName: String
    public var sourcePath: String
    public var sha256: String
    public var kind: String
    public var targets: [String]
    public var weak: Bool
    public var order: Int
    public var simConfig: [String: String]?

    public init(
        pluginId: String,
        pluginName: String = "",
        sourcePath: String = "",
        sha256: String = "",
        kind: String = "dylib",
        targets: [String] = ["main"],
        weak: Bool = false,
        order: Int = 0,
        simConfig: [String: String]? = nil
    ) {
        self.pluginId = pluginId
        self.pluginName = pluginName
        self.sourcePath = sourcePath
        self.sha256 = sha256
        self.kind = kind
        self.targets = targets
        self.weak = weak
        self.order = order
        self.simConfig = simConfig
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pluginId = try c.decodeIfPresent(String.self, forKey: .pluginId) ?? ""
        pluginName = try c.decodeIfPresent(String.self, forKey: .pluginName) ?? ""
        sourcePath = try c.decodeIfPresent(String.self, forKey: .sourcePath) ?? ""
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "dylib"
        targets = try c.decodeIfPresent([String].self, forKey: .targets) ?? ["main"]
        weak = try c.decodeIfPresent(Bool.self, forKey: .weak) ?? false
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? 0
        simConfig = try c.decodeIfPresent([String: String].self, forKey: .simConfig)
    }

    private enum CodingKeys: String, CodingKey {
        case pluginId, pluginName, sourcePath, sha256, kind, targets, weak, order, simConfig
    }
}

public struct PlanReason: Codable, Equatable {
    public var title: String
    public var detail: String
    public var confidence: Double
    public var severity: String

    public init(title: String, detail: String, confidence: Double, severity: String) {
        self.title = title
        self.detail = detail
        self.confidence = confidence
        self.severity = severity
    }
}

public struct FallbackStep: Codable, Equatable {
    public var title: String
    public var reason: String
    public var overridesJSON: String

    public init(title: String, reason: String, overridesJSON: String) {
        self.title = title
        self.reason = reason
        self.overridesJSON = overridesJSON
    }
}

public struct CompatibilityPlan: Codable, Equatable {
    public var schemaVersion: Int
    public var mode: ConversionMode
    public var targetMinOS: String
    public var modifyMachOMinOS: Bool
    public var allowExperimentalHighMinOS: Bool
    public var plugins: [PlannedPlugin]
    public var bundleIdMode: String
    public var siblingBundleId: String?
    public var unknownExtensionPolicy: String
    public var stripGetTaskAllow: Bool
    public var stripPlatformApplication: Bool
    public var stripRunUnsignedCode: Bool
    public var stripRestrictedIOS15: Bool
    public var stripDebugEntitlements: Bool
    public var rpathAdds: [String]
    public var recommendedInstallStrategy: String
    public var estimatedDiskBytes: Int64
    public var estimatedPeakMemoryMB: Int
    public var reasons: [PlanReason]
    public var warnings: [String]
    public var fallbackChain: [FallbackStep]
    public var confidence: Double

    public init(
        schemaVersion: Int = 1,
        mode: ConversionMode,
        targetMinOS: String,
        modifyMachOMinOS: Bool = true,
        allowExperimentalHighMinOS: Bool = false,
        plugins: [PlannedPlugin] = [],
        bundleIdMode: String = "keep",
        siblingBundleId: String? = nil,
        unknownExtensionPolicy: String = "remove",
        stripGetTaskAllow: Bool = true,
        stripPlatformApplication: Bool = true,
        stripRunUnsignedCode: Bool = true,
        stripRestrictedIOS15: Bool = true,
        stripDebugEntitlements: Bool = true,
        rpathAdds: [String] = [],
        recommendedInstallStrategy: String = "directInstall",
        estimatedDiskBytes: Int64 = 0,
        estimatedPeakMemoryMB: Int = 260,
        reasons: [PlanReason] = [],
        warnings: [String] = [],
        fallbackChain: [FallbackStep] = [],
        confidence: Double = 0.5
    ) {
        self.schemaVersion = schemaVersion
        self.mode = mode
        self.targetMinOS = targetMinOS
        self.modifyMachOMinOS = modifyMachOMinOS
        self.allowExperimentalHighMinOS = allowExperimentalHighMinOS
        self.plugins = plugins
        self.bundleIdMode = bundleIdMode
        self.siblingBundleId = siblingBundleId
        self.unknownExtensionPolicy = unknownExtensionPolicy
        self.stripGetTaskAllow = stripGetTaskAllow
        self.stripPlatformApplication = stripPlatformApplication
        self.stripRunUnsignedCode = stripRunUnsignedCode
        self.stripRestrictedIOS15 = stripRestrictedIOS15
        self.stripDebugEntitlements = stripDebugEntitlements
        self.rpathAdds = rpathAdds
        self.recommendedInstallStrategy = recommendedInstallStrategy
        self.estimatedDiskBytes = estimatedDiskBytes
        self.estimatedPeakMemoryMB = estimatedPeakMemoryMB
        self.reasons = reasons
        self.warnings = warnings
        self.fallbackChain = fallbackChain
        self.confidence = confidence
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        mode = try c.decode(ConversionMode.self, forKey: .mode)
        targetMinOS = try c.decodeIfPresent(String.self, forKey: .targetMinOS) ?? "15.0"
        modifyMachOMinOS = try c.decodeIfPresent(Bool.self, forKey: .modifyMachOMinOS) ?? true
        allowExperimentalHighMinOS = try c.decodeIfPresent(Bool.self, forKey: .allowExperimentalHighMinOS) ?? false
        plugins = try c.decodeIfPresent([PlannedPlugin].self, forKey: .plugins) ?? []
        bundleIdMode = try c.decodeIfPresent(String.self, forKey: .bundleIdMode) ?? "keep"
        siblingBundleId = try c.decodeIfPresent(String.self, forKey: .siblingBundleId)
        unknownExtensionPolicy = try c.decodeIfPresent(String.self, forKey: .unknownExtensionPolicy) ?? "remove"
        stripGetTaskAllow = try c.decodeIfPresent(Bool.self, forKey: .stripGetTaskAllow) ?? true
        stripPlatformApplication = try c.decodeIfPresent(Bool.self, forKey: .stripPlatformApplication) ?? true
        stripRunUnsignedCode = try c.decodeIfPresent(Bool.self, forKey: .stripRunUnsignedCode) ?? true
        stripRestrictedIOS15 = try c.decodeIfPresent(Bool.self, forKey: .stripRestrictedIOS15) ?? true
        stripDebugEntitlements = try c.decodeIfPresent(Bool.self, forKey: .stripDebugEntitlements) ?? true
        rpathAdds = try c.decodeIfPresent([String].self, forKey: .rpathAdds) ?? []
        recommendedInstallStrategy = try c.decodeIfPresent(String.self, forKey: .recommendedInstallStrategy) ?? "directInstall"
        estimatedDiskBytes = try c.decodeIfPresent(Int64.self, forKey: .estimatedDiskBytes) ?? 0
        estimatedPeakMemoryMB = try c.decodeIfPresent(Int.self, forKey: .estimatedPeakMemoryMB) ?? 260
        reasons = try c.decodeIfPresent([PlanReason].self, forKey: .reasons) ?? []
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings) ?? []
        fallbackChain = try c.decodeIfPresent([FallbackStep].self, forKey: .fallbackChain) ?? []
        confidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0.5
    }

    /// 输出 INTERFACES.md §3.2 定义的 C++ 执行参数。
    /// 注意：本 JSON 不包含 reasons/warnings/fallbackChain，供 patch-helper/转换流水线消费。
    public func toCorePlanJSON(
        pluginPathResolver: [String: String],
        enginePackPath: String,
        patchHelperPath: String,
        workSubdirName: String
    ) throws -> String {
        let injections = plugins.map { plugin -> [String: Any] in
            let resolved = Self.resolveSourcePath(
                plugin.sourcePath,
                pluginId: plugin.pluginId,
                pluginName: plugin.pluginName,
                resolver: pluginPathResolver
            )
            var sha = plugin.sha256
            if sha.isEmpty, FileManager.default.fileExists(atPath: resolved) {
                sha = (try? PureSHA256.hexOfFile(at: resolved)) ?? ""
            }
            var item: [String: Any] = [
                "pluginId": plugin.pluginId,
                "sourcePath": resolved,
                "sha256": sha,
                "kind": plugin.kind,
                "targets": plugin.targets,
                "weak": plugin.weak,
                "order": plugin.order
            ]
            if let sim = plugin.simConfig, !sim.isEmpty {
                item["simConfig"] = sim
            } else {
                item["simConfig"] = NSNull()
            }
            return item
        }

        let dict: [String: Any] = [
            "schemaVersion": schemaVersion,
            "mode": mode.rawValue,
            "targetMinOS": targetMinOS,
            "modifyMachOMinOS": modifyMachOMinOS,
            "allowExperimentalHighMinOS": allowExperimentalHighMinOS,
            "enginePackPath": enginePackPath,
            "patchHelperPath": patchHelperPath,
            "workSubdirName": workSubdirName,
            "bundleIdStrategy": [
                "mode": bundleIdMode,
                "newBundleId": bundleIdMode == "sibling" ? (siblingBundleId ?? "") : ""
            ],
            "extensionPolicy": [
                "unknownExtension": unknownExtensionPolicy
            ],
            "entitlements": [
                "stripGetTaskAllow": stripGetTaskAllow,
                "stripPlatformApplication": stripPlatformApplication,
                "stripRunUnsignedCode": stripRunUnsignedCode,
                "stripRestrictedIOS15": stripRestrictedIOS15,
                "stripDebugEntitlements": stripDebugEntitlements
            ],
            "rpathAdds": rpathAdds,
            "injections": injections
        ]

        let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else {
            throw EngineError.invalidJSON("核心计划无法编码为 UTF-8")
        }
        return text
    }

    static func resolveSourcePath(_ sourcePath: String, pluginId: String, pluginName: String, resolver: [String: String]) -> String {
        if !sourcePath.isEmpty, FileManager.default.fileExists(atPath: sourcePath) { return sourcePath }
        if let p = resolver[pluginId], !p.isEmpty { return p }
        if let p = resolver[sourcePath], !p.isEmpty { return p }
        if let p = resolver[pluginName], !p.isEmpty { return p }
        if !sourcePath.isEmpty { return sourcePath }
        return resolver[pluginId] ?? sourcePath
    }

    /// 完整计划编码：包含推荐理由、警告、回退链等 UI/历史信息。
    /// 注意：这与 `toCorePlanJSON(...)` 输出的 C++ 执行参数解耦。
    public func encodedPlanJSON(prettyPrinted: Bool = true) throws -> String {
        let encoder = JSONEncoder()
        if prettyPrinted {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        }
        let data = try encoder.encode(self)
        guard let text = String(data: data, encoding: .utf8) else {
            throw EngineError.invalidJSON("完整计划无法编码为 UTF-8")
        }
        return text
    }

    /// 使用回退步骤中的 JSON Patch/Merge 片段生成新的可执行计划。
    /// 支持字段：mode、targetMinOS、modifyMachOMinOS、allowExperimentalHighMinOS、
    /// bundleIdStrategy、extensionPolicy、entitlements、rpathAdds、injections、
    /// recommendedInstallStrategy、siblingBundleId。
    /// `injections` 是整体替换数组；回退链生成器会提供完整数组，避免数组下标合并歧义。
    public func applying(overridesJSON: String) throws -> CompatibilityPlan {
        guard let data = overridesJSON.data(using: .utf8) else {
            throw EngineError.invalidJSON("overridesJSON 不是 UTF-8 文本")
        }
        let patch = try JSONDecoder().decode(CoreOverride.self, from: data)
        var updated = self

        if let modeRaw = patch.mode, let mode = ConversionMode(rawValue: modeRaw) {
            updated.mode = mode
        }
        if let v = patch.targetMinOS { updated.targetMinOS = v }
        if let v = patch.modifyMachOMinOS { updated.modifyMachOMinOS = v }
        if let v = patch.allowExperimentalHighMinOS { updated.allowExperimentalHighMinOS = v }
        if let v = patch.recommendedInstallStrategy { updated.recommendedInstallStrategy = v }
        if let v = patch.siblingBundleId { updated.siblingBundleId = v }
        if let strategy = patch.bundleIdStrategy {
            if let m = strategy.mode { updated.bundleIdMode = m }
            if let newId = strategy.newBundleId { updated.siblingBundleId = newId.isEmpty ? nil : newId }
        }
        if let policy = patch.extensionPolicy, let v = policy.unknownExtension {
            updated.unknownExtensionPolicy = v
        }
        if let ent = patch.entitlements {
            updated.stripGetTaskAllow = ent.stripGetTaskAllow ?? updated.stripGetTaskAllow
            updated.stripPlatformApplication = ent.stripPlatformApplication ?? updated.stripPlatformApplication
            updated.stripRunUnsignedCode = ent.stripRunUnsignedCode ?? updated.stripRunUnsignedCode
            updated.stripRestrictedIOS15 = ent.stripRestrictedIOS15 ?? updated.stripRestrictedIOS15
            updated.stripDebugEntitlements = ent.stripDebugEntitlements ?? updated.stripDebugEntitlements
        }
        if let rp = patch.rpathAdds { updated.rpathAdds = rp }
        if let injections = patch.injections {
            let names = Dictionary(uniqueKeysWithValues: plugins.map { ($0.pluginId, $0.pluginName) })
            updated.plugins = injections.enumerated().map { index, item in
                PlannedPlugin(
                    pluginId: item.pluginId ?? "",
                    pluginName: item.pluginName ?? names[item.pluginId ?? ""] ?? "",
                    sourcePath: item.sourcePath ?? "",
                    sha256: item.sha256 ?? "",
                    kind: item.kind ?? "dylib",
                    targets: item.targets ?? ["main"],
                    weak: item.weak ?? false,
                    order: item.order ?? index,
                    simConfig: item.simConfig
                )
            }
        }
        return updated
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, mode, targetMinOS, modifyMachOMinOS, allowExperimentalHighMinOS
        case plugins, bundleIdMode, siblingBundleId, unknownExtensionPolicy
        case stripGetTaskAllow, stripPlatformApplication, stripRunUnsignedCode
        case stripRestrictedIOS15, stripDebugEntitlements, rpathAdds
        case recommendedInstallStrategy, estimatedDiskBytes, estimatedPeakMemoryMB
        case reasons, warnings, fallbackChain, confidence
    }
}

public enum EngineError: Error, LocalizedError {
    case invalidJSON(String)
    case invalidStateTransition(from: String, to: String)
    case fileOperationFailed(String)
    case manifestInvalid(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON(let m): return "JSON 无效：\(m)"
        case .invalidStateTransition(let f, let t): return "非法任务状态迁移：\(f) -> \(t)"
        case .fileOperationFailed(let m): return "文件操作失败：\(m)"
        case .manifestInvalid(let m): return "Engine Pack 清单无效：\(m)"
        }
    }
}

// MARK: - Internal override DTOs

struct CoreBundleIdStrategy: Codable {
    var mode: String?
    var newBundleId: String?
}

struct CoreExtensionPolicy: Codable {
    var unknownExtension: String?
}

struct CoreEntitlements: Codable {
    var stripGetTaskAllow: Bool?
    var stripPlatformApplication: Bool?
    var stripRunUnsignedCode: Bool?
    var stripRestrictedIOS15: Bool?
    var stripDebugEntitlements: Bool?
}

struct CoreInjection: Codable {
    var pluginId: String?
    var pluginName: String?
    var sourcePath: String?
    var sha256: String?
    var kind: String?
    var targets: [String]?
    var weak: Bool?
    var order: Int?
    var simConfig: [String: String]?
}

struct CoreOverride: Codable {
    var schemaVersion: Int?
    var mode: String?
    var targetMinOS: String?
    var modifyMachOMinOS: Bool?
    var allowExperimentalHighMinOS: Bool?
    var enginePackPath: String?
    var patchHelperPath: String?
    var workSubdirName: String?
    var bundleIdStrategy: CoreBundleIdStrategy?
    var extensionPolicy: CoreExtensionPolicy?
    var entitlements: CoreEntitlements?
    var rpathAdds: [String]?
    var injections: [CoreInjection]?
    var recommendedInstallStrategy: String?
    var siblingBundleId: String?
}

/// 版本比较工具。空字符串按 0 处理；忽略构建号后缀之外的非数字字符。
public enum VersionComparator {
    public static func normalized(_ version: String) -> String {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "0.0" }
        return trimmed
    }

    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let pa = components(a)
        let pb = components(b)
        let count = max(pa.count, pb.count)
        for i in 0..<count {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x < y { return .orderedAscending }
            if x > y { return .orderedDescending }
        }
        return .orderedSame
    }

    public static func isAtLeast(_ version: String, _ threshold: String) -> Bool {
        compare(version, threshold) != .orderedAscending
    }

    private static func components(_ version: String) -> [Int] {
        let cleaned = normalized(version)
            .split(separator: ".")
            .map { part in
                Int(part.prefix(while: { $0.isNumber })) ?? 0
            }
        return cleaned
    }
}
