# WhaleCompat（小鲸兼容）模块接口与边界契约 v1

> 本文件是全工程**唯一接口真源**。各并行模块必须严格遵守此处约定的文件路径、类名、方法签名、JSON 字段名和退出码；需要扩展时只能新增可选字段，不得改名或改类型。
> 开源协议：全工程 GPL-3.0。严禁内置/打包/分发 Muse、MuseCompat、MusePlus、LCSign 任何专有文件、文案或 `.lcres`；LowerInstall 零代码搬运。
> 目标真机：iPhone 15 Pro（arm64e）/ iOS 17.0 / TrollStore 2.x；同时兼容 iOS 16.x / 16.7 RC 宿主。外壳部署目标 `15.0`，所有随包二进制 `LC_BUILD_VERSION.minos <= 15.0`（Encore 模式运行时限制宿主 iOS >= 16.0）。

## 0. 基本信息与固定常量

- 项目根目录：`/home/user/Doubao/chats/38463011080414466/WhaleCompat`
- App Bundle ID：`dev.whalecompat.app`
- App 英文标识：`WhaleCompat`，界面中文品牌名：`小鲸兼容`
- 版本：`1.0.0`（build `1`）
- 上游固定版本：
  - Encore-Lite commit：`21b9b75374254f456eb44e32f0ff9b6282a5fef8`（0.6.10）
  - TrollStore commit（2.1.1，MIT）：`88424f683b2a08f34a3f88985f790f97d84ce1df`
  - zsign（MIT，https://github.com/zhlynn/zsign ，分支 `master`）：构建脚本拉取时锁定 commit 并记录到 `Vendor/UPSTREAM-PINS.json`
- 本机只读参考仓库（**不得修改或清理这些目录**）：
  - `REF=/home/user/.doubao/agent_mode/workspace/.sessions/38463011080414466/agents/o_000HXnBUA7c/scratch/repos`
  - `$REF/Encore-Lite`（HEAD `21b9b75374254f456eb44e32f0ff9b6282a5fef8`）
  - `$REF/TrollStore`（`88424f683b2a08f34a3f88985f790f97d84ce1df`）
  - `$REF/EncoreTroll`、`$REF/Valkyrie`、`$REF/lowerinstall`
  - 工具链可能安装在 `/home/user/toolchains/`（Swift、clang-14/lld-14）；系统自带 `g++ 11`、`python3`、`cmake`、`ninja`、`go`。

## 1. 文件归属（严禁越界改他人文件）

| 负责人角色 | 独占写入路径 | 不得触碰 |
|---|---|---|
| **CoreKit 内核** | `Sources/CoreKit/**`、`Sources/CoreBridge/**`、`Sources/Plugins/**`、`Tests/corekit/**` | `Sources/App/**`、`Sources/Engine/**`、`Sources/RootBridge/**`、`Scripts/*.sh` 等根级脚本 |
| **Patcher 引擎** | `Sources/Patcher/**`、`Scripts/patcher/**`、`Tests/patcher/**` | 上游参考克隆 `$REF/**`（只能复制到 `/tmp` 或自己 scratch 后打补丁测试） |
| **RootBridge 安装层** | `Sources/RootBridge/**`、`Sources/Helper/**`、`Scripts/roothelper/**`、`Tests/rootbridge/**` | 同上 |
| **Engine 纯 Swift 逻辑** | `Sources/Engine/**`、`Tests/swift/**` | 不得在 `Sources/Engine/` 中 `import SwiftUI`、`UIKit`、`Darwin` 私有 API（只允许 `Foundation`，保证可在 Linux Swift 编译跑测试） |
| **SwiftUI 外壳 UI** | `Sources/App/**` | 只能调用 `WhaleCore.h`（ObjC）和 `RootBridge.swift` / `Sources/Engine` 公开接口 |
| **Build/CI/文档** | 根目录 `project.yml`、`Makefile`、`LICENSE`、`THIRD_PARTY_NOTICES.md`、`README.md`、`安装与使用说明.md`、`架构与构建说明.md`、`.gitignore`、`.github/**`、`Scripts/*.sh`、`Scripts/*.py`（仅顶层文件）、`Tests/integration/**` | 不得改写 `Scripts/patcher/`、`Scripts/roothelper/` 子目录内文件（调用即可） |

