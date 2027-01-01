# WhaleCompat 第三方声明

> 本文件随 App 一起打包（`.app/THIRD_PARTY_NOTICES.md`，同时在
> `.app/Resources/Licenses/THIRD-PARTY-NOTICES.md` 与
> `.app/Resources/Licenses/THIRD_PARTY_NOTICES.md` 各放一份），也在开源仓库根目录维护，
> 并作为独立 Release 资产 `THIRD_PARTY_NOTICES.md` 上传。
>
> **WhaleCompat 主工程自身代码采用 GNU General Public License v3.0 或更新版本
> （GPL-3.0-or-later）**。源码文件头的 SPDX 标识为 `GPL-3.0-or-later`，仓库根
> `LICENSE` 为 GPL-3.0 全文。下文列出的是构建期拉取、参考、编译、随包分发或
> 仅在设备端下载的上游组件；是否进入二进制会逐项如实标注。

## 1. 固定上游版本

| 组件 | 固定提交 / 版本 | 许可证 | 用途与分发状态 |
|---|---:|---|---|
| Encore-Lite | `21b9b75374254f456eb44e32f0ff9b6282a5fef8`（0.6.10） | GPL-3.0（上游 `LICENSE` 为 GPL-3.0 全文；具体是 `-only` 还是 `-or-later` 以上游源码 SPDX/版权声明为准） | 构建期拉取到 `Vendor/Encore-Lite`，由 Patcher 集成在副本上应用补丁后编译为独立可执行文件 **`patch-helper`**（GPL-3.0 衍生代码）。随包的是编译出的 helper，不是 Encore 预编译引擎包。许可证全文见 `Licenses/Encore-Lite-LICENSE.txt`。 |
| TrollStore | `88424f683b2a08f34a3f88985f790f97d84ce1df`（2.1.1） | 大部分为 MIT；`RootHelper/uicache.m` 等个别文件为 BSD-4-Clause | 经 `Scripts/roothelper/vendor_roothelper.py` vendor 其 `RootHelper`/`Shared`/`ChOma` 等源码，编译为独立 **`install-helper`**。许可为 Debian copyright 格式原文（含 `Files: *` 的 MIT 与 `Files: RootHelper/uicache.m` 的 BSD-4-Clause 完整条款），全文见 `Licenses/TrollStore-LICENSE.txt`。 |
| ChOma | 精确提交 `964023ddac2286ef8e843f90df64d44ac6a673df`（作为 TrollStore `88424f68…` 仓库内的 vendor 子目录 `Vendor/TrollStore/ChOma`） | MIT，Copyright (c) 2023 Lars Fröder | 作为 `install-helper` 的静态源码依赖编入；全文见 `Licenses/ChOma-MIT-LICENSE.txt`。其自带 `external/ios/libcrypto.a` 为 OpenSSL 3.2.1（Apache-2.0）。 |
| OpenSSL (`libcrypto.a`) | ChOma 自带 `external/ios/libcrypto.a`，strings 标识为 OpenSSL 3.2.1 | Apache License 2.0 | 该 iOS 静态归档被链接进 `install-helper`。Apache-2.0 全文见 `Licenses/Apache-2.0.txt`。链接的是 ChOma 提供的 iOS 静态库，**不是** Homebrew 的 macOS 动态库。 |
| ldid | `a23f0faadd29ec00a6b7fb2498c3d15af15a7100`（tag `v2.1.5`） | **GNU Affero General Public License v3.0（AGPL-3.0-only）** | 编译为独立 iOS arm64 可执行文件并放入 `.app` 根目录，由主 App / helper 以 **独立子进程**（`posix_spawn`）调用，不与主二进制或任何 helper 静态/动态链接。全文见 `Licenses/AGPL-3.0-ldid-COPYING.txt` 与 `.app/ldid-COPYING.txt`；来源与复现说明见 `.app/ldid-SOURCE-INFO.txt`、`.app/Resources/Licenses/THIRD-PARTY-SOURCE.txt`。 |
| zsign | `9299685bab7ef99827e06e5dfda93af747386590`（可选，默认不拉取） | MIT | **默认构建不下载、不编译、不链接、不随包分发 zsign。** 见第 2 节。 |
| zlib | zlib License | zlib License | 由 iPhoneOS SDK 提供（`-lz`），属于系统库；若未来静态编入 zlib 源码则需补充其许可文本。 |
| Swift 标准库与 Runtime | Apple Swift 工具链 | Apache-2.0 WITH LLVM-exception | 随 iOS App 由工具链生成的 Swift 运行时/标准库，遵循 Apple 的运行时例外。 |

> 仓库 `Licenses/` 目录只放实际随包或与构建相关的许可证全文。**不放置 zsign 的 LICENSE**，因为默认发布包不包含 zsign 代码，避免让人误以为 zsign 已被链接/分发。zsign 的 MIT 来源链接保留在第 2 节供参考。

## 2. 签名实现：默认不链接 zsign

WhaleCompat 的默认 ad-hoc 签名路径是：

