# WhaleCompat（小鲸兼容）

> 一个面向 TrollStore 生态的 iOS 应用兼容转换、插件注入、引擎包管理与已装应用管理工具。
> 全工程源码采用 **GPL-3.0-or-later**（源码头 SPDX 标识为 `GPL-3.0-or-later`）；第三方组件许可见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。

WhaleCompat 不提供盗版 IPA、FairPlay 解密包、专有插件或 LowerInstall 式绕过。它只处理用户合法持有、已解密且有权修改/安装的应用与插件。

> **版权隔离：** 公开 `.tipa` 不内嵌 Encore 预编译引擎包。设备端从官方 HTTPS 源 `https://repo.px86.dev/Packages` 按 `Packages` 索引的 SHA-256 校验后拉取，也可手动导入用户自行下载的官方 `.deb`。

## 它能做什么

- **全自动推荐**：扫描 IPA 的 Bundle ID、minOS、加密状态、依赖库、扩展、rpath、功能标记与历史成功配方，给出 Encore / 直接注入 / 混合模式和插件顺序建议。
- **三条转换流水线**：
  1. Encore 引擎流水线：调用固定版本 Encore-Lite 引擎包与 `patch-helper`；
  2. 用户插件直写流水线：解包、复制 dylib/framework、写 `LC_LOAD_DYLIB`/`LC_LOAD_WEAK_DYLIB`、补 rpath、统一 minOS、清洗旧签名并重新签名；
  3. 混合流水线：先执行 Encore，再在 Encore 完成后注入用户插件，避免插件加载命令干扰 Encore 的符号扫描与重定向。
- **插件直写 IPA**：支持 dylib、framework、deb 插件包、开放插件 zip；导入时做安全解压、自包含检查、Substrate/ElleKit 依赖识别、版本模拟与冲突标签分析。
- **自研 WhaleSim**：内置纯 ObjC 版本模拟插件，使用包内 `WhaleSimConfig.plist`，默认关闭，不链接 Substrate/ElleKit。
- **RootHelper 直装**：App 内 `install-helper` 通过 persona/root 安装链路处理 TrollStore 安装、同 Bundle ID 冲突、加密拒绝和开发者模式提示；同时保留 URL Scheme 与系统分享降级路径。
- **已装应用管理**：查看已装应用、提取未加密 IPA、备份/回滚、卸载（卸载会清数据，与覆盖安装回滚不同）。
- **崩溃诊断**：解析 `.ips`，识别缺库、缺符号、AMFI 签名、Swift Runtime、Encore 队列、看门狗和内存问题，并给出修复动作。
- **多引擎包**：固定默认 Encore Engine Pack `0.6.10`，支持本地 deb 导入、断点续传、SHA-256 校验和多版本并存。

## 目标设备与系统

| 项目 | 推荐/支持情况 |
|---|---|
| 主力验证设备 | iPhone 15 Pro，arm64e，iOS 17.0，官方 TrollStore 2.x |
| iOS 17.0.x | 外壳 App 部署目标为 **iOS 17.0**；首发面向 iPhone 15 Pro / iOS 17.0 |
| iOS 16.x / 16.7 RC | 可作为 Encore 模式宿主；具体小版本资源由引擎包与 `patch-helper` 选择 |
| iOS 15.x | 随包 helper（`patch-helper`/`install-helper`/`ldid`/`WhaleSim.dylib`）最低系统仍为 15.0；但外壳 App 已统一提高到 iOS 17.0，iOS 15 设备无法安装外壳 |
| iOS 17.0.1+ | 官方 TrollStore 2.x 不支持；不要把“能装到桌面”误认为完整兼容 |

外壳 App 的 `IPHONEOS_DEPLOYMENT_TARGET` / `MinimumOSVersion` 为 **17.0**；随包 Mach-O 辅助二进制的 `LC_BUILD_VERSION` / `LC_VERSION_MIN_IPHONEOS` 仍为 **15.0**（`-miphoneos-version-min=15.0`），由 `Scripts/build_ldid.py`、`Scripts/roothelper/build_install_helper.py` 等校验。

## 获取 `.tipa`

公开 CI 会在每次推送到 `main` 后更新滚动 Release **`tipa-latest`**，并把固定文件名 `WhaleCompat.tipa` 作为资产上传。

- Release 页面（免登录可直接下载）：<https://github.com/Aegink/WhaleCompat/releases/tag/tipa-latest>
- 固定直链（文件名不随版本变化，可长期收藏）：
  <https://github.com/Aegink/WhaleCompat/releases/download/tipa-latest/WhaleCompat.tipa>