## 2. CoreBridge 对 Swift 暴露的 ObjC 接口

文件：`Sources/CoreBridge/WhaleCore.h`（纯 ObjC，Swift 通过 Bridging Header 直接调用；内部实现 `WhaleCore.mm` 可桥接 C++ CoreKit）。所有方法线程安全或内部加锁，耗时操作由调用方放到后台队列。

```objc
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface WCProgressEvent : NSObject
@property (nonatomic, copy) NSString *type;       // "stage" | "log" | "progress" | "error" | "done"
@property (nonatomic, copy) NSString *stage;      // "unpack"|"encore"|"inject"|"minos"|"sign"|"verify"|"package"|"done"
@property (nonatomic) NSInteger percent;          // 0-100
@property (nonatomic, copy) NSString *message;
@property (nonatomic) NSInteger code;             // 错误码，0 表示无
@end

typedef void (^WCProgressHandler)(WCProgressEvent *event);

@interface WhaleCore : NSObject
// 失败时返回 @{@"ok": @NO, @"error": @"中文原因"}；成功时返回含 @"ok": @YES 的字典
+ (NSDictionary *)probeIPA:(NSString *)ipaPath;
+ (NSDictionary *)probeBinary:(NSString *)path;
+ (NSDictionary *)inspectPlugin:(NSString *)pluginPath; // 支持 .dylib/.framework/.deb/插件包.zip

// 解 deb 提取自包含 dylib/framework（绝不执行任何脚本），返回 @{@"ok":@YES, @"pluginDir":..., @"items":@[...] } 并落盘到 outDir/<sha8>/
+ (NSDictionary *)extractDebPlugin:(NSString *)debPath toDirectory:(NSString *)outDir;
// 导入开放插件包（zip + plugin.json），安全解压（防 zip-slip）并校验，返回 @{@"ok":@YES, @"manifest":..., @"pluginDir":...}
+ (NSDictionary *)importPluginPackage:(NSString *)zipPath toDirectory:(NSString *)outDir;
// 将 WhaleSimConfig.plist 等配置写入注入暂存并执行完整转换流水线（异步由 UI 调度，内部同步阻塞返回结果）
+ (BOOL)runConversionWithInput:(NSString *)inputIPA
                      workDir:(NSString *)workDir
                    outputIPA:(NSString *)outputIPA
                     planJSON:(NSString *)planJSON
                     progress:(nullable WCProgressHandler)progress
                       result:(NSDictionary * _Nullable * _Nullable)result;
+ (void)cancelCurrentConversion;
// 离线硬门禁：签名 blob 结构、所有 Mach-O 已签、CodeResources 哈希全匹配、entitlements 可解析、LC_LOAD/rpath 展开可解析
+ (NSDictionary *)validateIPA:(NSString *)ipaPath;
+ (NSString *)sha256OfFile:(NSString *)path;
@end
NS_ASSUME_NONNULL_END
```

## 3. JSON Schema 约定

### 3.1 `probeIPA:` 返回字典（对应 Swift `IPAProbeReport: Codable`）

所有 Swift 侧解码必须对可选字段给默认值（用自定义 `init(from:)` 或 optional），保证向后兼容。

```json
{
  "ok": true,
  "ipaPath": "/path/a.ipa",
  "sizeBytes": 12345678,
  "sha256": "...",
  "bundleId": "com.example.app",
  "executable": "Example",
  "displayName": "Example",
  "version": "1.2.3",
  "build": "45",
  "minOSPlist": "18.0",
  "minOSMachOMax": "18.0",
  "sdkVersion": "18.2",
  "machOMinOSList": [{"path": "Payload/Example.app/Example", "minOS": "18.0", "sdk": "18.2", "archs": ["arm64"]}],
  "cryptidCount": 0,
  "encryptedFiles": [],
  "archs": ["arm64"],
  "isAppleApp": false,
  "alreadyConverted": false,
  "loadCommandFreeSpaceMain": 8192,
  "mainDependencies": ["@rpath/Foo.framework/Foo", "/usr/lib/libswiftCore.dylib"],
  "extensions": [{"path": "PlugIns/Note.appex", "bundleId": "com.example.app.note", "kind": "notification-service", "minOS": "18.0", "pointIdentifier": "com.apple.usernotifications.service"}],
  "embeddedFrameworks": ["Foo.framework"],
  "featureFlags": {"observation": true, "synchronization": false, "concurrency": true, "swiftui": true, "storeKit": false, "eventKit": false, "appIntents": false, "activityKit": false, "hoverStyle": false, "liquidGlass": false},
  "highRiskSymbols": ["_...symbol..."],
  "rpathMain": ["@executable_path/Frameworks"]
}
```

