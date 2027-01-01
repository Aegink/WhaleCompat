import Foundation

var passed = 0
var failed = 0

func check(_ cond: Bool, _ name: String) {
    if cond { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
}

// 1. 受保护 Bundle ID
check(AppSafetyPolicy.isProtectedBundleId("com.apple.Preferences"), "protected com.apple.Preferences")
check(AppSafetyPolicy.isProtectedBundleId("COM.APPLE.SpringBoard"), "case-insensitive com.apple")
check(AppSafetyPolicy.isProtectedBundleId("com.opa334.trollstore"), "trollstore exact")
check(AppSafetyPolicy.isProtectedBundleId("com.opa334.trollstore.daemon"), "trollstore prefix")
check(!AppSafetyPolicy.isProtectedBundleId("com.tencent.xin"), "normal third-party bundle id not protected")

// 2. 容器路径与已装侧判定
check(AppSafetyPolicy.isUserContainerBundlePath("/private/var/containers/Bundle/Application/ABCD-1234/App.app"), "valid container path")
check(!AppSafetyPolicy.isUserContainerBundlePath("/System/Applications/Preferences.app"), "system applications path rejected")
check(!AppSafetyPolicy.isUserContainerBundlePath("/Applications/MobileSafari.app"), "slash applications path rejected")
check(!AppSafetyPolicy.isUserContainerBundlePath("/private/var/containers/Bundle/Application/../../foo"), "dotdot path rejected")
check(!AppSafetyPolicy.isUserContainerBundlePath(""), "empty path rejected fail-closed")

let sysCheck = AppSafetyPolicy.isProtectedInstalledTarget(bundleId: "com.example.fake", isSystem: false, bundlePath: "/System/Applications/Foo.app")
check(sysCheck, "spoofed non-apple bundle id at system path still protected")
let appTypeCheck = AppSafetyPolicy.isProtectedInstalledTarget(bundleId: "com.example.app", isSystem: true, bundlePath: "/private/var/containers/Bundle/Application/ABC/App.app")
check(appTypeCheck, "isSystem true blocks even in container path")
let userOK = AppSafetyPolicy.isProtectedInstalledTarget(bundleId: "com.example.app", isSystem: false, bundlePath: "/private/var/containers/Bundle/Application/ABC/App.app")
check(!userOK, "normal user app allowed")

// 3. 171 force 核验
check(!AppSafetyPolicy.evaluateForceInstall(bundleId: "com.apple.mobilesafari", installedCandidates: [(isSystem: false, path: "/private/var/containers/Bundle/Application/X/App.app")]).allowed, "force rejected for com.apple even fake path")
check(!AppSafetyPolicy.evaluateForceInstall(bundleId: "com.example.app", installedCandidates: []).allowed, "force rejected when not found in installed list")
check(!AppSafetyPolicy.evaluateForceInstall(bundleId: "com.example.app", installedCandidates: [(isSystem: true, path: "/System/Applications/App.app")]).allowed, "force rejected for system path candidate")
check(AppSafetyPolicy.evaluateForceInstall(bundleId: "com.example.app", installedCandidates: [(isSystem: false, path: "/private/var/containers/Bundle/Application/ABC/App.app")]).allowed, "force allowed for verified user app")

// 4. 安装成功与 178 恢复
check(AppSafetyPolicy.isInstallSuccess(exitCode: 0), "exit 0 is success")
check(!AppSafetyPolicy.isInstallSuccess(exitCode: 182), "exit 182 not success")
check(!AppSafetyPolicy.isInstallSuccess(exitCode: 184), "exit 184 not success")
check(AppSafetyPolicy.shouldAutoRecoverFrom178(exitCode: 178, isRecoveryAttempt: false), "first 178 triggers auto recovery")
check(!AppSafetyPolicy.shouldAutoRecoverFrom178(exitCode: 178, isRecoveryAttempt: true), "second 178 during recovery does not loop")
check(!AppSafetyPolicy.shouldAutoRecoverFrom178(exitCode: 171, isRecoveryAttempt: false), "171 never triggers 178 recovery")

// 5. 磁盘预算
let GiB: UInt64 = 1024 * 1024 * 1024
let MiB: UInt64 = 1024 * 1024
check(AppSafetyPolicy.safetyReserveBytes(totalVolumeBytes: 64 * GiB) == 8 * GiB, "64GiB disk floor is 8GiB")
check(AppSafetyPolicy.safetyReserveBytes(totalVolumeBytes: 256 * GiB) == 25 * GiB + 614 * MiB + 22 * 1024 * 1024 || AppSafetyPolicy.safetyReserveBytes(totalVolumeBytes: 256 * GiB) == 256 * GiB / 10, "256GiB floor is 10%")
if let b = AppSafetyPolicy.conversionDiskBudget(inputBytes: 10 * MiB, totalVolumeBytes: 128 * GiB) {
    check(b.safetyReserveBytes == 128 * GiB / 10, "conversion budget reserve 12.8GiB for 128GiB volume")
    check(b.requiredFreeBytes == b.peakNeedBytes + b.safetyReserveBytes, "required free = peak + floor")
    check(AppSafetyPolicy.hasSufficientConversionSpace(inputBytes: 10 * MiB, freeBytes: b.requiredFreeBytes, totalVolumeBytes: 128 * GiB), "exact boundary enough")
    check(!AppSafetyPolicy.hasSufficientConversionSpace(inputBytes: 10 * MiB, freeBytes: b.requiredFreeBytes - 1, totalVolumeBytes: 128 * GiB), "one byte below rejected")
}
check(!AppSafetyPolicy.hasSufficientConversionSpace(inputBytes: UInt64.max, freeBytes: UInt64.max, totalVolumeBytes: 256 * GiB), "overflow input rejected")
check(!AppSafetyPolicy.hasSufficientInstallSpace(inputBytes: 100 * MiB, freeBytes: 8 * GiB, totalVolumeBytes: 64 * GiB), "install space requires reserve + install peak")

// 6. 高危扩展
check(AppSafetyPolicy.isHighRiskExtensionPoint("com.apple.keyboard-service"), "keyboard high risk")
check(AppSafetyPolicy.isHighRiskExtensionPoint("com.apple.fileprovider-nonui"), "fileprovider high risk")
check(AppSafetyPolicy.isHighRiskExtensionPoint("com.apple.networkextension.packet-tunnel"), "network extension high risk")
check(AppSafetyPolicy.isHighRiskExtensionPoint("com.apple.authentication-services-credential-provider"), "credential high risk")
check(AppSafetyPolicy.isHighRiskExtensionPoint("com.apple.identitylookup.message-filter"), "identitylookup high risk")
check(!AppSafetyPolicy.isHighRiskExtensionPoint("com.apple.usernotifications.service"), "notification service not high risk")
check(!AppSafetyPolicy.isHighRiskExtensionPoint("com.apple.share-services"), "share extension not high risk")

// 7. 引擎版本与归档路径
check(AppSafetyPolicy.isSafeEngineVersion("0.6.10"), "valid engine version 0.6.10")
check(AppSafetyPolicy.isSafeEngineVersion("1.2"), "valid engine version 1.2")
check(!AppSafetyPolicy.isSafeEngineVersion("../../Documents"), "path traversal version rejected")
check(!AppSafetyPolicy.isSafeEngineVersion("1.0/../../etc"), "version with slash rejected")
check(!AppSafetyPolicy.isSafeEngineVersion("0.6.10; rm -rf"), "version with shell chars rejected")
check(!AppSafetyPolicy.isSafeEngineVersion(""), "empty version rejected")

check(AppSafetyPolicy.isSafeArchiveEntryName("./usr/lib/libfoo.dylib"), "deb ./usr path safe")
check(!AppSafetyPolicy.isSafeArchiveEntryName("../evil"), "../evil rejected")
check(!AppSafetyPolicy.isSafeArchiveEntryName("./a/../evil"), "nested .. rejected")
check(!AppSafetyPolicy.isSafeArchiveEntryName("/etc/passwd"), "absolute rejected")
check(!AppSafetyPolicy.isSafeArchiveEntryName("a\\b\\evil"), "backslash rejected")
check(!AppSafetyPolicy.isSafeArchiveEntryName("C:evil"), "drive letter colon rejected")
check(!AppSafetyPolicy.isSafeArchiveEntryName("a\0b"), "NUL byte in swift string rejected")

check(AppSafetyPolicy.isSafeArchiveSymlinkTarget("libFoo.dylib", entryName: "Frameworks/Current"), "internal relative symlink allowed")
check(AppSafetyPolicy.isSafeArchiveSymlinkTarget("../B/lib.dylib", entryName: "A/link"), "sibling relative symlink within root allowed")
check(!AppSafetyPolicy.isSafeArchiveSymlinkTarget("/etc/passwd", entryName: "A/link"), "absolute symlink target rejected")
check(!AppSafetyPolicy.isSafeArchiveSymlinkTarget("../../../etc/passwd", entryName: "A/link"), "escaping symlink target rejected")
check(!AppSafetyPolicy.isSafeArchiveSymlinkTarget("..", entryName: "linkAtRoot"), "root link to parent rejected")

print("AppSafetyPolicy tests: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
