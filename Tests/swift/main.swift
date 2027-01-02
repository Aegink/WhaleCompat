import Foundation
#if canImport(WhaleEngineCore)
import WhaleEngineCore
#endif

var passed = 0
var failed = 0

func check(_ name: String, _ condition: @autoclosure () -> Bool, file: String = #file, line: Int = #line) {
    if condition() {
        passed += 1
        print("PASS \(passed): \(name)")
    } else {
        failed += 1
        print("FAIL: \(name) (\(file):\(line))")
    }
}

func checkEqual<T: Equatable>(_ name: String, _ actual: T, _ expected: T, file: String = #file, line: Int = #line) {
    if actual == expected {
        passed += 1
        print("PASS \(passed): \(name)")
    } else {
        failed += 1
        print("FAIL: \(name): actual=\(actual), expected=\(expected) (\(file):\(line))")
    }
}

func checkThrows(_ name: String, _ body: () throws -> Void) {
    do {
        try body()
        failed += 1
        print("FAIL: \(name): expected throw")
    } catch {
        passed += 1
        print("PASS \(passed): \(name)")
    }
}

func makeReport(
    bundleId: String = "com.example.app",
    minOSPlist: String = "",
    minOSMachO: String = "",
    sdkVersion: String = "",
    cryptidCount: Int = 0,
    isAppleApp: Bool = false,
    archs: [String] = ["arm64"],
    extensions: [ProbeExtension] = [],
    features: [String: Bool] = [:],
    highRiskSymbols: [String] = [],
    sizeBytes: Int64 = 100_000_000,
    embeddedFrameworks: [String] = []
) -> IPAProbeReport {
    IPAProbeReport(
        ipaPath: "/tmp/example.ipa",
        sizeBytes: sizeBytes,
        sha256: "input-sha",
        bundleId: bundleId,
        executable: "Example",
        displayName: "Example",
        version: "1.0",
        build: "1",
        minOSPlist: minOSPlist,
        minOSMachOMax: minOSMachO,
        sdkVersion: sdkVersion,
        cryptidCount: cryptidCount,
        archs: archs,
        isAppleApp: isAppleApp,
        extensions: extensions,
        embeddedFrameworks: embeddedFrameworks,
        featureFlags: features,
        highRiskSymbols: highRiskSymbols
    )
}

func makePlugin(
    id: String = UUID().uuidString,
    name: String = "Plugin.dylib",
    filePath: String = "/tmp/plugin.dylib",
    sha256: String = "plugin-sha",
    archs: [String] = ["arm64"],
    minOS: String = "15.0",
    usesSubstrate: Bool = false,
    usesElleKit: Bool = false,
    requiresJailbreak: Bool = false,
    tags: [String] = [],
    methods: [String] = [],
    isBuiltin: Bool = false,
    notes: String = ""
) -> PluginItem {
    PluginItem(
        id: id,
        name: name,
        filePath: filePath,
        sha256: sha256,
        kind: "dylib",
        archs: archs,
        minOS: minOS,
        usesSubstrate: usesSubstrate,
        usesElleKit: usesElleKit,
        requiresJailbreak: requiresJailbreak,
        behaviorTags: tags,
        methodTargets: methods,
        isBuiltin: isBuiltin,
        notes: notes
    )
}

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("wc-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func coreJSONObject(_ plan: CompatibilityPlan, resolver: [String: String] = [:]) throws -> [String: Any] {
    let json = try plan.toCorePlanJSON(
        pluginPathResolver: resolver,
        enginePackPath: "/tmp/EnginePack",
        patchHelperPath: "/tmp/patch-helper",
        workSubdirName: "convert-work"
    )
    guard let data = json.data(using: .utf8),
          let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw NSError(domain: "test", code: 1)
    }
    return obj
}

// MARK: - 1. Version and model decoding

checkEqual("version equal 17/17.0", VersionComparator.compare("17", "17.0"), .orderedSame)
checkEqual("version 17.0 < 17.0.1", VersionComparator.compare("17.0", "17.0.1"), .orderedAscending)
checkEqual("version 17 < 18", VersionComparator.compare("17", "18.0"), .orderedAscending)
checkEqual("empty version treated as zero", VersionComparator.compare("", "15.0"), .orderedAscending)
check("isAtLeast 18.0", VersionComparator.isAtLeast("18.2", "18.0"))

let sparseJSON: [String: Any] = [
    "bundleId": "com.sparse",
    "sizeBytes": 123
]
let sparseReport = try IPAProbeReport.from(dictionary: sparseJSON)
checkEqual("sparse probe bundleId", sparseReport.bundleId, "com.sparse")
checkEqual("sparse probe defaults", sparseReport.extensions.count, 0)
checkEqual("sparse probe cryptid default", sparseReport.cryptidCount, 0)
checkEqual("sparse feature default", sparseReport.featureFlags.count, 0)