### 3.2 `planJSON`（C++ `runConversion` 消费的字段；Swift 侧 `CompatibilityPlan` 编码或显式序列化成此格式）

由 UI 层调用 `CompatibilityPlan.conversionPlanJSON(...)`（Engine 模块提供该静态方法，参数包含插件文件路径映射和引擎包路径）生成如下 JSON 字符串：

```json
{
  "schemaVersion": 1,
  "mode": "encore",
  "targetMinOS": "17.0",
  "modifyMachOMinOS": true,
  "allowExperimentalHighMinOS": false,
  "enginePackPath": "/abs/path/EnginePack",
  "patchHelperPath": "/abs/path/in/bundle/patch-helper",
  "workSubdirName": "convert-work",
  "bundleIdStrategy": {"mode": "keep", "newBundleId": ""},
  "extensionPolicy": {"unknownExtension": "remove"},
  "entitlements": {"stripGetTaskAllow": true, "stripPlatformApplication": true, "stripRunUnsignedCode": true, "stripRestrictedIOS15": true, "stripDebugEntitlements": false},
  "rpathAdds": ["@executable_path/Frameworks", "@executable_path/../../Frameworks"],
  "injections": [
    {
      "pluginId": "uuid-or-builtin",
      "sourcePath": "/abs/path/lib.dylib",
      "sha256": "...",
      "kind": "dylib",
      "targets": ["main", "appex:PlugIns/Note.appex", "framework:Frameworks/Foo.framework/Foo"],
      "weak": false,
      "order": 0,
      "simConfig": null
    }
  ]
}
```

`targets` 取值规则：
- `"main"`：主可执行文件（LC_LOAD 写在主二进制上）
- `"appex:<相对 .appex 路径>"`：该扩展主二进制
- `"framework:<Frameworks 下可执行文件相对 app 根的路径>"`：注入到该内嵌 framework 二进制

C++ 执行顺序铁律：
1. 磁盘预检（`>= size * 3.5 + 500MB`，注意注入场景也需留空间）→ 2. 解包（安全 zip，保留权限位）→ 3. `cryptid` 全文件扫描，非 0 立即报 `errorCode=22` → 4. 若 `mode=="encore" || mode=="hybrid"`：spawn `patchHelperPath convert <appDirOrIpa> ...` 走 Encore `makeStandalone`（详见 §5），产出中间 `.app` → 5. **Encore 完成后**再执行用户 `injections`（按 `order` 排序，同 order 按数组顺序）：复制 dylib/framework（`.deb` 由上层先解包成 dylib 后传入 `sourcePath`）、写 `LC_LOAD_DYLIB` / `LC_LOAD_WEAK_DYLIB`、自动补 `LC_RPATH`（主程序确保 `@executable_path/Frameworks`；扩展确保 `@executable_path/../../Frameworks` 或本地 framework）、若 `simConfig != null` 则将 `simConfig` 序列化为 `Frameworks/WhaleSimConfig.plist`（所有 WhaleSim 共享一份聚合 plist，若不同插件不同参数可在子目录放各自配置，约定 WhaleSim 读 `Frameworks/WhaleSimConfig.plist`）→ 6. Bundle ID 策略（`keep` 或 `sibling` 时主 App + 所有 appex 联动改 `CFBundleIdentifier`，必要时重写 entitlements 的 application-identifier 后缀）→ 7. 统一 minOS（改所有保留 Mach-O 的 `LC_BUILD_VERSION` / `LC_VERSION_MIN_IPHONEOS` 的 minos 字段与 plist，保留 `EncoreMinimumOSVersion`）→ 8. 删除所有 `_CodeSignature`、`SC_Info`、旧 `embedded.mobileprovision`（除非调用方显式保留）→ 9. entitlements 清洗（目标 App **绝不添加** `no-sandbox`/`persona-mgmt`/`platform-application`，默认剔除 `get-task-allow`、`run-unsigned-code`、iOS15 禁授三件套 `com.apple.private.cs.debugger`/`dynamic-codesigning`/`com.apple.private.skip-library-validation`，`platform-application` 按选项剔除）→ 10. 先内后外签名（dylib/framework 二进制 → appex 内部 → appex 主二进制 → 主 App 其他 Mach-O → 主二进制），使用内嵌 ad-hoc 签名器生成 CodeDirectory + entitlements slot + CodeResources v2（plist XML），并支持外部 `ldid` 路径覆盖 → 11. 运行离线硬门禁自检 → 12. 流式打 zip（`Payload/...`，保留 Unix mode 0755/0644）到 `output.tmp.ipa` 后原子 rename，所有产出文件 chmod 0644 / 目录 0755（若当前进程 euid==0 则 chown 501:501），写 `result.json`。
- `mode=="directInject"` 跳过步骤 4。
- `mode=="encore"` 若 `injections` 为空也走相同签名/验证/打包收尾。

