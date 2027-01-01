# WhaleCompat install-helper

本目录是 WhaleCompat 自编译的 RootHelper 包装层。它**不修改官方 TrollStore
2.1.1 `RootHelper/main.m` 的安装语义**：

- 官方 `main` 在编译时通过 `-Dmain=trollstore_root_main` 改名；
- `WCInstallHelperExtra.m` 的新 `main` 首先调用纯 C 的
  `WCCommandFilter.h` 校验完整 `argv`；
- 仅放行 `version`、`selftest`、`list-installed`、`extract` 和严格参数形式的
  `install`；`install` 校验通过后才转发给 `trollstore_root_main`；
- 其他所有命令（包括 `uninstall`、`uninstall-path`、
  `install-persistence-helper`、`uninstall-persistence-helper`、
  `uninstall-trollstore`、`reboot`、`transfer-apps`、`modify-registration`
  等）一律返回 **204**，不存在默认 fallthrough 到官方 `main` 的通道。

固定上游：

- 仓库：`https://github.com/opa334/TrollStore`
- Commit：`88424f683b2a08f34a3f88985f790f97d84ce1df`
- 官方目录：`RootHelper/`、`Shared/`、`ChOma/`、`Exploits/fastPathSign/`
- License：上游 `LICENSE`（Debian copyright 格式；主体 MIT，`uicache.m` 等个别文件为 BSD-4-Clause）。

## 扩展命令

### `version`

输出单行 JSON：

```json
{"helperApi":1,"base":"TrollStore-RootHelper-2.1.1","upstreamCommit":"88424f683b2a08f34a3f88985f790f97d84ce1df"}
```

退出码 `0`。

### `selftest`

输出 JSON，包含 `uid`、`gid`、`isRoot`、三个容器目录可读性，以及官方 `install`
缺参探测结果。退出码始终为 `0`（探测失败通过字段表达，避免把诊断命令本身变成安装错误）。

### `list-installed`

扫描：

- `/var/containers/Bundle/Application/<UUID>/*.app`
- `/Applications/*.app`
- 常见 rootless stash 路径

输出**单行 JSON 数组**，字段严格为：

```text
bundleId,name,version,build,path,minOS,isTrollStore,isEncrypted,isSystem,sizeBytes
```

`isTrollStore` 检查 app bundle 或其父容器中的 `_TrollStore` / `_TrollStoreLite`。
`isEncrypted` 读取 Mach-O `LC_ENCRYPTION_INFO(_64).cryptid`，不解密二进制。

### `extract <bundleId> <outIpaPath>`

1. 找到目标 `.app`；
2. 递归扫描所有 Mach-O；任一 `cryptid != 0` 时输出 JSON 错误并返回 **180**；
3. 校验输出路径为绝对 `.ipa` 路径、无 `..` 段，并创建父目录；若目标是已存在目录则拒绝；
4. 复制到临时目录，保留 `Payload/<AppName>.app/...`；
5. 使用零依赖 store-only ZIP writer（`WCZipWriter.m`）写入临时文件，成功后替换目标路径。

扩展错误码：

| 码 | 含义 |
|---:|---|
| 200 | 参数错误 |
| 201 | 未找到 bundle id 对应应用 |
| 202 | 复制/创建临时目录失败 |
| 203 | ZIP 打包失败 |
| 204 | argv 不在白名单、参数形式非法，或请求了被禁用的官方命令（含卸载、持久化助手、重启、转移应用等） |

FairPlay 加密仍复用官方主二进制加密退出码 **180**。

## 命令白名单

`WCCommandFilter.h` 是纯 C、`static inline` 的 argv 校验器，可被
`WCInstallHelperExtra.m` 直接包含，也可在 Linux 上用系统 `cc`/`clang`
编译真实单测。允许的精确形式为：

```text
version
selftest
list-installed
extract <bundleId> <absolute-out.ipa>
install [force] [custom|installd] [skip-uicache] <absolute.ipa>
```

- `version`、`selftest`、`list-installed` 只允许 `argc == 2`。
- `extract` 只允许 `argc == 4`；bundle id 长度 1–255，仅含
  `[A-Za-z0-9.-]`，首字符为字母/数字，不得含 `..`，不得使用
  `com.apple.` 或 `com.opa334.trollstore` 前缀；输出必须是绝对路径、
  以 `.ipa` 结尾、无 `..` 段和控制字符。
- `install` 的中间 token 只能是 `force`、`custom`、`installd`、
  `skip-uicache`，每个最多一次；最终参数必须是绝对 `.ipa` 路径，不能以
  `-` 开头，不能含 `..` 或换行/控制字符。选项顺序不强制，以兼容官方
  `containsObject:` 解析。
- 所有其他命令返回 **204**，包括但不限于：`uninstall`、
  `uninstall-path`、`install-persistence-helper`、
  `uninstall-persistence-helper`、`uninstall-trollstore`、`reboot`、
  `transfer-apps`、`modify-registration`、`refresh`、`refresh-all`、
  `url-scheme`、`enable-jit`、`install-trollstore`、`install-ldid`、
  `register-user-persistence-helper`、`check-dev-mode`、`arm-dev-mode`。

