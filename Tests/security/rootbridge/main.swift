//
//  CrossValidation.swift
//  WhaleCompat security tests
//
//  Enumerates every install argv shape produced by InstallCommandLogic and
//  invokes the real C filter test driver.  It also verifies that generated
//  uninstall argv is rejected and that exit-code messaging preserves the
//  strict success contract.
//

import Foundation

let driverPath = CommandLine.arguments[1]
var checks = 0
var failures = 0

func check(_ condition: Bool, _ message: String) {
    checks += 1
    if condition {
        print("PASS: \(message)")
    } else {
        failures += 1
        print("FAIL: \(message)")
    }
}

func runFilter(_ arguments: [String], expectedExitCode: Int32, label: String) {
    checks += 1
    let process = Process()
    process.executableURL = URL(fileURLWithPath: driverPath)
    process.arguments = ["--expect", String(expectedExitCode)] + arguments

    let outputPipe = Pipe()
    process.standardOutput = outputPipe
    process.standardError = outputPipe

    do {
        try process.run()
    } catch {
        failures += 1
        print("FAIL: cannot launch C filter for \(label): \(error)")
        return
    }

    process.waitUntilExit()
    if process.terminationStatus != 0 {
        let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let outputText = String(data: output, encoding: .utf8) ?? ""
        failures += 1
        print("FAIL: \(label): expected filter exit \(expectedExitCode), " +
              "driver status \(process.terminationStatus), argv=\(arguments), output=\(outputText)")
    }
}

let workspacePaths = [
    "/var/mobile/Containers/Data/Application/UUID/Workspaces/abc/output-1.ipa",
    "/tmp/WhaleCompat Test App.ipa"
]

var validInstallCombinations = 0
for ipaPath in workspacePaths {
    for method in [WCInstallMethod.custom, WCInstallMethod.installd] {
        for force in [false, true] {
            for skipUICache in [false, true] {
                let arguments = WCInstallCommand.installArguments(
                    ipaPath: ipaPath,
                    force: force,
                    method: method,
                    skipUICache: skipUICache
                )
                runFilter(arguments, expectedExitCode: 0,
                          label: "install \(method.rawValue) force=\(force) skip=\(skipUICache)")
                validInstallCombinations += 1
            }
        }
    }

    for force in [false, true] {
        let legacy = WCInstallCommand.legacyPositionalInstallArguments(
            ipaPath: ipaPath,
            force: force
        )
        runFilter(legacy, expectedExitCode: 0, label: "legacy install force=\(force)")
        validInstallCombinations += 1
    }

    for variant in WCInstallCommand.installArgumentVariants(
        ipaPath: ipaPath,
        force: true,
        method: .installd
    ) {
        runFilter(variant, expectedExitCode: 0, label: "install variant")
        validInstallCombinations += 1
    }
}

runFilter(WCInstallCommand.versionArguments(), expectedExitCode: 0, label: "version")
runFilter(WCInstallCommand.selfTestArguments(), expectedExitCode: 0, label: "selftest")
runFilter(WCInstallCommand.listInstalledArguments(), expectedExitCode: 0, label: "list-installed")
runFilter(
    WCInstallCommand.extractArguments(
        bundleId: "com.example.app",
        outputIpaPath: "/var/mobile/Containers/Data/Application/UUID/out.ipa"
    ),
    expectedExitCode: 0,
    label: "extract"
)

for customMethod in [false, true] {
    runFilter(
        WCInstallCommand.uninstallArguments(
            bundleId: "com.example.app",
            customMethod: customMethod
        ),
        expectedExitCode: 204,
        label: "uninstall custom=\(customMethod)"
    )
}
runFilter(
    WCInstallCommand.uninstallPathArguments(
        appPath: "/var/containers/Bundle/Application/UUID/App.app",
        customMethod: true
    ),
    expectedExitCode: 204,
    label: "uninstall-path"
)

let message178 = WCInstallCommand.humanMessage(exitCode: 178)
check(message178.contains("178"), "178 message includes exit code")
check(message178.contains("数据容器保留"), "178 message preserves data-container statement")
check(message178.contains("基线包"), "178 message mentions baseline recovery")

let message179 = WCInstallCommand.humanMessage(exitCode: 179)
check(message179.contains("179"), "179 message includes exit code")
check(message179.contains("系统内置 App"), "179 message identifies protected system app")
check(message179.contains("未做任何修改"), "179 message states no modification")

let message182 = WCInstallCommand.humanMessage(exitCode: 182)
let message184 = WCInstallCommand.humanMessage(exitCode: 184)
check(message182.contains("未视为成功"), "182 explicitly not treated as success")
check(message184.contains("未视为成功"), "184 explicitly not treated as success")
check(WCInstallCommand.isNonFatalWarning(182), "182 is classified as non-fatal warning")
check(WCInstallCommand.isNonFatalWarning(184), "184 is classified as non-fatal warning")
check(!WCInstallCommand.isNonFatalWarning(0), "0 is not a warning")
check(!WCInstallCommand.isNonFatalWarning(178), "178 is not a warning")
check(!WCInstallCommand.isNonFatalWarning(179), "179 is not a warning")
check(WCInstallCommand.isForceConflict(171), "171 remains force conflict")

// Persona minimization guard.  RootBridge.runCommand applies this policy to
// both synchronous and asynchronous execution.
let helperPath = "/var/mobile/Containers/Bundle/Application/UUID/WhaleCompat.app/install-helper"
check(WCInstallCommand.allowsElevatedPersona(
    executable: helperPath,
    arguments: ["install", "/tmp/App.ipa"]
), "install-helper install may request root persona")
check(WCInstallCommand.allowsElevatedPersona(
    executable: helperPath,
    arguments: ["extract", "com.example.app", "/tmp/out.ipa"]
), "read-only extract retry may request root persona")
for command in ["version", "selftest", "list-installed", "uninstall", "uninstall-path"] {
    check(!WCInstallCommand.allowsElevatedPersona(
        executable: helperPath,
        arguments: [command]
    ), "\(command) is not allowed to use root persona")
}
check(!WCInstallCommand.allowsElevatedPersona(
    executable: "/usr/bin/patch-helper",
    arguments: ["install", "/tmp/App.ipa"]
), "non-install-helper executable cannot use root persona")
check(!WCInstallCommand.allowsElevatedPersona(
    executable: helperPath,
    arguments: []
), "empty arguments cannot use root persona")

// WCCommandResult lives in RootBridge.swift, which imports UIKit and cannot be
// compiled on Linux.  Assert its strict success definition from source so the
// contract is still guarded by this host test.
let rootBridgeURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../../../Sources/RootBridge/RootBridge.swift")
    .standardized
if let rootBridgeSource = try? String(contentsOf: rootBridgeURL, encoding: .utf8) {
    check(rootBridgeSource.contains("public var succeeded: Bool { exitCode == 0 }"),
          "WCCommandResult.succeeded remains strictly exitCode == 0")
    check(rootBridgeSource.contains("rootPersona: false"),
          "RootBridge contains mobile-persona call sites")
} else {
    failures += 1
    print("FAIL: cannot read RootBridge.swift for source-contract assertion")
}

print("Swift/C cross-validation assertions: \(checks)")
print("Valid install argv combinations checked: \(validInstallCombinations)")

if failures == 0 {
    print("ALL SWIFT/C CROSS-VALIDATION TESTS PASSED")
    exit(0)
} else {
    print("\(failures) SWIFT/C CROSS-VALIDATION FAILURE(S)")
    exit(1)
}