let pluginDict: [String: Any] = [
    "name": "DictPlugin",
    "sha256": "abc",
    "archs": ["arm64"],
    "behaviorTags": ["versionSimulation"],
    "requiresJailbreak": true
]
let dictPlugin = PluginItem(fromPluginProbeDict: pluginDict, filePath: "/tmp/DictPlugin.dylib", id: "fixed-id")
checkEqual("plugin dictionary id", dictPlugin.id, "fixed-id")
checkEqual("plugin dictionary name", dictPlugin.name, "DictPlugin")
check("plugin dictionary jailbreak", dictPlugin.requiresJailbreak)
checkEqual("plugin dictionary tags", dictPlugin.behaviorTags, ["versionSimulation"])

let prefs = UserPreferences.standard(forHostOS: "17.0")
check("default autoPilot", prefs.autoPilotEnabled)
check("default preferDirectInstall false (safe coexist default)", !prefs.preferDirectInstall)
check("default sibling low confidence", prefs.siblingFirstForLowConfidence)
checkEqual("default max plugins", prefs.maxAutoPlugins, 4)
checkEqual("standard host", prefs.hostOSVersion, "17.0")

// MARK: - 2. Hard blocks

let encrypted = makeReport(cryptidCount: 3)
let encryptedPlan = RecommendationEngine.recommend(
    report: encrypted, plugins: [], preferences: prefs, archive: CompatibilityArchive(directory: temporaryDirectory())
)
checkEqual("encrypted export strategy", encryptedPlan.recommendedInstallStrategy, "exportOnly")
checkEqual("encrypted confidence", encryptedPlan.confidence, 0.05)
check("encrypted warning first", encryptedPlan.warnings.first?.contains("加密") == true)
checkEqual("encrypted mode still direct", encryptedPlan.mode, .directInject)

let apple = makeReport(bundleId: "com.apple.springboard", isAppleApp: true)
let applePlan = RecommendationEngine.recommend(
    report: apple, plugins: [], preferences: prefs, archive: CompatibilityArchive(directory: temporaryDirectory())
)
checkEqual("apple export strategy", applePlan.recommendedInstallStrategy, "exportOnly")
check("apple rejection reason", applePlan.reasons.contains { $0.title.contains("Apple") })
let tsReport = makeReport(bundleId: "com.opa334.trollstore")
let tsPlan = RecommendationEngine.recommend(report: tsReport, plugins: [], preferences: prefs, archive: CompatibilityArchive(directory: temporaryDirectory()))
checkEqual("trollstore exportOnly strategy", tsPlan.recommendedInstallStrategy, "exportOnly")

// MARK: - 3. High OS features and minOS

let obsReport = makeReport(
    bundleId: "com.obs.app",
    minOSPlist: "18.0",
    minOSMachO: "18.0",
    features: ["observation": true, "swiftui": true]
)
let obsArchive = CompatibilityArchive(directory: temporaryDirectory())
let obsPlan = RecommendationEngine.recommend(
    report: obsReport, plugins: [], preferences: prefs, archive: obsArchive
)
checkEqual("observation chooses encore", obsPlan.mode, .encore)
checkEqual("observation caps target to host", obsPlan.targetMinOS, "17.0")
check("observation reason", obsPlan.reasons.contains { $0.title.contains("高版本系统框架") })

let shim = makePlugin(
    id: "shim", name: "SwiftCompat.dylib", tags: ["swiftCompat"], methods: ["setHoverStyle:"]
)
let hybridPlan = RecommendationEngine.recommend(
    report: obsReport, plugins: [shim], preferences: prefs, archive: obsArchive
)
checkEqual("compat shim upgrades hybrid", hybridPlan.mode, .hybrid)
check("hybrid includes shim", hybridPlan.plugins.contains { $0.pluginId == "shim" })

let high26 = makeReport(minOSPlist: "26.0", minOSMachO: "26.0", sdkVersion: "26.0")
let lockedPrefs = UserPreferences(hostOSVersion: "17.0", allowExperimentalHighMinOS: false)
let high26Plan = RecommendationEngine.recommend(
    report: high26, plugins: [], preferences: lockedPrefs, archive: obsArchive
)
checkEqual("26 experimental flag false", high26Plan.allowExperimentalHighMinOS, false)
checkEqual("26 blocked export", high26Plan.recommendedInstallStrategy, "exportOnly")
check("26 warning", high26Plan.warnings.contains { $0.contains("26") })

