# WhaleCompat patch-helper（小鲸兼容 · 补丁适配层）

本目录是 WhaleCompat 基于上游 **Encore-Lite 固定 commit
`21b9b75374254f456eb44e32f0ff9b6282a5fef8`（deb 版本 `0.6.10`）**
的干净适配：把上游 `tweak/patcher`（命令入口 `encore-patch`）变换为可被
WhaleCompat 外壳以 persona-root 启动的独立可执行文件 **`patch-helper`**，
并新增 `version` / `convert` 两个子命令。

> 上游没有 `convert` 子命令（其 IPA 导出能力在 `export`/`standalone` 与
> `makeStandalone()` 内）。本适配复用 `makeStandalone()`，不复制旧 EncoreTroll
> fork（其基线为 0.5.5，且硬编码拒绝 `MinimumOSVersion>=26`、非 root 也
> `chown`、资源映射使用旧的 `trollSystemResource`）的问题。

## 1. 文件清单

| 文件 | 作用 |
|---|---|
| `apply_patch.py` | 幂等源码变换：把桥接头复制进 `tweak/patcher/`，对 `main.mm` 做带 `WHALE-PATCH:<id>` 标记的精确替换；校验上游 commit/版本，锚点缺失或版本不符即报错退出。 |
| `whale_patch_bridge.h` | ObjC++ 桥接层：JSON 事件序列化（`NSJSONSerialization`）、引擎/工作目录解析、文件系统辅助、退出码常量、`version` 单行 JSON 宏。 |
| `whale_zip.h` | 纯 C++17+zlib 的 ZIP 读取/解包（防 zip-slip、保留 symlink、ZIP64），用于解包输入 IPA；输出仍走上游 `encore_write_ipa()`。 |
| `BUILD_SOURCES.json` | 供 `build_patch_helper.py` / Xcode 直接消费的源文件、头文件、include、宏、编译选项、链接库/framework、entitlements 说明。 |
| `whale-helper.entitlements.plist` | 裁剪后的 ad-hoc/TrollStore entitlements，仅保留 `com.apple.private.security.no-sandbox`。 |
| `README.md` | 本文件。 |

构建/资源脚本位于 `../../Scripts/patcher/`：

- `build_patch_helper.py`：复制上游→打补丁→逐 arch 编译→lipo→签名→校验 `LC_BUILD_VERSION.minos`。
- `fetch_engine_pack.py`：下载/导入官方 deb，校验 SHA-256/Size，解 `data.tar.*`（**不执行 maintainer 脚本**），映射生成版本化 Engine Pack 与 `manifest.json`。
- `verify_engine_pack.py`：校验 manifest schema、helperApi 区间、逐文件 SHA-256、iOS16/17 必备资源，输出 JSON 报告。

测试位于 `../../Tests/patcher/run_tests.py`。

## 2. 打补丁（幂等）

```bash
# 直接在工作副本上打（推荐先 cp 上游到临时目录）
python3 Sources/Patcher/apply_patch.py /path/to/Encore-Lite-copy

# 或让脚本复制一份再打
python3 Sources/Patcher/apply_patch.py /path/to/Encore-Lite --out /tmp/wc-src
```

- 重复运行：每个插入点都有唯一 `WHALE-PATCH:<id>` 标记，已存在则跳过；
  桥接头每次按内容比对复制。第二次运行不会重复插入。
- 失败即停：`main.mm` 锚点不唯一/缺失、`tweak/package/control` 版本不是
  `0.6.10`、`.git` HEAD 不是固定 commit 时，非 0 退出（可用 `--force` 显式
  跳过版本/commit 校验，但不建议）。
- 只读上游克隆不会被修改；测试与构建都先 `cp -r` 到独立目录。

变换点（均在 `tweak/patcher/main.mm`，行号为未改动上游的原始行号）：

1. 顶部包含 `whale_patch_bridge.h`（锚点 `#include "rewrite.h"`）。
2. `say()` 在 JSON 模式改走 `whaleEmitLog()`（原始 `printf` 保留）。
3. 资源/解密/工作目录常量在 `WHALE_TROLLSTORE=1` 下改为可变全局，
   `#else` 完整保留上游原行：
   `kData`(112)、`kHelper`(113)、`kDecryptV5`(116)、`kHermesBin`(117)、
   `kLibraries`(127)、`kCompat`(129)、`kWork`(136)、`kExports`(1689)、
   `kUIKit`(1690)。