### 3.3 `validateIPA:` 返回

```json
{"ok": true, "passed": true, "machOCount": 12, "signedMachOCount": 12, "checks": [{"name": "codeResourcesExact", "passed": true, "detail": "..."}], "errors": [], "warnings": []}
```

### 3.4 `inspectPlugin:` 返回

```json
{"ok": true, "kind": "dylib", "name": "Foo.dylib", "sha256": "...", "sizeBytes": 123, "archs": ["arm64"], "minOS": "15.0", "linkedLibs": ["..."], "usesSubstrate": false, "usesElleKit": false, "requiresJailbreak": false, "rpaths": ["..."], "behaviorTags": ["versionSimulation", "hoverStyle", "eventKit", "swiftCompat"], "methodTargets": ["setHoverStyle:", "operatingSystemVersion"], "warnings": []}
```
- `behaviorTags` 供推荐引擎检测冲突（如两个插件同时有 `"hoverStyle"` 或 `"versionSimulation"` 时给出重叠提示与推荐顺序）。可通过扫描 `__TEXT,__objc_methname` 字符串检测 `setHoverStyle:`、`operatingSystemVersion`、`requestFullAccessToRemindersWithCompletion:` 等。

## 4. RootBridge 对 Swift 暴露的公开 API

文件：`Sources/RootBridge/RootBridge.swift`（以及同目录 ObjC 辅助 `WCSubprocess.h/.m`）。UI 通过 `RootBridge.shared` 使用：

```swift
import Foundation
import UIKit

public struct WCInstalledApp: Codable, Identifiable {
    public var id: String { bundleId }
    public var bundleId: String
    public var name: String
    public var version: String
    public var build: String
    public var path: String
    public var minOS: String
    public var isTrollStore: Bool
    public var isEncrypted: Bool
    public var isSystem: Bool
    public var sizeBytes: Int64
}

public struct WCCommandResult {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let humanMessage: String
    public let rawJSON: [String: Any]
    public var succeeded: Bool { exitCode == 0 }
}

public struct WCSelfTestItem: Codable, Identifiable {
    public var id: String
    public var title: String
    public var level: String   // "green" | "yellow" | "red"
    public var detail: String
    public var fixHint: String
}

public struct WCSelfTestReport: Codable {
    public var hostOSVersion: String
    public var deviceModel: String
    public var trollStoreVersion: String
    public var items: [WCSelfTestItem]
    public var overallLevel: String // "green" | "yellow" | "red"
    public var generatedAt: String
}

public final class RootBridge {
    public static let shared: RootBridge
    public func findBundledExecutable(_ name: String) -> String?   // 在 Bundle.main 根目录查找并检查可执行权限与 Mach-O minOS<=宿主
    public func runCommand(executable: String, arguments: [String], rootPersona: Bool, environment: [String: String]?, timeout: TimeInterval, onOutput: ((String) -> Void)?) -> WCCommandResult
    public func runCommandAsync(executable: String, arguments: [String], rootPersona: Bool, environment: [String: String]?, onProgress: @escaping (String) -> Void, completion: @escaping (WCCommandResult) -> Void) -> UUID // 返回 taskToken 用于取消
    public func cancelCommand(token: UUID)
    // 三级安装：1) 自编译 install-helper persona root 直装（退出码映射官方 RootHelper）2) apple-magnifier://install?url= 3) UIDocumentInteractionController 打开方式
    public func installIPA(at path: String, force: Bool, completion: @escaping (WCCommandResult) -> Void)
    public func installViaURLScheme(ipaPath: String) -> Bool
    public func openInTrollStore(ipaPath: String) -> Bool
    public func shareFile(at path: String, from viewController: UIViewController?)
    public func uninstallApp(bundleId: String, completion: @escaping (WCCommandResult) -> Void)
    public func listInstalledApps() -> [WCInstalledApp]
    public func extractInstalledApp(bundleId: String, toIpaPath: String) -> WCCommandResult // 仅未加密，加密返回明确错误码 180
    public func trollStoreVersion() -> String?
    public func runSelfTest(patchHelperPath: String?, enginePackPath: String?, engineSHAOK: Bool) -> WCSelfTestReport
}
```

