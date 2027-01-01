# TrollStore RootHelper 2.1.1 退出码核对表

来源：`$REF/TrollStore/RootHelper/main.m`，commit
`88424f683b2a08f34a3f88985f790f97d84ce1df`。行号为该固定版本的实际源码行。

> 官方没有集中的 `#define` 错误码枚举；下表按 `return N` 的实际位置整理。
> 182/184 在 `signApp()` 中返回，`installApp()` 会把它们作为非致命警告继续处理；
> 但进程最终退出码仍可能是 182/184，因此 `WCCommandResult.succeeded` 严格定义为
> `exitCode == 0`，UI 应通过 `nonFatalWarning` / 原始退出码显示警告而不是伪装成功。

| 退出码 | 官方含义 | 关键位置 |
|---:|---|---|
| `0` | 成功；`installApp()` 末尾返回 0 | `main.m:1087`；`main` 中 `ret` 初始为 0（约 1541） |
| `-1` | `argc <= 1`，或 `getuid() != 0`（日志：`trollstorehelper has to be run as root.`） | `main.m:1525`、`1527-1530` |
| `-3` | 命令参数数量不足（不同命令分支分别检查；install 要求至少命令+路径） | `main.m:1545`、`1555`、`1563`、`1584`、`1600`、`1606`、`1670`、`1686`、`1694`、`1711` |
| `166` | IPA 不存在或当前进程无法访问 | `installIpa()`，`main.m:1197` |
| `167` | IPA 中找不到 `Payload/*.app` | `installApp()`，`main.m:875` |
| `168` | IPA 解压失败；`extract()` 返回非 0 | `installIpa()`，`main.m:1205-1209` |
| `169` | 更新包解压失败 | `main.m:1259`（`installIpa` 更新路径） |
| `170` | 创建容器/临时复制失败：installd 占位安装前临时复制失败，或 custom MCM 容器创建失败 | `main.m:980`、`1017` |
| `171` | 目标容器已有 app bundle，且该容器没有 TrollStore active marker、未传 `force`。即“同名/同 bundle id 的非 TrollStore 应用”冲突 | `main.m:921-926` |
| `172` | 找不到/无法读取 `Info.plist` | `signApp()` `main.m:555`；`installApp()` `main.m:885` |
| `173` | `ldid` 未安装或不可用 | `signAdhoc()`，`main.m:513` |
| `174` | Info.plist 声明的主可执行文件不存在 | `main.m:560` |
| `175` | ldid 签名返回非 0 | `main.m:541-548` |
| `176` | 主可执行路径或 bundle id 缺失 | `main.m:558`、`878` |
| `177` | 创建 TrollStore active marker 失败 | `main.m:1043-1050` |
| `178` | 覆盖安装写入失败：旧版 App 本体已移除但新版本写入未完成，最常见原因是存储空间不足；数据容器保留。WhaleCompat 会尝试用留存的原版本/基线包恢复图标 | `main.m:955-960`、`1028-1033` |
| `179` | 目标属于系统内置 App、受保护的 TrollStore 本体，或命中不可变 bundle id；官方安装器在未修改任何内容前拦截 | `main.m:880-883` |
| `180` | 主二进制 FairPlay 加密且 CoreTrust bypass 无法处理；Lite 模式同样在主二进制加密时 fatal | `main.m:738-745`、`783-790`；IPA 入口注释 `1191` |
| `181` | LaunchServices 注册/刷新失败，安装容器被删除 | `main.m:1057-1061` |
| `182` | **非致命警告，但安装器返回非零退出码（未视为成功）**：需要开发者模式；`armDeveloperMode()` 成功且此前未启用时返回。`installApp()` 注释明确为 non-fatal | `signApp()` `main.m:768-770`；`installApp()` 处理 `898-908`、`1066-1073` |
| `183` | **致命**：开发者模式 arm 失败 | `main.m:1074-1078` |
| `184` | **非致命警告，但安装器返回非零退出码（未视为成功）**：主程序已处理，但存在额外加密二进制（扩展/内嵌二进制等）；`installApp()` 会记录警告并在最后返回 184 | `main.m:802-804`、`898-908`、`1081-1085` |
| `185` | CoreTrust bypass 失败（非加密、非不支持类型的其它错误） | `main.m:753-756` |

## 命令参数顺序与 WhaleCompat 白名单

官方 `main()` 约在 `main.m:1522-1729` 分派，包含 `install`、`uninstall`、
`uninstall-path`、`refresh`、`refresh-all`、`url-scheme`、`reboot`、
`enable-jit`、`modify-registration`、`transfer-apps`、`install-trollstore`、
`uninstall-trollstore`、`install-ldid`、`install-persistence-helper`、
`uninstall-persistence-helper`、`register-user-persistence-helper`、
`check-dev-mode`、`arm-dev-mode`。

WhaleCompat wrapper 在进入官方 `main` 前使用 `WCCommandFilter.h` 校验完整
argv，仅放行：

```text
version
selftest
list-installed
extract <bundleId> <absolute-out.ipa>
install [force] [custom|installd] [skip-uicache] <absolute.ipa>
```

被拒绝的命令统一返回 **204**，包括 `uninstall`、`uninstall-path`、
`install-persistence-helper`、`uninstall-persistence-helper`、
`uninstall-trollstore`、`reboot`、`transfer-apps`、`modify-registration`
以及官方源码中的其他未列入白名单命令。wrapper 不再有默认转发通道。

官方 `install` 语法仍为：

```text
install [force] [installd|custom] [skip-uicache] <ipaPath>
```

- `install` 的 `force`、`installd`、`skip-uicache` 均通过 `args containsObject:` 判断，
  路径始终是 `args.lastObject`，因此 2.1.1 中选项位置不要求严格固定；WhaleCompat
  白名单允许这些 token 任意顺序，但每个 token 最多一次，且只允许一个安装方法。
- `custom` 不是 `install` 分支显式判断的 token；不传 `installd` 时使用默认 custom MCM
  安装路径。TrollStore 自身 app 侧会传 `custom`，保留它可与上游调用一致。
- `uninstall` / `uninstall-path` 仍存在于官方源码，但当前 App 和 wrapper 均不调用；
  这是为了避免删除用户 data/group 容器。
- 官方 `RootHelper/main.m` 没有 `list` 子命令；`list-installed`、`extract`、
  `version`、`selftest` 是 WhaleCompat 扩展。

## WhaleCompat 扩展码

| 码 | 含义 |
|---:|---|
| `200` | 扩展命令参数错误 |
| `201` | 指定 bundle id 的已安装应用不存在 |
| `202` | 复制应用/创建临时目录失败 |
| `203` | 归档 ZIP 失败 |
| `204` | WhaleCompat argv 白名单拒绝：命令不存在、参数数量/字符/路径不合法、选项重复或使用了被禁用的官方子命令 |

`extract` 发现任意 Mach-O 的 `cryptid != 0` 时返回官方加密码 **180**，不使用 200+，
便于 UI 复用同一套“FairPlay 加密不可导出”提示。