4. `writeSigned()` 内的 `ldid` 调用在 WHALE 分支改走 `whaleSignChange()`
   （找不到 ldid 时告警并返回成功，由外壳统一签名）；`#else` 保留原始
   `run(@[kSigner, ...])`。
5. `int main`(2670) 前插入完整 `convert` 实现块（`whaleConfigureEngine`、
   解包/暂存、cryptid 前置拒绝、Apple 拒绝、minOS 门禁、扩展处理、
   `probe` 子进程、`makeStandalone`、原子 rename、条件 chown）。
6. main 分发在 WHALE 分支插入 `version` / `convert`。

## 3. 命令行契约

### 3.1 `version`

```
patch-helper version
```

输出**单行 JSON**（无额外日志）：

```json
{"helperApi":1,"upstreamCommit":"21b9b75374254f456eb44e32f0ff9b6282a5fef8","debResourceVersion":"0.6.10","supportedHosts":"16.x,17.0-17.3","modes":["convert"]}
```

### 3.2 `convert`

```
patch-helper convert <input.ipa | input.app-dir> <output.ipa> \
    --engine-dir <EnginePackDir> \
    [--allow-high-minos] [--json] \
    [--remove-unknown-extensions 0|1]
```

- `--engine-dir` 也可用环境变量 `WHALE_ENGINE_DIR`；`--engine-dir=X`
  等号形式同样支持。
- `--remove-unknown-extensions` 默认 `1`（与上游 `exportApp` 一致，移除当前
  宿主不认识的 appex）；传 `0` 保留全部扩展。
- 工作临时目录：`ENCORE_TROLL_WORK`（外壳 persona-root 启动时设置），
  否则使用系统临时目录下 `whale-convert/whale-convert-<pid>/`，结束清理。
- 输出先写 `output.ipa.<pid>.whale-tmp`，成功后原子 `rename`。
- 仅当 `geteuid()==0` 时 `chown(..., 501, 501)`；非 root 不因此报错。
- 本构建**没有解密器**：`kHelper`/`kDecryptV5`/`kHermesBin` 置空，convert
  路径在解包后对所有 Mach-O 做 cryptid 前置检查，遇到加密文件直接返回 22，
  绝不调用越狱解密器。
- Apple 自家 App（`ELAppleIdentifier`，上游 `main.mm:868` 同样跳过）拒绝。
- `MinimumOSVersion >= 26` 且未传 `--allow-high-minos` 时返回 23；传入后仅
  打印警告并放行（仍可能无法运行）。
- `lowerMinimum()`(上游 `main.mm:1704`) 仅在 App 最低版本高于宿主时下调，
  原值存入 `EncoreMinimumOSVersion`；iOS 17.0 宿主会降到 `17.0`，与引擎
  目录 `17.0/` 一致。

### 3.3 JSON 事件流（`--json`）

每行一个合法 JSON（经 `NSJSONSerialization` 转义，日志中的引号/换行会被
正确编码）：

```json
{"event":"stage","stage":"unpack","message":"解包输入"}
{"event":"log","message":"..."}
{"event":"done","success":true,"output":"/path/out.ipa"}
```

失败时：

```json
{"event":"error","code":22,"message":"仍有 N 个文件处于 FairPlay 加密状态..."}
```

非 `--json` 时输出人类可读日志，成功另打印 `OUTPUT\t<path>`。

### 3.4 退出码

| 码 | 含义 |
|---|---|
| 0 | 成功 |
| 1 | 通用异常（解包/探针/重写/打包等未归类错误） |
| 2 | 输入缺失/不可读、输出缺失、参数或用法错误 |
| 21 | 宿主不支持（仅 iOS 16.x、17.0–17.3；`ELSystemFor` 见 `tweak/System.h:42`） |
| 22 | 输入含 FairPlay 加密文件（cryptid 拒绝，不解密） |
| 23 | `MinimumOSVersion>=26` 且未传 `--allow-high-minos` |
| 24 | 当前宿主所需 `data/` 三件套或 `libraries/EncoreApps16.dylib` 缺失 |
| 25 | Apple 自家 App 被拒绝 |
| 26 | `--engine-dir` 缺失/不存在/不是目录 |

## 4. Engine Pack 目录布局与 deb 路径映射

`fetch_engine_pack.py` 生成（manifest 为最后原子写入）：