安装退出码映射（已逐行核对官方 TrollStore 2.1.1 `RootHelper/main.m` commit `88424f6...`，详见 `Sources/Helper/docs/roothelper-exit-codes.md`）：
- `0` 成功；`-1` 非 root/参数异常；`166` IPA 不可读；`167` 无 Payload/*.app；`168` 解压失败；`170` 容器创建失败；`171` 同 bundleId 非巨魔 App 冲突（首次不自动 `force`，用户确认后再 force）；`172` 缺 Info.plist；`173`/`175` ldid 异常；`174` 主二进制缺失；`179` 保留 bundleId；`180` 主二进制仍 FairPlay 加密；`181` LS 注册失败；`183` 开发者模式 arm 致命失败；`185` CoreTrust bypass 失败。
- `182`（开发者模式需开启但安装 arm 流程已完成）、`184` 对应的 `install` 返回 `184`（存在额外加密二进制但已安装）属**非致命警告**：进程退出码非 0，但安装已生效，UI 展示警告文案与后续处理入口。
- 官方命令语法：`install [force] [installd] [skip-uicache] <ipaPath>`（IPA 始终最后一个参数）、`uninstall [custom] <bundleId>`。
- 同时兼容 TrollStore 1.x `trollstorehelper` 与 2.x `RootHelper`：先探测本机 RootHelper/子命令支持，不支持某参数时降级不带可选参数重试。

## 5. Patcher / Engine Pack 契约

`patch-helper` 独立可执行文件，位于 `.app` 包根（`Payload/WhaleCompat.app/patch-helper`）：

- `patch-helper version` → stdout 单行 JSON：`{"helperApi":1,"upstreamCommit":"21b9b753...","supportedHosts":"16.x,17.0-17.3","modes":["convert"]}`
- `patch-helper convert <inputIPA> <outputIPA> --engine-dir <EnginePackDir> [--allow-high-minos] [--json]`：
  - 内部走上游 `makeStandalone`（资源从 `--engine-dir` 读取，按宿主 iOS 版本选择：宿主 iOS 16.x 读 `<EnginePackDir>/data` 与 `<EnginePackDir>/libraries`；宿主 iOS 17.x 读 `<EnginePackDir>/<major>.<minor>/data` 与 `.../libraries`，缺对应小版本目录时明确报错码 `24`，不静默用错版本库）。
  - 默认仍保留对 `MinimumOSVersion >= 26` 的安全提示，只有传 CLI 参数 `--allow-high-minos`（对应 plan 中 `allowExperimentalHighMinOS`）才放行；`cryptid != 0` 一律拒绝退出码 `22`；非支持宿主退出码 `21`；宿主小版本资源缺失 `24`；Apple 自家应用 `25`；`--engine-dir` 缺失/无效 `26`；输入/参数错误 `2`；一般异常 `1`。
  - `--json` 时 stdout 输出 NDJSON 行 `{"event":"log"|"stage","message":"..."}`，结束写结果行 `{"event":"done","success":true,"output":"..."}`；非 JSON 模式保持人类可读日志。
- 资源目录 Engine Pack 结构（在 App 内路径 `Bundle.main/EnginePack` 或用户切换后的 `Application Support/Engines/<id>/`）：
  - `manifest.json`：`{"schemaVersion":1,"engineId":"encore-0.6.10","version":"0.6.10","upstreamCommit":"21b9b753...","debVersion":"0.6.10","debSHA256":"...","arch":"iphoneos-arm64","helperApiMin":1,"helperApiMax":1,"files":{"libraries/EncoreApps16.dylib":"<sha256>", ...}}`
  - `data/`（catalog.tsv, forced.txt, split-overlays.txt, licenses 等官方 deb `usr/share/encore-lite` 内容）、`libraries/`（官方 deb `usr/lib/encore-lite` 库 + 根目录需要的 EncoreApps16.dylib 等，由打包脚本按上游 patcher 读取路径精确布置）、`17.0/`、`17.1/`、`17.2/`、`17.3/`（各含 `data/`、`libraries/`，对应官方 deb `usr/lib/encore-lite/<17.x>/` 或上游实际目录布局——Patcher 负责人必须打开上游 `main.mm` 和官方 deb 实际路径核对映射，并在代码里写清 `trollSystemResource` 期望的布局）。
  - Patcher 负责人额外提供 `Scripts/patcher/fetch_engine_pack.py`：从 `https://repo.px86.dev/Packages` 解析指定架构（默认 `iphoneos-arm64`，因为 arm64 进程可跑且宿主 17.0 通用）和版本的 deb `Filename`/`SHA256`，下载时校验 SHA-256（不匹配立即删除报错），支持 `--deb-file` 本地 deb 导入，支持断点续传 `Range` 请求（服务器不支持时回退整下），解 deb `data.tar.*` 生成上述目录与 `manifest.json` 及逐文件 SHA-256。默认目标资源版本固定 **`0.6.10`**（与 patcher 源码 commit 严格同源配套，修正 EncoreTroll 0.5.5+0.6.9 混搭）。同时支持 `--version 0.6.9` 用于多版本并存测试。
  - 补丁管理：提交 `Sources/Patcher/patches/*.patch`（或 Python 源码变换脚本 `Sources/Patcher/apply_patch.py <upstream_dir>`，要求幂等、可校验失败时报清晰错误，附 `Tests/patcher/test_patch.py` 对本机 `$REF/Encore-Lite` 的**临时副本**运行并验证补丁后关键函数/退出码逻辑存在、对纯 C++ 文件用 `g++ -std=c++17 -fsyntax-only` 验证不破坏 C++ 语法）。

## 6. Engine 纯 Swift 层公开类型（UI 直接调用）

全部位于 `Sources/Engine/`，只 `import Foundation`：

- `IPAProbeReport: Codable`：与 §3.1 对齐（提供 `static func from(dictionary: [String: Any]) throws -> IPAProbeReport` 便利构造，减少字典解析错漏）。
- `PluginItem: Codable, Identifiable`：`id`（uuid string）、`name`、`filePath`（当前本机插件库中的路径）、`sha256`、`kind`（dylib/framework/deb/package）、`sizeBytes`、`archs:[String]`、`minOS:String`、`linkedLibs:[String]`、`usesSubstrate:Bool`、`usesElleKit:Bool`、`requiresJailbreak:Bool`、`behaviorTags:[String]`、`methodTargets:[String]`、`isBuiltin:Bool`、`notes:String`。提供 `init(fromPluginProbeDict: [String: Any], filePath: String, id: String?)`。
- `CompatibilityPlan: Codable`（字段见 §3.2 对应 Swift 模型 + 推荐解释字段）：
  - `mode: ConversionMode`（`.encore`, `.directInject`, `.hybrid`；rawValue 分别为 `"encore"`,`"directInject"`,`"hybrid"`）
  - `targetMinOS: String`、`modifyMachOMinOS: Bool`、`allowExperimentalHighMinOS: Bool`
  - `plugins: [PlannedPlugin]`（含 `pluginId`、`pluginName`、`sourcePath`、`sha256`、`kind`、`targets:[String]`、`weak:Bool`、`order:Int`、`simConfig:[String:String]?`）
  - `bundleIdMode: String`（`"keep"`/`"sibling"`）、`siblingBundleId: String?`
  - `unknownExtensionPolicy: String`（`"remove"`/`"keep"`）
  - `stripGetTaskAllow: Bool`、`stripPlatformApplication: Bool`、`stripRunUnsignedCode: Bool`、`stripRestrictedIOS15: Bool`
  - `rpathAdds: [String]`
  - `recommendedInstallStrategy: String`（`"directInstall"` / `"trySiblingFirst"` / `"exportOnly"`）
  - `estimatedDiskBytes: Int64`、`estimatedPeakMemoryMB: Int`
  - `reasons: [PlanReason]`（`title`, `detail`, `confidence: Double`, `severity: String`（`"info"`/`"good"`/`"warn"`/`"risk"`））
  - `warnings: [String]`
  - `fallbackChain: [FallbackStep]`（`title`, `reason`, `overridesJSON: String`）
  - `confidence: Double`（0–1）
  - `func toCorePlanJSON(pluginPathResolver: [String: String], enginePackPath: String, patchHelperPath: String, workSubdirName: String) throws -> String`（产出 §3.2 JSON）
  - `static func recommend(report: IPAProbeReport, plugins: [PluginItem], preferences: UserPreferences, archive: CompatibilityArchive) -> CompatibilityPlan`
- `UserPreferences: Codable`（默认静态值 `UserPreferences.standard(forHostOS:)`）：全自动模式 `autoPilotEnabled`（默认 true，零配置一键跑推荐计划+直装）、宿主 iOS 版本、目标 minOS 覆盖（nil 默认）、是否允许实验性 minOS>=26、默认是否先分身试跑（`siblingFirstForLowConfidence` 默认 true：当计划置信度 <0.65 且非全自动覆盖模式时建议先试分身，用户开启“全自动直接正式覆盖”则直接正式安装）。
- `CompatibilityArchive`：本地已知 App 档案与规则库（内置通用规则：基于 bundle id 后缀/名称关键词/featureFlags 的规则，如含 `com.facebook.hatch` 或 `featureFlags.eventKit/hoverStyle` 时推荐轻量/混合并提示版本模拟；含 Observation/Synchronization 缺口时推荐 Encore/混合；minOS>=26 默认混合或实验 Encore 提示等），以及用户本机实测反馈读写（`recordOutcome(bundleId:versionKey:mode:pluginSHA256s:success:note:)` 存 JSON，下次推荐时优先采用本机已验证成功配方）。数据文件放 App 沙盒 `Application Support/Archive/local_archive.json`。
- `TaskStateMachine`：任务状态枚举（字符串 rawValue 与文档一致：`IDLE, IMPORTED, PREFLIGHT, PLAN_READY, QUEUED, UNPACK, ENCORE_PATCH, PLUGIN_INJECT, MINOS_SYNC, CLEAN_OLD_SIG, SIGN, VERIFY_SIG, PACKAGE, PACKAGE_READY, INSTALLING, VERIFYING_INSTALL, SUCCEEDED, CANCELLING, CANCELLED, FAILED, INTERRUPTED`），`canTransition(from:to:) -> Bool`、`transition(...)` 非法迁移抛错、`persist(to:) throws` 原子写 `state.json`、`recoverAtLaunch(directory:) -> [PersistedTaskState]` 把非终态恢复为 `INTERRUPTED`。
- `CrashIPSAnalyzer`：`analyze(fileURL:) -> CrashDiagnosis`（解析 Apple `.ips`：第一行 JSON 元数据 + 第二行起 JSON 正文，容错提取 `terminationReasons`/`termination`/`exception`/`faultingThread` 线程 frames 的 `imageName`/`symbol`、队列名 `queue`/`dispatch_queue_label` 中的 `encore:` note 以及二进制字符串形式的 `Library not loaded:`、`Symbol not found:`、`Library missing`）；`CrashDiagnosis` 含 `category`（`missingLibrary`/`missingSymbol`/`amfiCodesign`/`swiftRuntime`/`encoreQueueNote`/`watchdogTimeout`/`jetsamMemory`/`unknown`）、`summaryZH`、`detailZH`、`matchedLibraryOrSymbol: String?`、`suggestedRepair: RepairAction`（枚举：`switchToHybrid`、`enableStrongerRPath`、`stripProblemPlugin(pluginHint:)`、`cleanResignRetry`、`rollbackBaseline`、`switchEngineVersion`、`openJailbreakNote`，含中文按钮标题）；`static func redactedDiagnosticBundle(...)` 支持脱敏文本生成。
- `EnginePackManifest: Codable` 与 `EnginePackValidator.validate(manifestPath:helperApiVersion:) -> EnginePackValidationResult`（检查 schemaVersion、helperApiMin<=1<=helperApiMax、必需文件存在及 SHA-256 匹配——SHA256 可用纯 Swift 实现避免 CryptoKit 平台差异，或用 FileHandle 分块 + 自带 SHA256 实现，确保 Linux Swift 可跑；校验 `libraries/EncoreApps16.dylib` 存在）。
- `HistoryStore`：JSON 文件索引 `history.json`（原子写），记录 `HistoryEntry`（id、bundleId、name、inputSHA256、outputSHA256、mode、engineId、pluginSHA256s、planJSON、startedAt、durationSec、status、installExitCode、outputIPAPath、logFilePath、note），支持增删查、按 bundleId 筛选、`lastSuccessfulPlan(forBundleId:)`。

## 7. 内置自研 WhaleSim 插件契约

- 源码位于 `Sources/Plugins/WhaleSim/WhaleSim.m`（纯 ObjC，不链 Substrate/ElleKit）。
- 由构建脚本编译成 `WhaleSim.dylib`（**fat arm64 + arm64e**，`minos 15.0`），随 App 放在 `Payload/WhaleCompat.app/BuiltinPlugins/WhaleSim/WhaleSim.dylib` 与同目录 `plugin.json`（开放插件包清单，标明 `"builtinWhaleSim": true`、`"behaviorTags": ["versionSimulation"]`）。
- 运行时行为：构造函数 `__attribute__((constructor))` 中用 `NSBundle` 定位自身所在 `Frameworks` 目录（`@executable_path/Frameworks/WhaleSimConfig.plist` 对主进程有效；对扩展进程用 `dladdr` 取自身 `WhaleSim.dylib` 路径再往上一级 `Frameworks/WhaleSimConfig.plist` 最准，用 `dladdr` 实现！），读取 `Enabled`(bool)、`Version`(string 如 `17.4`)、`Build`(string 可空)、`Model`(string 可空)、`DeviceName`(string 可空)、`Idiom`(integer 可空)，仅当 `Enabled=YES` 时用 `method_setImplementation` 替换 `NSProcessInfo operatingSystemVersion` / `operatingSystemVersionString` / `isOperatingSystemAtLeastVersion:` 与 `UIDevice systemVersion`（以及 `Model` 非空时的 `model`，`DeviceName` 非空时的 `name`）。原 IMP 保存，默认关闭时零副作用直接 return。输出一行 `os_log` 或 `NSLog` 便于诊断。提供纯 C 的配置解析辅助函数以便在 Linux 做配置文件格式单元测试（或测试 plist 生成逻辑）。

## 8. 本环境验证要求（诚实原则）

- 本机是 Linux x86_64，无 Apple iPhoneOS SDK。严禁伪造“已在 iPhone 15 Pro 真机跑通”或“已链接出 SwiftUI iOS 二进制”。
- 能做的必须真做并跑通：
  1. `Sources/CoreKit/` 纯 C++17 源码在 Linux 用 `g++ -std=c++17`（或拉到的 clang）编译并跑 `Tests/corekit/` 单元测试与端到端合成 IPA 流水线测试。
  2. 若能拉到用户态 clang/lld，额外对 CoreKit/WhaleSim C 部分做 `arm64-apple-ios15.0` 交叉编译 `-c` / Mach-O 目标文件验证。
  3. `Sources/Engine/` 纯 Swift 源码在拉到 Linux Swift 工具链后真实编译并跑 `Tests/swift/` 测试可执行文件。
  4. Patcher 补丁在本机 `$REF/Encore-Lite` 临时副本上真实应用验证；RootHelper 脚本对 `$REF/TrollStore/RootHelper` 做语法/引用核对；所有 Python 脚本 `python3 -m py_compile` 通过；YAML/Plist/JSON 文件用解析器真实解析验证。
  5. 完整 `project.yml` + 由脚本生成的 `.xcodeproj/project.pbxproj`（两种都提供，保证用户 clone 后直接能用 Xcode 打开，也能用 XcodeGen 重新生成），macOS CI workflow 一键产出 `.tipa`。