let allowed26Prefs = UserPreferences(hostOSVersion: "17.0", allowExperimentalHighMinOS: true)
let allowed26Plan = RecommendationEngine.recommend(
    report: high26, plugins: [], preferences: allowed26Prefs, archive: obsArchive
)
checkEqual("26 allowed flag true", allowed26Plan.allowExperimentalHighMinOS, true)
check("26 risk reason", allowed26Plan.reasons.contains { $0.severity == "risk" })

let plistOnly = makeReport(minOSPlist: "18.0", minOSMachO: "15.0", features: [:])
let plistPlan = RecommendationEngine.recommend(
    report: plistOnly, plugins: [], preferences: prefs, archive: obsArchive
)
checkEqual("plist high lightweight direct", plistPlan.mode, .directInject)
check("plist/MachO mismatch reason", plistPlan.reasons.contains { $0.title.contains("Info.plist") })

// MARK: - 4. Version simulation and plugin conflict

let eventReport = makeReport(
    minOSPlist: "18.0",
    minOSMachO: "18.0",
    features: ["eventKit": true, "hoverStyle": true]
)
let simPlan = RecommendationEngine.recommend(
    report: eventReport, plugins: [], preferences: prefs, archive: obsArchive
)
let simPlugin = simPlan.plugins.first { $0.simConfig != nil }
check("eventKit/hover adds WhaleSim", simPlugin != nil)
checkEqual("sim Enabled", simPlugin?.simConfig?["Enabled"], "1")
checkEqual("sim Version 18", simPlugin?.simConfig?["Version"], "18.0")
checkEqual("sim Model empty", simPlugin?.simConfig?["Model"], "")
checkEqual("sim DeviceName empty", simPlugin?.simConfig?["DeviceName"], "")

let badJailbreak = makePlugin(
    id: "jail", name: "SubstrateHook.dylib", usesSubstrate: true, requiresJailbreak: true
)
let jailPlan = RecommendationEngine.recommend(
    report: eventReport, plugins: [badJailbreak], preferences: prefs, archive: obsArchive
)
check("jailbreak plugin excluded", !jailPlan.plugins.contains { $0.pluginId == "jail" })
check("jailbreak warning", jailPlan.warnings.contains { $0.contains("越狱 Hook 框架") })

let simA = makePlugin(id: "sim-a", name: "WhaleSimA", tags: ["versionSimulation"], isBuiltin: true)
let simB = makePlugin(id: "sim-b", name: "OtherVersionSim", tags: ["versionSimulation"])
let dedupePlan = RecommendationEngine.recommend(
    report: eventReport, plugins: [simA, simB], preferences: prefs, archive: obsArchive
)
checkEqual("overlapping sim dedup count", dedupePlan.plugins.filter { $0.simConfig != nil || $0.pluginId == "sim-a" || $0.pluginId == "sim-b" }.count, 1)
check("dedupe warning", dedupePlan.warnings.contains { $0.contains("去重") })

let noteExt = ProbeExtension(
    path: "PlugIns/Note.appex",
    bundleId: "com.example.app.note",
    kind: "notification-service",
    minOS: "18.0",
    pointIdentifier: "com.apple.usernotifications.service"
)
let extReport = makeReport(minOSPlist: "18.0", minOSMachO: "18.0", extensions: [noteExt])
let swiftPlugin = makePlugin(id: "swift-ext", name: "SwiftCompat.dylib", tags: ["swiftCompat"])
let extPlan = RecommendationEngine.recommend(
    report: extReport, plugins: [swiftPlugin], preferences: prefs, archive: obsArchive
)
let selectedSwift = extPlan.plugins.first { $0.pluginId == "swift-ext" }
check("appex target", selectedSwift?.targets.contains("appex:PlugIns/Note.appex") == true)
check("extension rpath", extPlan.rpathAdds.contains("@executable_path/../../Frameworks"))
check("main rpath", extPlan.rpathAdds.contains("@executable_path/Frameworks"))

let arm64eReport = makeReport(archs: ["arm64e"])
let arm64Plugin = makePlugin(id: "arm64-only", archs: ["arm64"])
let archPlan = RecommendationEngine.recommend(
    report: arm64eReport, plugins: [arm64Plugin], preferences: prefs, archive: obsArchive
)
check("arch mismatch warning", archPlan.warnings.contains { $0.contains("架构") })
check("arch incompatible excluded", !archPlan.plugins.contains { $0.pluginId == "arm64-only" })