```
<EnginePack>/
├── manifest.json
├── data/                         # iOS 16 扁平资源
│   ├── catalog.tsv
│   ├── forced.txt
│   └── split-overlays.txt
├── libraries/                    # iOS 16 兼容库 + UIKit
│   ├── EncoreApps16.dylib
│   ├── EncoreUIKit16.dylib
│   └── <各提供库，如 libswift_*.dylib ...>
├── 17.0/data/{catalog.tsv,forced.txt,split-overlays.txt}
├── 17.0/libraries/{EncoreApps16.dylib,libswift_*.dylib ...}
├── 17.1/...  17.2/...  17.3/...
└── licenses/                     # LICENSE / THIRD_PARTY_NOTICES.md / copyright
```

> 说明：上游官方 deb 的 iOS 17 资源是**扁平**的
> `usr/share/encore-lite/17.x/<file>` 与
> `usr/lib/encore-lite/17.x/<dylib>`（没有额外 `data/`、`libraries/` 子目录）。
> 本打包脚本按 WhaleCompat/旧 TrollStore 资源约定把它们归位到
> `17.x/data` 与 `17.x/libraries`；`whaleConfigureEngine()` 只认这两个子目录。
> 若将来直接喂入官方扁平目录，可在桥接层增加回退（当前以脚本映射为准）。

映射依据（固定 commit 源码行号）：

| Engine Pack | 官方 deb（rootless，前缀 `/var/jb`） | 依据 |
|---|---|---|
| `data/*` | `usr/share/encore-lite/<file>` | `tweak/ios16/parts.py:7,31`；读取见 `main.mm:112`（`kData`）、`settingsFrom()` `main.mm:391` |
| `libraries/*` | `usr/lib/encore-lite/<name>` | `tweak/ios16/parts.py:24`；`main.mm:127`（`kLibraries`）、`openPath()` 库名映射 |
| `libraries/EncoreUIKit16.dylib` | `Library/MobileSubstrate/DynamicLibraries/EncoreUIKit16.dylib` | `tweak/ios16/parts.py:6,27`；`main.mm:1690`（`kUIKit`）、`makeStandalone()` `main.mm:1764` |
| `17.x/data/*` | `usr/share/encore-lite/17.x/<file>` | `tweak/ios17/parts.py:8,27`；`forSystem()`/`ELSystemFolder()` 拼版本目录，`main.mm:108-111`、`tweak/System.h:63` |
| `17.x/libraries/*` | `usr/lib/encore-lite/17.x/<name>` | `tweak/ios17/parts.py:8-9,22`；iOS17 `byMinor=true`、`uikit=false`、`packs=false`（`tweak/ios17/system.h`） |
| `licenses/*` | `usr/share/doc/encore-lite/{LICENSE,THIRD_PARTY_NOTICES.md,...}` | `tweak/build.py:191-200` |

iOS17 宿主判定：`ELSystemFor()` 接受 major=17 且 `minor<=3`
（`tweak/System.h:42-47`，`tweak/ios17/system.h` 的 `newestMinor=3`）。
iOS16 为 `byMinor=false, uikit=true, packs=true`
（`tweak/ios16/system.h:9-12`）。

`manifest.json`（`schemaVersion=1`）含 `engineId`、`version`、
`upstreamCommit`、`debVersion`、`debSHA256`、`arch`、
`helperApiMin/Max=1`、`source`（下载 URL/本地 deb）以及逐文件
`files: {相对路径: SHA-256}`。symlink 一律跟随并实体化为普通文件，避免打进
iOS App 的资源里出现悬空链接。

## 5. 构建（macOS + iPhoneOS SDK）

```bash
python3 Scripts/patcher/build_patch_helper.py \
    --upstream /path/to/Encore-Lite \
    --work /tmp/wc-build \
    --output Sources/Patcher/build \
    --sdk /path/to/iPhoneOS.sdk \
    --minos 15.0 --archs arm64 \
    [--engine-dir /path/to/EnginePack] [--embed-engine] \
    [--no-sign]
```

无 SDK 环境可先 `--dry-run` 打印完整命令。脚本真实调用 `clang++`，失败时
打印完整命令与 stderr 并非 0 退出；编译后用内建 Mach-O 解析（必要时回退
`otool -l`）校验 `LC_BUILD_VERSION.minos <= 15.0`。

编译参数与上游根设备构建一致（`tweak/build.py:284-285` 调用 `device()`，
`device()` 见 `:59-85`；`FLAGS` 见 `:40`）：