1. CoreKit 自研签名器 `Sources/CoreKit/wc_sign.cpp`（`wc_sign.h`）在进程内完成 Mach-O 代码签名相关处理；以及
2. 随包的独立 `ldid` 可执行文件，由 App / 构建脚本通过子进程调用
   （`ldid -Cadhoc -S<entitlements> <binary>`）。

**默认构建不会编译也不会链接 zsign。** `Scripts/fetch_deps.py` 仅在用户显式传入
`--with-zsign` 时才拉取 zsign 源码作为可选参考；`Scripts/build.sh` 与 Xcode 工程
默认都不包含 zsign 目标或 `-lzsign` 链接项。zsign 上游（MIT）来源：

- <https://github.com/zhlynn/zsign>
- 固定参考提交：`9299685bab7ef99827e06e5dfda93af747386590`

只有在未来显式启用 `--with-zsign` 并真正把 zsign 代码编译进某个二进制时，才需要
在本文件补充实际链接方式、版权年份与 MIT 全文，并把对应 LICENSE 放入
`Licenses/`。当前发布包不包含 zsign 二进制或源码。

## 3. ldid 的来源、边界与 GPLv3 第 13 条组合说明

默认 `ldid` 来源不是第三方 deb 中的未知二进制，而是：

1. 上游仓库 <https://github.com/ProcursusTeam/ldid> 的固定提交
   `a23f0faadd29ec00a6b7fb2498c3d15af15a7100`（tag `v2.1.5`）；
2. 仓库内**已跟踪的精确源码目录**
   `Vendor/ldid-a23f0faadd29ec00a6b7fb2498c3d15af15a7100/`（共 15 个文件，含
   `ldid.cpp`、`ldid.hpp`、`lookup2.c`、`sha1.h`、`COPYING` 及构建脚本，不含 `.git`）。
   该目录是纯文本 git 跟踪树，**不依赖被 `.gitignore` 忽略的 `Vendor/ldid/`
   下载缓存**；`Scripts/build_ldid.py`、`Scripts/build.sh`、
   `Scripts/package_tipas.py` 默认都指向这个带完整 commit 哈希的目录；
3. `Vendor/UPSTREAM-PINS.json` 的 `dependencies.ldid.resolvedCommit` 与该提交一致，
   `Scripts/build_ldid.py` 编译该目录下的 `ldid.cpp`。

精确编译命令（macOS + iPhoneOS SDK，最低系统 15.0；详见
`THIRD-PARTY-SOURCE.txt` 与 `Scripts/build_ldid.py` 第 49–66 行）：

```bash
xcrun --sdk iphoneos clang++ \
  -arch arm64 \
  -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" \
  -miphoneos-version-min=15.0 \
  -O2 -std=c++17 \
  -DLDID_NOSMIME -DLDID_NOPLIST \
  -I Vendor/ldid-a23f0faadd29ec00a6b7fb2498c3d15af15a7100 \
  Vendor/ldid-a23f0faadd29ec00a6b7fb2498c3d15af15a7100/ldid.cpp \
  -framework CoreFoundation \
  -o ldid
```

`-DLDID_NOSMIME -DLDID_NOPLIST` 只保留 ad-hoc 签名所需的最小子集，避免
libplist/OpenSSL 的交叉编译依赖；若未来固定版本需要 `lookup2.c`，
`build_ldid.py` 会在首次编译报错且错误指向该文件时加入它（当前提交的默认命令
不需要）。

**许可证组合边界：** ldid 是 AGPL-3.0 程序。WhaleCompat 主工程为
GPL-3.0-or-later。按 GPLv3 第 13 条，GPLv3 覆盖的作品可以与 AGPLv3 作品组合为
单一组合作品并整体传达；组合中的 GPL 部分仍受 GPLv3 约束，AGPL 部分（含
AGPLv3 第 13 条的网络交互要求）约束 ldid 部分。本工程当前以**独立可执行文件 +
`posix_spawn` 子进程**方式分发 ldid，不与主 App / `patch-helper` /
`install-helper` 做静态或动态链接，二者可独立替换、独立复现。即便如此，仍按
AGPL 要求随包提供完整 AGPL-3.0 文本（`.app/Resources/Licenses/AGPL-3.0-ldid-COPYING.txt`
与 `.app/ldid-COPYING.txt`）、精确对应源码（仓库内跟踪目录，并额外打包
`dist/ldid-corresponding-source.tar.gz`）以及可复现构建说明
（`.app/ldid-SOURCE-INFO.txt`、`.app/Resources/Licenses/THIRD-PARTY-SOURCE.txt`）。
若未来改为静态链接、合并 ldid 源码或修改 ldid，必须重新评估 GPL/AGPL 组合义务，
提供修改说明与完整对应源码。

## 4. Encore 预编译引擎包的版权隔离

WhaleCompat **不把 Encore 预编译 Engine Pack 内嵌进公开安装包**：

