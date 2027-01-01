import Foundation

// Minimal assertion harness for InstallCommandLogic.  It is compiled with:
//   swiftc -O Sources/RootBridge/InstallCommandLogic.swift Tests/rootbridge/main.swift -o /tmp/wc-rootbridge-tests
//
// The test process exits non-zero on the first failed assertion.

private var failures = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
    if condition() {
        print("PASS: \(message)")
    } else {
        failures += 1
        print("FAIL: \(message) (\(file):\(line))")
    }
}

func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, file: String = #file, line: Int = #line) {
    check(actual == expected, "\(message): expected \(expected), got \(actual)", file: file, line: line)
}

func checkContains(_ haystack: String, _ needle: String, _ message: String, file: String = #file, line: Int = #line) {
    check(haystack.localizedCaseInsensitiveContains(needle),
          "\(message): expected '\(needle)' in '\(haystack)'", file: file, line: line)
}

let ipa = "/var/mobile/Documents/test.ipa"

// MARK: install argument order

let defaultInstall = WCInstallCommand.installArguments(ipaPath: ipa)
checkEqual(defaultInstall, ["install", "custom", ipa], "default 2.1.1 install argv")

let forcedInstall = WCInstallCommand.installArguments(ipaPath: ipa, force: true)
checkEqual(forcedInstall, ["install", "force", "custom", ipa], "force token is present and IPA remains last")
checkEqual(forcedInstall.last, ipa, "IPA path is the final argument")
check(forcedInstall.contains("force"), "force is recognized by upstream parser")

let installdInstall = WCInstallCommand.installArguments(ipaPath: ipa, force: true, method: .installd)
checkEqual(installdInstall, ["install", "force", "installd", ipa], "installd method token")

let legacy = WCInstallCommand.legacyPositionalInstallArguments(ipaPath: ipa, force: true)
checkEqual(legacy, ["install", "force", ipa], "conservative 1.x positional fallback")

let variants = WCInstallCommand.installArgumentVariants(ipaPath: ipa, force: true)
checkEqual(variants.count, 2, "two install variants are provided")
checkEqual(variants.first?.last, ipa, "all variants keep IPA last")

// MARK: uninstall and extension commands

checkEqual(
    WCInstallCommand.uninstallArguments(bundleId: "com.example.app"),
    ["uninstall", "installd", "com.example.app"],
    "default uninstall uses installd token"
)
checkEqual(
    WCInstallCommand.uninstallArguments(bundleId: "com.example.app", customMethod: true),
    ["uninstall", "custom", "com.example.app"],
    "custom uninstall token"
)
checkEqual(
    WCInstallCommand.uninstallPathArguments(appPath: "/var/containers/x.app", customMethod: true),
    ["uninstall-path", "custom", "/var/containers/x.app"],
    "uninstall-path arguments"
)
checkEqual(WCInstallCommand.listInstalledArguments(), ["list-installed"], "list-installed argv")
checkEqual(
    WCInstallCommand.extractArguments(bundleId: "com.example.app", outputIpaPath: "/tmp/out.ipa"),
    ["extract", "com.example.app", "/tmp/out.ipa"],
    "extract argv"
)
checkEqual(WCInstallCommand.versionArguments(), ["version"], "version argv")
checkEqual(WCInstallCommand.selfTestArguments(), ["selftest"], "selftest argv")

// MARK: exit classification

check(WCInstallCommand.isForceConflict(171), "171 is a force-conflict code")
check(!WCInstallCommand.isForceConflict(0), "0 is not a force conflict")
check(!WCInstallCommand.isForceConflict(180), "180 is not an overwrite conflict")

check(WCInstallCommand.isNonFatalWarning(182), "182 is a non-fatal developer-mode warning")
check(WCInstallCommand.isNonFatalWarning(184), "184 is a non-fatal extra-encrypted-binary warning")
check(!WCInstallCommand.isNonFatalWarning(171), "171 is not classified as a warning")

check(WCInstallCommand.isEnvironmentUnsupported(exitCode: -200, spawnError: 2),
      "ENOENT spawn failure is environment unsupported")
check(WCInstallCommand.isEnvironmentUnsupported(exitCode: -200, spawnError: 13),
      "EACCES spawn failure is environment unsupported")
check(WCInstallCommand.isEnvironmentUnsupported(exitCode: -1, stderr: "trollstorehelper has to be run as root"),
      "non-root -1 message is environment unsupported")
check(!WCInstallCommand.isEnvironmentUnsupported(exitCode: 171),
      "171 is a user-confirmed install conflict, not environment failure")
check(!WCInstallCommand.isEnvironmentUnsupported(exitCode: 180),
      "180 is a FairPlay error, not an environment failure")
check(WCInstallCommand.isEnvironmentUnsupported(exitCode: 204),
      "custom unsupported-command code is environment unsupported")

// MARK: Chinese human messages

checkContains(WCInstallCommand.humanMessage(exitCode: 171), "同名", "171 Chinese overwrite guidance")
checkContains(WCInstallCommand.humanMessage(exitCode: 180), "加密", "180 Chinese encryption guidance")
checkContains(WCInstallCommand.humanMessage(exitCode: 182), "开发者模式", "182 developer mode guidance")
checkContains(WCInstallCommand.humanMessage(exitCode: 184), "扩展", "184 extension encryption guidance")
checkContains(WCInstallCommand.humanMessage(exitCode: 173), "ldid", "173 ldid guidance")
checkContains(WCInstallCommand.humanMessage(exitCode: 166), "IPA", "166 missing IPA guidance")
checkContains(WCInstallCommand.humanMessage(exitCode: 201), "Bundle ID", "201 app-not-found guidance")

let jsonMessage = WCInstallCommand.humanMessage(
    exitCode: 202,
    stdout: "{\"error\":\"copy-failed\",\"message\":\"自定义中文错误\"}",
    stderr: ""
)
checkEqual(jsonMessage, "自定义中文错误", "helper JSON message overrides generic mapping")

let stderrSuffix = WCInstallCommand.humanMessage(exitCode: 175, stderr: "ldid: bad signature")
checkContains(stderrSuffix, "ldid: bad signature", "stderr diagnostics are appended")

// MARK: JSON helper parser

let parsed = WCInstallCommand.helperJSONError(from: "{\"message\":\"x\"}")
checkEqual(parsed?["message"] as? String, "x", "JSON error parsing")
check(WCInstallCommand.helperJSONError(from: "not json") == nil, "non-JSON returns nil")

if failures == 0 {
    print("\nALL ROOTBRIDGE LOGIC TESTS PASSED")
    exit(0)
} else {
    print("\n\(failures) TEST(S) FAILED")
    exit(1)
}