- `-std=c++17 -fobjc-arc -O2 -Wall -Werror -Wno-missing-field-initializers`
- `-target arm64-apple-ios15.0 -isysroot <SDK> -mcpu=apple-a9`
- `-DENCORE_JAILBREAK=1`（rootless；`JAILBREAKS` 见 `build.py:46`，
  root=`/var/jb`、`embeds=True`）
- `-DWHALE_TROLLSTORE=1`（WhaleCompat 新增开关）
- `-lsqlite3 -lz`，frameworks `Foundation`、`Security`（防御性追加
  `UserNotifications`）
- 源文件：`metallib.cpp fixups.cpp processor.cpp rewrite.cpp exports.cpp
  ipa.cpp main.mm`（`build.py:39`）。

签名优先 `ldid -S<whale-helper.entitlements.plist> -Cadhoc`，否则
`codesign -f -s - --entitlements`。上游
`tweak/patcher/entitlements.plist` 含 `platform-application`、
`no-container`、`storage.*`、`itunesstored.private`、`keychain-access-groups`
等平台项；非平台签名的 helper 保留这些会被 AMFI 拒绝，故只留
`com.apple.private.security.no-sandbox`。最终 App/扩展签名由 WhaleCompat
CoreKit 流水线负责。

## 6. 资源下载与校验

```bash
# 联网（默认 0.6.10 / iphoneos-arm64 / https://repo.px86.dev/Packages）
python3 Scripts/patcher/fetch_engine_pack.py --out EnginePack

# 离线：本地 Packages 索引 + 本地 deb（测试/内网）
python3 Scripts/patcher/fetch_engine_pack.py \
    --packages-file Packages --deb-file encore.deb --out EnginePack

python3 Scripts/patcher/verify_engine_pack.py EnginePack
```

- Packages 按 `Package`+`Version`+`Architecture` **精确匹配**，不按列表顺序
  取最后一个；找不到时列出全部可用版本并以退出码 3 失败。
- 下载支持 `.part` 断点续传（`Range`），服务器忽略 Range 返回 200 时重写；
  校验 `SHA256`/`Size`（stanza 提供时），不匹配删除已下载文件并退出 4；
  本地 `--deb-file` 不删除用户文件。
- 自写 `ar` 解析 + `tarfile`（gz/xz/bz2；zst 依次尝试 `zstandard` 模块、
  `zstd` CLI、ctypes libzstd）。**只解 `data.tar.*`，绝不执行
  `control.tar.*` 中的 maintainer 脚本。**

## 7. 测试

```bash
python3 Tests/patcher/run_tests.py
```

覆盖：

1. 复制上游 `tweak/` → 两次 `apply_patch.py`（首次成功、二次幂等）、关键
   标记/退出码/JSON 符号/括号平衡、桥接头复制、上游函数保留、错误版本拒绝、
   `whale_zip.h` 用 g++ 编译链接并验证解包/防穿越/symlink。
2. 合成最小 deb（含会创建 sentinel 的 `postinst`）+ 正确 SHA 的本地
   `Packages`：生成目录/manifest、SHA 全对、licenses 存在、**postinst 未执行**；
   篡改 SHA 后拒绝；未知版本列出可用版本。
3. `verify_engine_pack.py` 对正确包退出 0，删除文件后退出非 0。
4. 全部 Python 脚本 `py_compile`。
5. `build_patch_helper.py --dry-run` 打印含全部关键宏/源文件/库/framework/
   target/entitlements 的命令。

> 诚实说明：本仓库当前在 Linux x86_64 构建环境验证，**没有 iPhoneOS SDK**，
> 因此未做真正的 ObjC++ 编译与真机运行；`whale_zip.h` 已用本机 g++ 实测，
> 其余 ObjC++ 路径依赖 macOS + Xcode/SDK，需在 macOS 上执行
> `build_patch_helper.py` 与真机冒烟。

## 8. 已知边界

- 仅支持 iOS 16.x 与 iOS 17.0–17.3；其它宿主返回 21。
- 不解密、不绕过 FairPlay；加密 IPA 返回 22。
- 不支持 Apple 自家 App（25）；`MinimumOSVersion>=26` 默认拒绝（23），
  显式 `--allow-high-minos` 仅为放行警告，不保证可用。
- 引擎资源必须与 patcher 同源同版本（默认拉取官方 deb `0.6.10`），
  manifest 校验失败不得用于转换。