## 官方命令语法（2.1.1 实测）

`RootHelper/main.m` 的 `main` 解析位于约 1522–1729 行。官方源码仍包含
`uninstall`、`uninstall-path` 等分支，但 WhaleCompat wrapper 不会把这些
argv 转发给官方 `main`：

```text
install [force] [installd|custom] [skip-uicache] <ipaPath>
```

- `install` 只显式判断参数中是否包含 `force`、`installd`、`skip-uicache`；
  路径始终取 `args.lastObject`。
- `custom` 不是 `install` 分支显式识别的布尔选项，但 TrollStore 自身会传它；
  不传 `installd` 时官方默认走 custom MCM 容器安装路径。
- `uninstall` / `uninstall-path` 仍存在于官方源码，但已被 wrapper 白名单拒绝；
  RootBridge 也不再调用它们，以避免删除应用数据和共享容器。
- 官方没有 `list` 子命令；`list-installed`、`extract`、`version`、
  `selftest` 是 WhaleCompat 扩展。

## 构建

推荐在 macOS + Xcode/Command Line Tools + Theos 依赖环境执行：

```sh
python3 Scripts/roothelper/vendor_roothelper.py \
  --src /path/to/TrollStore \
  --output Vendor/TrollStore

# ChOma 是 git submodule；若 Vendor/TrollStore/ChOma/src 为空：
python3 Scripts/roothelper/vendor_roothelper.py \
  --src /path/to/TrollStore \
  --output Vendor/TrollStore \
  --fetch-choma

python3 Scripts/roothelper/build_install_helper.py \
  --vendor Vendor/TrollStore \
  --output build/install-helper \
  --sdk iphoneos \
  --minos 15.0 \
  --ldid /path/to/ldid
```

也可以使用包装脚本：

```sh
Sources/Helper/Scripts/build_install_helper.sh \
  --src /path/to/TrollStore
```

构建脚本解析官方 `RootHelper/Makefile` 的源文件分组：

```make
$(wildcard *.m)
$(wildcard ../Shared/*.m)
$(wildcard ../ChOma/src/*.c)
../Exploits/fastPathSign/src/coretrust_bug.c
../Exploits/fastPathSign/src/codesign.m
```

链接官方 Makefile 列出的 framework：

- `CoreTelephony`
- private frameworks：`SpringBoardServices`、`BackBoardServices`、
  `MobileContainerManager`、`FrontBoardServices`、`RunningBoardServices`
- 库：`archive`、`crypto`

脚本默认生成 arm64、`-miphoneos-version-min=15.0`、`-fobjc-arc`，并用：

```sh
ldid -S Sources/Helper/install-helper.entitlements -Cadhoc build/install-helper
```

签名。构建报告 JSON 包含源文件、完整编译/链接/签名命令、实际 minOS 和 SHA-256。

## 打包进 App

Build 负责人需要把产物放到：

```text
WhaleCompat.app/install-helper
```

即 `Bundle.main.bundlePath` 根目录，而不是 `PlugIns/` 或 `Frameworks/`。
`RootBridge.findBundledExecutable("install-helper")` 会检查：

- 文件存在且可执行；
- Mach-O minOS 不高于当前宿主 iOS；
- 可执行文件能被 `posix_spawn` 启动。

## 外壳与 Helper 权限分工

外壳 `WhaleCompat.app` 建议携带 TrollStore 同款五项核心权限：

```text
platform-application
com.apple.private.security.no-sandbox
com.apple.private.persona-mgmt
com.apple.private.security.storage.AppBundles
com.apple.private.security.storage.AppDataContainers
```

`RootBridge` 使用官方 `Shared/TSUtil.m spawnRoot()` 的 persona 序列：

```c
posix_spawnattr_set_persona_np(&attr, 99, POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
posix_spawnattr_set_persona_uid_np(&attr, 0);
posix_spawnattr_set_persona_gid_np(&attr, 0);
```

RootBridge 还在 `runCommand`/`runCommandAsync` 内做第二层守卫：只有
`install-helper` 的 `install`，以及 mobile 提取失败后的只读 `extract`
重试，才允许请求 persona 99；`version`、`selftest`、`list-installed`
始终以 mobile persona 运行。`install-helper` 自身的 argv 白名单是第三层
边界。子进程同时设置 `POSIX_SPAWN_SETPGROUP`，取消时先 `SIGTERM` 进程组，
2 秒后 `SIGKILL`。`install-helper` 的 entitlements 是官方 RootHelper 权限的超集，
额外加入 `storage.AppDataContainers`；当前 App 不通过 helper 卸载或删除
数据容器。

## 真机验证边界

当前 Linux 构建环境没有 iPhoneOS SDK、Theos private frameworks 和 ldid，因此只能：

- 运行纯 Swift 逻辑测试；
- 对 Python vendor/build 脚本做语法、复制、参数生成和 dry-run 检查；
- 静态检查 ObjC 源码。

完整编译、ldid 签名、persona 99 提权、安装/卸载/导出必须在 macOS 与已签名真机
环境验证，不能把 dry-run 当成真机安装成功。
