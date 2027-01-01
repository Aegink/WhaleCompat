# WhaleCompat App 外壳集成说明

## Xcode 构建配置

- 部署目标：iOS 15.0。
- SwiftUI 生命周期：使用 `@main` + `WindowGroup`，未使用 `NavigationStack`、`presentationDetents` 等 iOS 16+ API。
- Header Search Paths 增加：
  - `$(SRCROOT)/Sources/CoreBridge`
  - `$(SRCROOT)/Sources/RootBridge`
- Bridging Header：`Sources/App/WhaleCompat-Bridging-Header.h`
  - `#import "WhaleCore.h"`
  - `#import "WCSubprocess.h"`
  - `#import "WCXZExtract.h"`
  - `#import "WCZlibInflate.h"`
- Other Linker Flags：`-lz`（zlib）。
- `Sources/App/Services/WCXZExtract.c` 与 `WCZlibInflate.c` 必须加入 App target 的 Compile Sources。
- `Sources/App/Resources/LICENSE.txt` 必须加入 Copy Bundle Resources；若 Build 脚本复制仓库根 `LICENSE`，也可覆盖此文件。
- `Assets.xcassets` 已配置单尺寸 1024 AppIcon 与 AccentColor。

## 签名与 entitlements

`WhaleCompat.entitlements` 严格只有：

- `platform-application`
- `com.apple.private.security.no-sandbox`
- `com.apple.private.persona-mgmt`
- `com.apple.private.security.storage.AppDataContainers`
- `com.apple.private.security.storage.AppBundles`

不要开启 Xcode Automatically manage signing。建议：

```text
CODE_SIGN_STYLE=Manual
CODE_SIGN_IDENTITY=""
```

最终由 TrollStore 安装链路或 `ldid -SWhaleCompat.entitlements` 保留权限。

## 运行时目录

- 插件索引：`Documents/PluginLibrary/index.json`
- 插件实体：`Documents/PluginLibrary/entities/<sha256前16位>/`
- 预设：`Documents/Presets/`
- 工作区：`Application Support/Workspaces/<uuid>/`
- 引擎：`Application Support/Engines/<engineId>/`
- 历史：`Application Support/History/`（Engine `HistoryStore`）
- 本地档案：`Application Support/Archive/local_archive.json`
- 临时文件与日志：`Application Support/Temp`、`Application Support/Logs`

## 引擎 deb 解包

上游 `Encore-Lite/tweak/build.py` 使用 `data.tar.xz` 与 `control.tar.xz`。App 内：

1. 纯 Swift 解析 ar 成员；
2. C + liblzma 解压 xz；
3. 纯 Swift 解析 ustar/GNU tar；
4. 按 `usr/lib/encore-lite`、`usr/share/encore-lite`、`usr/lib/EncoreApps16.dylib` 与 `17.x/{data,libraries}` 映射；
5. 生成逐文件 SHA-256 的 `manifest.json`，调用 `EnginePackValidator`。

zstd 包不会在 App 内执行脚本；当前官方固定源包为 xz，若未来切换压缩格式，需要新增对应原生解码器或使用预解包引擎包。

## 静态检查

```bash
python3 Sources/App/tools/check_sources.py
```

检查内容包括 Swift/C 括号配对、`TODO/FIXME` 空壳标记、Plist/entitlements、AppIcon 尺寸、关键 ObjC/RootBridge 方法白名单与五个 Tab 页面可达性。