let highMinPlugin = makePlugin(id: "new-min", minOS: "18.0")
let lowTargetReport = makeReport(minOSPlist: "17.0", minOSMachO: "17.0")
let minPluginPlan = RecommendationEngine.recommend(
    report: lowTargetReport, plugins: [highMinPlugin], preferences: prefs, archive: obsArchive
)
check("plugin minOS excluded", !minPluginPlan.plugins.contains { $0.pluginId == "new-min" })
check("plugin minOS warning", minPluginPlan.warnings.contains { $0.contains("最低系统版本") })

// MARK: - 5. Install strategy and archive confidence

let lowPrefs = UserPreferences(
    hostOSVersion: "17.0",
    preferDirectInstall: false,
    siblingFirstForLowConfidence: true
)
let lowPlan = RecommendationEngine.recommend(
    report: obsReport, plugins: [], preferences: lowPrefs, archive: obsArchive
)
checkEqual("low confidence sibling strategy", lowPlan.recommendedInstallStrategy, "trySiblingFirst")
checkEqual("sibling bundle id", lowPlan.siblingBundleId, "com.obs.app.whale")
checkEqual("sibling strategy sets CoreKit sibling bundle mode", lowPlan.bundleIdMode, "sibling")
check("CoreKit JSON contains sibling bundleIdStrategy", (try! lowPlan.toCorePlanJSON(pluginPathResolver: [:], enginePackPath: "", patchHelperPath: "", workSubdirName: "work")).contains("sibling"))

let directPrefs = UserPreferences(hostOSVersion: "17.0", preferDirectInstall: true)
let directLowPlan = RecommendationEngine.recommend(
    report: obsReport, plugins: [], preferences: directPrefs, archive: obsArchive
)
checkEqual("direct override strategy", directLowPlan.recommendedInstallStrategy, "directInstall")

let successArchive = CompatibilityArchive(directory: temporaryDirectory())
successArchive.recordOutcome(
    bundleId: "com.obs.app",
    versionKey: "18.0",
    mode: "hybrid",
    pluginSHA256s: ["sha-abc"],
    success: true,
    note: "success"
)
let successShim = makePlugin(id: "shim", name: "SwiftCompat.dylib", sha256: "sha-abc", tags: ["swiftCompat"])
let archivePlan = RecommendationEngine.recommend(
    report: obsReport, plugins: [successShim], preferences: prefs, archive: successArchive
)
check("archive boosts confidence", archivePlan.confidence >= 0.9)
check("archive success reason", archivePlan.reasons.contains { $0.title.contains("成功配方") })

// MARK: - 6. Core JSON and fallback executability

let resolver: [String: String] = [
    "shim": "/tmp/SwiftCompat.dylib",
    "builtin-whalesim": "/tmp/WhaleSim.dylib"
]
let core = try coreJSONObject(hybridPlan, resolver: resolver)
let requiredKeys = [
    "schemaVersion", "mode", "targetMinOS", "modifyMachOMinOS", "allowExperimentalHighMinOS",
    "enginePackPath", "patchHelperPath", "workSubdirName", "bundleIdStrategy", "extensionPolicy",
    "entitlements", "rpathAdds", "injections"
]
for key in requiredKeys {
    check("core has \(key)", core[key] != nil)
}
let entitlements = core["entitlements"] as? [String: Any]
for key in ["stripGetTaskAllow", "stripPlatformApplication", "stripRunUnsignedCode", "stripRestrictedIOS15", "stripDebugEntitlements"] {
    check("entitlement \(key)", entitlements?[key] as? Bool == true)
}
let bundleStrategy = core["bundleIdStrategy"] as? [String: Any]
checkEqual("bundle strategy mode follows safe sibling default", bundleStrategy?["mode"] as? String, "sibling")
check("sibling newBundleId non-empty", ((bundleStrategy?["newBundleId"] as? String) ?? "").isEmpty == false)
let extensionPolicy = core["extensionPolicy"] as? [String: Any]
checkEqual("unknown extension policy", extensionPolicy?["unknownExtension"] as? String, "remove")
checkEqual("work subdir", core["workSubdirName"] as? String, "convert-work")

let fullPlanJSON = try hybridPlan.encodedPlanJSON()
check("full plan includes reasons", fullPlanJSON.contains("\"reasons\""))
check("full plan includes fallback", fullPlanJSON.contains("\"fallbackChain\""))
let corePlanText = try hybridPlan.toCorePlanJSON(
    pluginPathResolver: resolver,
    enginePackPath: "/tmp/EnginePack",
    patchHelperPath: "/tmp/patch-helper",
    workSubdirName: "convert-work"
)
check("core plan excludes fallback metadata", !corePlanText.contains("fallbackChain"))
check("core plan excludes reason metadata", !corePlanText.contains("\"reasons\""))