- CI 与官方发布构建统一使用 `bash Scripts/build.sh --release --no-bundled-engine`
  （或设置 `SKIP_BUNDLED_ENGINE=1`）。该模式不下载官方 deb、不生成
  `build/EnginePack`、不复制 `.app/EnginePack`，并且编译 `patch-helper` 时不传
  `--engine-dir`（该参数为可选；运行时由 App 把设备本地引擎包路径作为
  `--engine-dir` 传入）。
- 原因：上游预编译引擎/ deb 中可能包含 Apple 衍生数据或受第三方许可约束的
  二进制，二次分发存在版权与许可风险。

设备端的合法获取方式：

1. 直接通过 **HTTPS** 访问官方源 `https://repo.px86.dev/Packages`，按 `Packages`
   索引中记录的 SHA-256 对每个下载文件做强校验后再导入；
2. 或由用户自行下载官方 `.deb`，在 App 内手动导入。

本地开发仍可使用默认内嵌模式（不传 `--no-bundled-engine`、不设
`SKIP_BUNDLED_ENGINE`），但该模式的产物不用于公开 Release；构建日志会明确打印
`EnginePack bundled: no (copyright compliance; device fetches from official source)`
或 `yes`。

## 5. TrollStore / RootHelper、ChOma 与 OpenSSL

`install-helper` 参考并 vendor 了 TrollStore 2.1.1 的 RootHelper 源码与 ChOma。
TrollStore 的 `LICENSE` 是 60 行 Debian copyright 格式：`Files: *` 为 MIT
（2022–2026 Lars Fröder），`Files: RootHelper/uicache.m` 为 BSD-4-Clause
（CoolStar 2019 / Procursus 2020–2022 / Lars Fröder 2020–2022 与 2022–2026），
并包含 BSD-4-Clause 完整条款。完整原文随包：
`.app/Resources/Licenses/TrollStore-LICENSE.txt`。

RootHelper 安装错误码（如 171 已存在同 Bundle ID 应用、180 主二进制仍加密、
182/183 开发者模式相关、184 附加二进制加密）的映射参考了该版本，具体以固定提交
源码与真机实测为准。

ChOma 固定在精确提交 `964023ddac2286ef8e843f90df64d44ac6a673df`（MIT，Copyright (c) 2023 Lars Fröder），其 iOS 静态库 `libcrypto.a`
内的 OpenSSL 3.2.1 为 Apache-2.0；对应文本分别见
`Licenses/ChOma-MIT-LICENSE.txt` 与 `Licenses/Apache-2.0.txt`。`install-helper`
通过 iPhoneOS SDK 自带的 `libarchive.tbd` 链接系统 libarchive（`-larchive`），
不链接 Homebrew 的 macOS 动态库。

## 6. 明确未包含的专有组件

WhaleCompat 仓库、源码、CI 产物和 `.tipa` **不包含、不内置、不下载、不捆绑**
以下内容：

- 任何 `Muse`、`MuseCompat`、`MusePlus` 的代码、二进制、配置、插件资源或
  `.lcres`；用户只能在本机合法持有并自行导入；
- 任何 LCSign 的代码、二进制、文案、证书或资源；
- LowerInstall 的代码、二进制或可复制实现；WhaleCompat 不做 LowerInstall 式安装绕过；
- 任何受 FairPlay 保护的解密 IPA、盗版应用、破解包或他人专有插件。

全仓静态检查（排除 `.git` 对象与未跟踪的 `Vendor/` 缓存）不应出现这些专有文件；
如发现，应从发布包移除并在本文件记录。

## 7. 合法使用与下载安全声明

WhaleCompat 仅处理用户**合法拥有且已完成解密（`cryptid=0`）**的 IPA：不破解
FairPlay DRM、不绕过付费、不支持盗版分发，也不提供绕过系统安全机制的现成二进制。

所有远端下载 URL 均使用 HTTPS；远端二进制/引擎资源都必须依据索引或发布记录中的
SHA-256 摘要校验通过后才使用。用户导入的插件、deb、IPA 和本地 Preset 仅保存在
用户设备或用户自己的构建目录中，开源仓库不会上传这些文件。

## 8. 其他可能出现的依赖

如果后续 CoreKit、Patcher、RootBridge 或 App 引入新的第三方源码（例如 zip 解压、
Mach-O 解析、JSON、SHA-256、压缩库），必须在合并前补充：

1. 上游仓库 URL 与固定 commit/tag；
2. 许可证全名与 LICENSE 全文（放入 `Licenses/` 并随 `.app/Resources/Licenses/` 分发）；
3. 是源码编译、系统库链接、预编译二进制还是可选下载；
4. 是否进入 App 包、helper 包或仅用于宿主测试；
5. 对 GPL-3.0-or-later / AGPL-3.0 组合义务的说明。

本文件中的提交和 SHA-256 由 `Scripts/fetch_deps.py` 写入
`Vendor/UPSTREAM-PINS.json`；若实际拉取结果与本文件不一致，以该 JSON、构建日志和
`THIRD-PARTY-SOURCE.txt` 为准，并应同步更新本文件。
