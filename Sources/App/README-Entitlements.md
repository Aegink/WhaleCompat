# WhaleCompat Entitlements 说明

`WhaleCompat.entitlements` 只保留 TrollStore 安装与 RootBridge 运行所需的 5 个系统识别键。键名必须逐字使用完整反向 DNS 形式，不能使用 `no-sandbox`、`persona-mgmt`、`storage.AppDataContainers` 等简称：

| UI/文档简称 | 必须写入 plist 的完整键 | 值 |
|---|---|---|
| 平台应用 | `platform-application` | `true` |
| 无沙盒 | `com.apple.private.security.no-sandbox` | `true` |
| 人设管理 | `com.apple.private.persona-mgmt` | `true` |
| 容器存储 | `com.apple.private.security.storage.AppDataContainers` | `true` |
| App Bundle 存储 | `com.apple.private.security.storage.AppBundles` | `true` |

绝对不要加入以下键：

- `get-task-allow`
- `run-unsigned-code`
- `dynamic-codesigning`
- `com.apple.private.skip-library-validation`
- `com.apple.private.cs.debugger`

## 构建注意

1. 不要在 Xcode 中开启 **Automatically manage signing**，否则 Apple 描述文件会剥离这些私有/平台权限。
2. 建议使用手动签名：`CODE_SIGN_STYLE=Manual`、`CODE_SIGN_IDENTITY=""`，最终由 TrollStore 安装链路或 `ldid` 使用本文件重新签名。
3. 若 Build 脚本使用 `ldid -SWhaleCompat.entitlements WhaleCompat`，应在最终 `.app` 生成后执行，避免 Xcode 签名阶段覆盖。
4. UI 中可以用“无沙盒”“人设管理”等中文简称展示，但实际 entitlements plist、`ldid` 参数和安装后的 CodeSigning 权限必须使用上表完整键名。
5. 这些权限仅用于本机文件容器、安装辅助与 TrollStore 生态兼容；小鲸兼容不提供绕过 FairPlay 解密、盗版分发或专有插件。