- 同 Release 还提供 `SHA256SUMS.txt`、`ldid-corresponding-source.tar.gz`、`THIRD-PARTY-LICENSES.tar.gz`。

> 注意：`tipa-latest` 是预发布滚动包；打 `v*` tag 时会另发正式 Release。

你也可以自己在 Mac 上构建，或在 GitHub Actions 中构建。

### 方式一：自己的 Mac 一键构建（推荐）

需要：

- macOS 15（CI 实测镜像 `macos-15`）与 Xcode 16.x（至少包含 iPhoneOS SDK）；
- Python 3.10+；
- Homebrew 提供的 `openssl@3`、`libarchive`、`pkg-config`（仅头文件/pkg-config，不把 macOS 动态库链进 iOS helper）；
- 网络可访问 GitHub（或提前准备本地缓存）。

```bash
git clone https://github.com/Aegink/WhaleCompat.git
cd WhaleCompat
brew install openssl@3 libarchive pkg-config
python3 Scripts/fetch_deps.py
python3 Scripts/generate_appicon.py
bash Scripts/build.sh --release --no-bundled-engine
```

产物（固定文件名）：

```text
dist/WhaleCompat.tipa
dist/SHA256SUMS.txt
dist/ldid-corresponding-source.tar.gz
dist/THIRD-PARTY-LICENSES.tar.gz
```

`--no-bundled-engine`（或环境变量 `SKIP_BUNDLED_ENGINE=1`）表示**不下载/不内嵌 Encore 预编译 Engine Pack**、编译 `patch-helper` 时不传 `--engine-dir`；设备端运行时再从官方 HTTPS 源按 SHA-256 拉取引擎。若仅做本地开发、需要旧的内嵌模式，可省略该参数（该模式产物不用于公开 Release，构建日志会明确打印 `EnginePack bundled: yes/no`）。

脚本会完成：依赖固定拉取、Encore 补丁、`patch-helper`/`install-helper` 编译、`ldid` 交叉编译（使用仓库内已跟踪的 `Vendor/ldid-<commit>/` 源码）、WhaleSim fat dylib 编译、图标生成、Xcode 工程生成与纯编译 `xcodebuild`、资源与许可证组装、内层优先的 `ldid` 签名和 zip 打包。

### 方式二：GitHub Actions

Fork 本仓库后，在仓库 **Actions** 页面启用 workflow。推送到 `main`、打 `v*` tag、发 PR，或在 Actions 页面手动运行 **macOS Build**。

构建成功后：

1. 打开对应 workflow run；
2. 下载 `WhaleCompat-tipa` artifact（内含 `WhaleCompat.tipa` 与校验/源码包）；
3. 解压得到 `.tipa`；
4. 通过文件 App、Safari、AirDrop 或 TrollStore `+` 导入。

推送到 `main` 会更新 `tipa-latest` 预发布 Release；打 `v1.0.0` 这类 tag 会创建正式 Release。失败日志会在脱敏后推送到公开的 `ci-logs` 分支。

### 方式三：使用已生成的 Xcode 工程

仓库已经提交 `WhaleCompat.xcodeproj/project.pbxproj`，Mac 上无需安装 XcodeGen：

```bash
open WhaleCompat.xcodeproj
```

选择 **Any iOS Device** 或真机，先以不签名方式编译；随后运行：

```bash
bash Scripts/build.sh --release --no-bundled-engine
```

最终签名与 `.tipa` 打包仍由 `Scripts/package_tipas.py` 完成（会先签嵌套 dylib/framework，再签顶层 helper，主二进制最后带 5 个正式权限键）。若修改了源文件目录结构，可重新生成工程：

```bash
python3 Scripts/generate_xcodeproj.py
```

图标是构建期生成的纯 stdlib PNG（`Scripts/generate_appicon.py`），不跟踪二进制；`Tests/swift/Engine` 是测试脚本按需创建的相对符号链接，同样不跟踪。

## 安装到手机

详细图文步骤、首次自检、插件导入、Preset、回滚与 FAQ 见 [`安装与使用说明.md`](安装与使用说明.md)。

简要：

1. 把 `.tipa` 发到手机；
2. 从“文件”App 分享到 TrollStore，或用 Safari 打开后选择 TrollStore；
3. 安装后桌面出现 **WhaleCompat / 小鲸兼容**；
4. 首次进入先到 **设置 → 一键自检**，按黄灯/红灯提示处理；
5. 导入你合法持有的已解密 IPA，查看推荐理由后执行自动流程。

## 目录结构