let siblingOverride = """
{"bundleIdStrategy":{"mode":"sibling","newBundleId":"com.obs.app.whale"}}
"""
let siblingApplied = try lowPlan.applying(overridesJSON: siblingOverride)
let siblingCore = try coreJSONObject(siblingApplied)
let siblingStrategy = siblingCore["bundleIdStrategy"] as? [String: Any]
checkEqual("sibling core mode", siblingStrategy?["mode"] as? String, "sibling")
checkEqual("sibling core id", siblingStrategy?["newBundleId"] as? String, "com.obs.app.whale")

let simCore = try coreJSONObject(simPlan)
let simInjection = (simCore["injections"] as? [[String: Any]])?.first { $0["simConfig"] != nil }
let simConfig = simInjection?["simConfig"] as? [String: String]
checkEqual("core sim Enabled", simConfig?["Enabled"], "1")
checkEqual("core sim Version", simConfig?["Version"], "18.0")

let fallbackScenarios: [(String, IPAProbeReport, [PluginItem], UserPreferences)] = [
    ("encore", obsReport, [], prefs),
    ("direct", eventReport, [], prefs),
    ("hybrid", obsReport, [shim], prefs)
]
for (label, report, plugins, preferences) in fallbackScenarios {
    let archive = CompatibilityArchive(directory: temporaryDirectory())
    let plan = RecommendationEngine.recommend(
        report: report, plugins: plugins, preferences: preferences, archive: archive
    )
    check("\(label) has fallback chain", plan.fallbackChain.count >= 2)
    for (index, step) in plan.fallbackChain.enumerated() {
        do {
            let applied = try plan.applying(overridesJSON: step.overridesJSON)
            var localResolver: [String: String] = [:]
            for plugin in applied.plugins {
                localResolver[plugin.pluginId] = plugin.sourcePath
                localResolver[plugin.sourcePath] = plugin.sourcePath
                localResolver[plugin.pluginName] = plugin.sourcePath
            }
            let obj = try coreJSONObject(applied, resolver: localResolver)
            check("\(label) fallback \(index) core parse", obj["mode"] != nil)
            check("\(label) fallback \(index) injections", obj["injections"] is [Any])
        } catch {
            failed += 1
            print("FAIL: \(label) fallback \(index) applying: \(error)")
        }
    }
}

// MARK: - 7. State machine

let legalPairs: [(TaskState, TaskState)] = [
    (.idle, .imported),
    (.imported, .preflight),
    (.preflight, .planReady),
    (.planReady, .queued),
    (.queued, .unpack),
    (.unpack, .encorePatch),
    (.encorePatch, .pluginInject),
    (.pluginInject, .minosSync),
    (.minosSync, .cleanOldSig),
    (.cleanOldSig, .sign),
    (.sign, .verifySig),
    (.verifySig, .package),
    (.package, .packageReady),
    (.packageReady, .installing),
    (.installing, .verifyingInstall),
    (.verifyingInstall, .succeeded),
    (.unpack, .cancelling),
    (.cancelling, .cancelled),
    (.package, .failed),
    (.failed, .queued),
    (.cancelled, .queued),
    (.interrupted, .queued)
]
for pair in legalPairs {
    check("legal \(pair.0.rawValue)->\(pair.1.rawValue)", TaskStateMachine.canTransition(from: pair.0, to: pair.1))
}
let illegalPairs: [(TaskState, TaskState)] = [
    (.idle, .sign),
    (.unpack, .succeeded),
    (.succeeded, .queued),
    (.cancelled, .installing),
    (.interrupted, .package)
]
for pair in illegalPairs {
    check("illegal \(pair.0.rawValue)->\(pair.1.rawValue)", !TaskStateMachine.canTransition(from: pair.0, to: pair.1))
}
checkThrows("transition throws", { try TaskStateMachine.transition(from: .idle, to: .sign) })

let stateDir = temporaryDirectory()
let stateURL = stateDir.appendingPathComponent("state.json")
var persisted = PersistedTaskState(taskId: "task-1", state: .pluginInject, workDir: "/tmp/work", inputIPA: "/tmp/in.ipa", planJSON: "{}", retryCount: 1)
try persisted.transition(to: .minosSync)
try persisted.persist(to: stateURL)
let loadedState = try PersistedTaskState.load(from: stateURL)
checkEqual("persisted state", loadedState.state, .minosSync)
checkEqual("persisted retry", loadedState.retryCount, 1)
check("stage history", loadedState.stageHistory.contains("PLUGIN_INJECT") && loadedState.stageHistory.contains("MINOS_SYNC"))

