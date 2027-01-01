# RootBridge 集成说明

本目录提供 UI 调用的 RootBridge Swift API、ObjC `posix_spawn` 进程层和纯 Swift
命令逻辑。公开契约以 `Docs/INTERFACES.md` §4 为准。

## 文件

- `RootBridge.swift`：`RootBridge.shared`、模型、安装回退、已装应用管理、自检。
- `InstallCommandLogic.swift`：只依赖 Foundation，可在 Linux 编译单测。
- `WCSubprocess.h/.m`：persona 99/uid/gid 0、进程组、管道、超时、取消、Mach-O 解析。
- `RootBridge-Bridging-Header.h`：供 Build 配置引用的 bridging header。

## Build/CI 必须处理

1. 将 `WCSubprocess.h/.m` 加入 App target；Swift 桥接头启用
   `Sources/RootBridge/RootBridge-Bridging-Header.h`，或在 App 级 bridging header
   中 `#import "WCSubprocess.h"`。
2. 将 `install-helper` 产物复制到 `WhaleCompat.app/install-helper`（Bundle 根目录），
   并保留可执行权限与 `install-helper.entitlements` 签名。
3. `patch-helper`、`ldid` 若随包，同样放在 `.app` 根目录；缺失时自检为黄色，不影响
   基础安装/列表功能。
4. 外壳必须带五项权限：
   `platform-application`、`com.apple.private.security.no-sandbox`、
   `com.apple.private.persona-mgmt`、
   `com.apple.private.security.storage.AppBundles`、
   `com.apple.private.security.storage.AppDataContainers`。
5. `install-helper` 由 `Sources/Helper/install-helper.entitlements` 签名；它是官方
   RootHelper 权限的超集。

## UI 行为约定

- `installIPA(at:force:completion:)` 不会在第一次收到 **171** 时自动 force。
  UI 应展示“同名非 TrollStore 应用，覆盖通常保留数据”的确认框；用户确认后再次以
  `force: true` 调用。若用户开启“全自动直接覆盖”，可由 UI 直接传 `true`。
- 只有 `install-helper` 二进制缺失、不可执行、root persona 不可用，或扩展命令返回
  环境不支持时，RootBridge 才自动尝试 `apple-magnifier://install?url=...`。
- 171、180、183、185 等明确业务错误原样返回，UI 提供强制覆盖、分享/文档打开、
  重试等按钮，避免自动打断用户跳转 TrollStore。
- 182/184 是**非致命警告，但安装器返回非零退出码（未视为成功）**；`succeeded` 仍严格等于 `exitCode == 0`，UI 应显示“已安装但需开发者模式/部分扩展加密”的警告状态。
- 178 表示覆盖写入中断（旧 App 本体已移除、新包未写完，常见原因为空间不足），数据容器保留；UI/恢复流程应接入留存的原版本或基线包恢复图标。
- 179 表示系统内置 App、受保护的 TrollStore 本体或不可变 bundle id 被官方安装器拦截，安装器未做修改。
- `uninstallApp(bundleId:completion:)` 保持公开签名不变，但不再调用官方卸载或删除数据容器；它返回 204 和明确的中文保护提示。回滚只通过覆盖安装原版本进行。
- `listInstalledApps()` 优先使用 `LSApplicationWorkspace`/`LSApplicationProxy` 的 mobile 枚举；仅当结果为空时才以 `rootPersona: false` 调用 `list-installed`。
- `extractInstalledApp` 先以 mobile persona 执行；若失败，允许一次只读 `extract` 的 root 重试，并在结果中注明临时使用安装器权限。
- `runCommand`/`runCommandAsync` 内置提权守卫：只有 `install-helper` 的 `install`，以及只读 `extract` 失败重试，才允许传入 `rootPersona: true`；其他可执行文件或命令的 root 请求会被强制降级为 `false`。`selftest`、`version`、`list-installed` 均使用 mobile persona。
- `installViaURLScheme` 只表示已发起 `UIApplication.open`；`file://` 对
  TrollStore 页面的可访问性以真机为准。
- `openInTrollStore` 使用 `UIDocumentInteractionController`；`shareFile` 使用
  `UIActivityViewController`，二者均在主线程呈现。

## URL Scheme 与 Info.plist

`trollStoreVersion()` 优先通过 `LSApplicationProxy` 读取
`com.opa334.TrollStore`，不依赖 `LSApplicationQueriesSchemes`。

如果 UI 自己调用 `UIApplication.canOpenURL` 或直接检查 `trollstore://` /
`apple-magnifier://`，需要由 Build/UI 在 `Info.plist` 的
`LSApplicationQueriesSchemes` 中加入：

```xml
<key>LSApplicationQueriesSchemes</key>
<array>
    <string>apple-magnifier</string>
    <string>trollstore</string>
</array>
```

仅使用 `LSApplicationProxy` 时不需要该数组。

## 已装应用列表

`listInstalledApps()` 先通过 `LSApplicationWorkspace`/`LSApplicationProxy`
枚举；结果非空时直接返回。仅当 mobile 枚举为空时，才以非提权方式调用
`install-helper list-installed`。`extractInstalledApp` 同样先 mobile 执行，
失败后最多进行一次只读提权重试。返回字段严格为：

```text
bundleId,name,version,build,path,minOS,isTrollStore,isEncrypted,isSystem,sizeBytes
```

## 本地测试

```sh
Tests/rootbridge/run.sh
```

该脚本在 Linux 上运行 Foundation Swift 单测、Python 脚本检查、真实 TrollStore
vendor 复制和 build dry-run。ObjC 编译、ldid 签名、persona 99 和真机安装必须在
macOS/Xcode/Theos 与已签名设备上完成。