```text
WhaleCompat/
├── project.yml                  # XcodeGen 定义（双轨维护）
├── WhaleCompat.xcodeproj/       # 已生成、可直接打开的工程
├── Makefile
├── LICENSE                      # GPL-3.0 全文
├── THIRD_PARTY_NOTICES.md
├── README.md
├── 安装与使用说明.md
├── 架构与构建说明.md
├── Vendor/
│   └── UPSTREAM-PINS.json       # 固定 commit / SHA-256
├── Scripts/
│   ├── fetch_deps.py            # 幂等拉取 Encore/TrollStore/ldid/zsign
│   ├── build_ldid.py            # 交叉编译最小 ldid
│   ├── package_tipas.py         # 签名、权限位、zip、SHA-256
│   ├── build.sh                 # macOS 一键构建
│   ├── generate_xcodeproj.py    # 纯 stdlib 生成 .xcodeproj
│   ├── adapt_external.py        # 适配并行脚本 argparse 参数
│   ├── macho_utils.py           # Mach-O minOS/架构检查
│   └── patcher/、roothelper/    # Patcher/RootBridge 负责人脚本
├── Sources/
│   ├── App/                     # SwiftUI 外壳、Info.plist、entitlements
│   ├── Engine/                  # 纯 Swift 推荐/状态/崩溃分析
│   ├── RootBridge/              # 安装、进程、已装应用桥接
│   ├── CoreBridge/              # ObjC++ 桥接
│   ├── CoreKit/                 # C++17 转换/ Mach-O/压缩/签名内核
│   ├── Patcher/                 # Encore 补丁与 patch-helper 源码
│   ├── Helper/                  # install-helper 源码
│   └── Plugins/WhaleSim/        # 内置版本模拟插件
├── Tests/
│   ├── corekit/、swift/、patcher/、rootbridge/
│   └── integration/verify_project.py
└── .github/workflows/build.yml
```

## 本地测试

在 macOS 或 Linux 上均可运行静态集成检查（macOS 上还会跑宿主 C++/Swift 测试）：

```bash
python3 Tests/integration/verify_project.py
make test
```

`make test` 会依次执行集成校验、CoreKit 宿主测试、Swift Engine 测试、Patcher Python 测试与 RootBridge 宿主测试；所有脚本均以 `bash`/`python3` 显式调用，不依赖文件可执行位。Linux 上没有 iPhoneOS SDK，因此不能生成 iOS `.app`/`.tipa`；`WC_HOST_TEST=1 bash Scripts/build.sh --host-test` 只做工程生成与 Python/Shell 语法检查。macOS 上 `install-helper` 的完整 iOS 交叉链接由 `build.sh` 完成，测试脚本只跑其 Python/Swift 宿主逻辑。

## 架构与构建约定

为什么使用**单个 App target + 外部 helper 二进制**，以及签名链、persona、RootHelper、Engine Pack 时序、CI 用法和真机验证清单，见 [`架构与构建说明.md`](架构与构建说明.md)。

关键边界：

- `patch-helper`、`install-helper`、`ldid`、`WhaleSim.dylib` 不加入 Xcode Compile Sources；它们各自有 `main()` 或独立动态库入口，强行编入主 App 会产生重复符号。
- `Sources/Patcher/**`、`Sources/Helper/**` 不进入主 App target；由各自负责人的构建脚本编译。
- `Sources/CoreKit/cli/**`、测试 `main`、`Sources/App/tools/**` 等独立入口/脚本目录被生成器排除。
- 所有 App 运行期 Swift/ObjC/C++ 源文件进入同一个 `WhaleCompat` target，避免多 target 模块地图、头文件搜索路径和链接配置的脆弱性。

## 合规与免责声明

WhaleCompat 是开源兼容工具，不包含任何盗版应用、FairPlay 解密实现、专有插件或绕过系统安全机制的现成二进制。默认签名路径是自研 CoreKit 签名器与随包 `ldid` 独立子进程；**默认不编译、不链接 zsign**（zsign 仅在显式 `--with-zsign` 时作为可选参考源码）。

公开安装包不二次分发 Encore 预编译引擎包；设备端仅从官方 HTTPS 源 `https://repo.px86.dev/Packages` 按索引 SHA-256 校验拉取，或由用户手动导入自行下载的官方 `.deb`。所有远端 URL 均为 HTTPS，远端二进制均校验 SHA-256。

用户必须确保自己拥有输入 IPA、插件、deb 和引擎资源的合法权利，并遵守所在地法律及目标应用的服务条款。

本项目按“现状”提供，不保证特定设备、系统版本、应用或插件组合一定成功。真机兼容性、签名有效性、安装结果与数据安全请以实际自检和备份为准。