let recoveryRoot = temporaryDirectory()
let recoveryStates: [TaskState] = [.queued, .unpack, .sign, .succeeded, .failed]
for (index, state) in recoveryStates.enumerated() {
    let dir = recoveryRoot.appendingPathComponent("task-\(index)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let item = PersistedTaskState(taskId: "t-\(index)", state: state)
    try item.persist(to: dir.appendingPathComponent("state.json"))
}
let recovered = try TaskStateMachine.recoverAtLaunch(inDirectory: recoveryRoot)
checkEqual("recover count", recovered.count, 3)
check("all recovered interrupted", recovered.allSatisfy { $0.state == .interrupted })
let afterRecovery = try PersistedTaskState.load(from: recoveryRoot.appendingPathComponent("task-0/state.json"))
checkEqual("file rewritten interrupted", afterRecovery.state, .interrupted)

// MARK: - 8. Crash IPS

func ipsText(_ body: [String: Any]) -> String {
    let meta = #"{"app_name":"Example","timestamp":"2027-01-01T00:00:00Z"}"#
    let data = try! JSONSerialization.data(withJSONObject: body)
    return meta + "\n" + String(data: data, encoding: .utf8)!
}

let dyld = CrashIPSAnalyzer.analyze(text: ipsText([
    "termination": ["namespace": "DYLD", "reasons": ["Library not loaded: /usr/lib/swift/libswiftObservation.dylib"]],
    "usedImages": [["name": "Example"]],
    "threads": []
]))
checkEqual("dyld category", dyld.category, .missingLibrary)
checkEqual("dyld swift repair", dyld.suggestedRepair, .switchToHybrid)
check("dyld match", dyld.matchedLibraryOrSymbol?.contains("libswiftObservation") == true)

let symbol = CrashIPSAnalyzer.analyze(text: ipsText([
    "termination": ["reasons": ["Symbol not found: _OBJC_CLASS_$_SomePluginClass"]],
    "usedImages": [],
    "threads": []
]))
checkEqual("symbol category", symbol.category, .missingSymbol)
if case .stripProblemPlugin(let hint) = symbol.suggestedRepair {
    check("symbol repair hint", hint.contains("SomePluginClass"))
} else {
    check("symbol repair enum", false)
}

let amfi = CrashIPSAnalyzer.analyze(text: ipsText([
    "termination": ["namespace": "CODESIGNING", "reasons": ["code signature invalid"]]
]))
checkEqual("amfi category", amfi.category, .amfiCodesign)
checkEqual("amfi repair", amfi.suggestedRepair, .cleanResignRetry)

let swiftFatal = CrashIPSAnalyzer.analyze(text: ipsText([
    "exception": ["type": "EXC_BREAKPOINT", "signal": "SIGTRAP"],
    "threads": [],
    "usedImages": [],
    "faultingThread": 0,
    "faultingThreadFrame": "Fatal error: Unexpectedly found nil while unwrapping an Optional value"
]))
checkEqual("swift category", swiftFatal.category, .swiftRuntime)
checkEqual("swift repair", swiftFatal.suggestedRepair, .switchToHybrid)

let encore = CrashIPSAnalyzer.analyze(text: ipsText([
    "threads": [["queue": "encore: patch-helper conversion"]],
    "usedImages": []
]))
checkEqual("encore category", encore.category, .encoreQueueNote)
checkEqual("encore repair", encore.suggestedRepair, .switchEngineVersion)

let plain = CrashIPSAnalyzer.analyze(text: "This is not a real .ips file\njust plain crash text without known markers.")
checkEqual("plain unknown", plain.category, .unknown)

let redacted = DiagnosticRedactor.redact(
    "user /Users/zhang/secret and /private/var/mobile/Containers/Data/Application/123E4567-E89B-12E3-A456-426655440000 and zhang@example.com 13812345678 192.168.1.100 abcdefghijklmnopqrstuvwxyz123456"
)
check("redact username", !redacted.contains("zhang"))
check("redact user path", redacted.contains("/Users/<USER>"))
check("redact container", redacted.contains("<APP_CONTAINER>"))
check("redact email", redacted.contains("<EMAIL>"))
check("redact phone", redacted.contains("<PHONE>"))
check("redact ip", redacted.contains("<IP_ADDRESS>"))
check("redact long token", !redacted.contains("abcdefghijklmnopqrstuvwxyz123456"))

let reportText = DiagnosticRedactor.makeRedactedReport(originalText: "path /Users/li/x", diagnosis: dyld)
check("redacted report header", reportText.contains("崩溃诊断脱敏报告"))
check("redacted report hides name", !reportText.contains("/Users/li"))

// MARK: - 9. SHA-256 and Engine Pack

checkEqual("sha empty", PureSHA256.hex(data: PureSHA256.digest(data: Data())), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
checkEqual("sha abc", PureSHA256.hex(string: "abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

let packDir = temporaryDirectory()
let librariesDir = packDir.appendingPathComponent("libraries", isDirectory: true)
try FileManager.default.createDirectory(at: librariesDir, withIntermediateDirectories: true)
let dylibFile = librariesDir.appendingPathComponent("EncoreApps16.dylib")
let fileData = Data("engine-binary".utf8)
try fileData.write(to: dylibFile)
let fileHash = PureSHA256.hex(data: PureSHA256.digest(data: fileData))
let manifest = EnginePackManifest(
    engineId: "encore-0.6.10",
    version: "0.6.10",
    upstreamCommit: "21b9b75374254f456eb44e32f0ff9b6282a5fef8",
    debVersion: "0.6.10",
    debSHA256: "deb-hash",
    files: ["libraries/EncoreApps16.dylib": fileHash]
)
let manifestURL = packDir.appendingPathComponent("manifest.json")
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
try encoder.encode(manifest).write(to: manifestURL)

let validPack = EnginePackValidator.validate(manifestPath: manifestURL.path, helperApiVersion: 1)
check("pack valid", validPack.valid)
checkEqual("pack checked files", validPack.checkedFiles, 1)

try Data("x".utf8).write(to: dylibFile, options: .atomic)
let tampered = EnginePackValidator.validate(manifestPath: manifestURL.path, helperApiVersion: 1)
check("tampered pack invalid", !tampered.valid)
check("tampered hash error", tampered.errors.contains { $0.contains("SHA-256") })

let badAPI = EnginePackValidator.validate(manifestPath: manifestURL.path, helperApiVersion: 2)
check("helper api incompatible", !badAPI.valid && badAPI.errors.contains { $0.contains("helperApi") })

let missingPackDir = temporaryDirectory()
let missingManifest = EnginePackManifest(files: [:])
try encoder.encode(missingManifest).write(to: missingPackDir.appendingPathComponent("manifest.json"))
let missingRequired = EnginePackValidator.validate(manifestPath: missingPackDir.appendingPathComponent("manifest.json").path, helperApiVersion: 1)
check("missing required dylib", !missingRequired.valid && missingRequired.errors.contains { $0.contains("EncoreApps16.dylib") })

let cancelResult = EnginePackValidator.validate(manifestPath: manifestURL.path, helperApiVersion: 1) { true }
check("cancel validation", !cancelResult.valid && cancelResult.errors.contains { $0.contains("取消") })

// Compare with system sha256sum.
let process = Process()
let hasSha256sum = FileManager.default.isExecutableFile(atPath: "/usr/bin/sha256sum")
process.executableURL = URL(fileURLWithPath: hasSha256sum ? "/usr/bin/sha256sum" : "/usr/bin/shasum")
process.arguments = hasSha256sum ? [dylibFile.path] : ["-a", "256", dylibFile.path]
let pipe = Pipe()
process.standardOutput = pipe
try process.run()
process.waitUntilExit()
let systemOutput = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
let systemHash = systemOutput.split(separator: " ").first.map(String.init) ?? ""
let computedFileHash = (try? PureSHA256.hexOfFile(at: dylibFile.path)) ?? ""
checkEqual("matches sha256sum", computedFileHash, systemHash)

// SHA-256 regression: multi-block, odd chunk splits, non-zero-startIndex Data slices,
// and multi-megabyte hexOfFile (Darwin Data prefix slice startIndex != 0 trap guard).
checkEqual(
    "sha 2-block NIST vector",
    PureSHA256.hex(string: "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
)
let shaBoundarySizes = [0, 1, 55, 56, 57, 63, 64, 65, 119, 120, 127, 128, 129, 1000, 65537]
for size in shaBoundarySizes {
    let bytes = (0..<size).map { UInt8(($0 * 37 + 11) % 251) }
    let source = Data(bytes)
    let oneShot = PureSHA256.hex(data: PureSHA256.digest(data: source))
    for step in [1, 7, 63, 64, 65, 511] {
        let stream = PureSHA256.SHA256Stream()
        var pos = 0
        while pos < source.count {
            let end = min(source.count, pos + step)
            // Slice via range subscript so slice bounds start at `pos` (non-zero startIndex).
            let lo = source.startIndex + pos
            let hi = source.startIndex + end
            stream.update(source[lo..<hi])
            pos = end
        }
        checkEqual("sha stream size=\(size) step=\(step)", PureSHA256.hex(data: stream.finalize()), oneShot)
    }
}
let largeSize = 3 * 1_048_576 + 137
let largeData = Data((0..<largeSize).map { UInt8(($0 * 13 + 29) % 256) })
let largeURL = temporaryDirectory().appendingPathComponent("sha256-large.bin")
try largeData.write(to: largeURL)
let largeOneShot = PureSHA256.hex(data: PureSHA256.digest(data: largeData))
let largeFileHash = (try? PureSHA256.hexOfFile(at: largeURL.path)) ?? ""
checkEqual("sha multi-MB hexOfFile default chunk", largeFileHash, largeOneShot)
let largeSmallChunkHash = (try? PureSHA256.hexOfFile(at: largeURL.path, chunkSize: 65537)) ?? ""
checkEqual("sha multi-MB hexOfFile odd chunk", largeSmallChunkHash, largeOneShot)
let largeProc = Process()
largeProc.executableURL = URL(fileURLWithPath: hasSha256sum ? "/usr/bin/sha256sum" : "/usr/bin/shasum")
largeProc.arguments = hasSha256sum ? [largeURL.path] : ["-a", "256", largeURL.path]
let largePipe = Pipe()
largeProc.standardOutput = largePipe
try largeProc.run()
largeProc.waitUntilExit()
let largeSystemOut = String(data: largePipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
let largeSystemHash = largeSystemOut.split(separator: " ").first.map(String.init) ?? ""
checkEqual("sha multi-MB matches system sha256", largeFileHash, largeSystemHash)

// MARK: - 10. History and archive persistence

let historyURL = temporaryDirectory().appendingPathComponent("history.json")
let history = HistoryStore(fileURL: historyURL)
let fullPlan = CompatibilityPlan(mode: .hybrid, targetMinOS: "17.0", confidence: 0.91)
let planData = try JSONEncoder().encode(fullPlan)
let entry = HistoryEntry(
    bundleId: "com.history.app",
    name: "History",
    mode: "hybrid",
    planJSON: String(data: planData, encoding: .utf8),
    planDataJSON: String(data: planData, encoding: .utf8),
    corePlanJSON: "{}",
    status: "succeeded"
)
history.upsert(entry)
checkEqual("history filter bundle count", history.entries(filterBundleId: "com.history.app").count, 1)
checkEqual("history status filter", history.entries(filterBundleId: nil, status: "succeeded").count, 1)
let lastPlan = history.lastSuccessfulPlan(forBundleId: "com.history.app")
checkEqual("last successful mode", lastPlan?.mode, .hybrid)
checkEqual("last successful confidence", lastPlan?.confidence, 0.91)

let corruptURL = temporaryDirectory().appendingPathComponent("history.json")
try Data("{corrupt".utf8).write(to: corruptURL)
let corruptStore = HistoryStore(fileURL: corruptURL)
checkEqual("corrupt history resets", corruptStore.load().count, 0)
let backupExists = try FileManager.default.contentsOfDirectory(at: corruptURL.deletingLastPathComponent(), includingPropertiesForKeys: nil)
    .contains { $0.lastPathComponent.hasPrefix("history.corrupt-") }
check("corrupt backup created", backupExists)

let archiveURL = temporaryDirectory()
let archive = CompatibilityArchive(directory: archiveURL)
archive.recordOutcome(bundleId: "com.archive.app", versionKey: "17.0", mode: "directInject", pluginSHA256s: ["h1"], success: true)
archive.recordOutcome(bundleId: "com.archive.app", versionKey: "17.0", mode: "directInject", pluginSHA256s: ["h2"], success: false, note: "fail")
let profile = archive.profile(forBundleId: "com.archive.app", minOS: "17.0")
checkEqual("archive success count", profile.successCount, 1)
checkEqual("archive failure count", profile.failureCount, 1)
check("archive rate", abs(profile.successRate - 0.5) < 0.001)
checkEqual("archive mode", profile.recommendedMode, "directInject")
check("archive file persisted", FileManager.default.fileExists(atPath: archiveURL.appendingPathComponent("local_archive.json").path))

// MARK: - 11. Plugin dictionary and generic archive rules

let genericArchive = CompatibilityArchive(directory: temporaryDirectory())
let rules = genericArchive.matchedRules(
    forBundleId: "com.facebook.hatch",
    featureFlags: ["eventKit": true, "hoverStyle": true],
    minOS: "18.0"
)
check("generic archive rule matches", rules.contains { $0.id == "known-hatch-family" || $0.id == "eventkit-hover-version-check" })

print("")
print("TEST SUMMARY: passed=\(passed), failed=\(failed)")
if failed > 0 {
    exit(1)
}
exit(0)
