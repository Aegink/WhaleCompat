#!/usr/bin/env python3
"""Generate dist/release-notes.md for the GitHub Release steps.

Reads dist/SHA256SUMS.txt and GitHub Actions environment variables so the
workflow YAML stays free of large multi-line heredocs.
"""

from __future__ import annotations

import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DIST = ROOT / "dist"

REPO = "Aegink/WhaleCompat"
TIPALATEST = f"https://github.com/{REPO}/releases/download/tipa-latest"


def _download(name: str) -> str:
    return f"{TIPALATEST}/{name}"


def main() -> int:
    sha = os.environ.get("GITHUB_SHA", "unknown")
    repo = os.environ.get("GITHUB_REPOSITORY", REPO)
    ref = os.environ.get("GITHUB_REF", "")
    tag = os.environ.get("GITHUB_REF_NAME", "") or ref.rsplit("/", 1)[-1]
    sums = ""
    sums_path = DIST / "SHA256SUMS.txt"
    if sums_path.exists():
        sums = sums_path.read_text(encoding="utf-8").strip()

    archive_url = f"https://github.com/{repo}/archive/{sha}.tar.gz"

    body = f"""## WhaleCompat {tag}

> 本包由 GitHub Actions（`macos-15`）在干净 checkout 上自动编译、签名并打包，
> 未内嵌 Encore 预编译引擎包。源码提交：`{sha}`。

### 下载（固定直链，文件名不随版本变化）

- 主包：{_download("WhaleCompat.tipa")}
- 最新别名：{_download("WhaleCompat-latest.tipa")}
- 固定 1.0.0 别名：{_download("WhaleCompat-1.0.0.tipa")}
- 校验和：{_download("SHA256SUMS.txt")}
- Release 页面：<https://github.com/{repo}/releases/tag/tipa-latest>

`WhaleCompat.tipa`、`WhaleCompat-latest.tipa`、`WhaleCompat-1.0.0.tipa`
三者字节完全一致（仅文件名不同）。可对照同 Release 的 `SHA256SUMS.txt`
逐行校验（格式为 `<sha256>  <文件名>`）。

### 安装与首次使用建议

1. 在 TrollStore 中通过 `+` 导入 `.tipa`，或用文件 App / Safari / AirDrop 分享到 TrollStore。
2. 外壳 App 部署目标为 **iOS 17.0**（首发 iPhone 15 Pro / iOS 17.0）；随包
   `patch-helper`、`install-helper`、`ldid`、`WhaleSim.dylib` 最低系统仍为 **15.0**。
3. **首次在真机安装或转换时，强烈建议先用「共存分身」模式试装。**
   当目标 IPA 与已装原版同 Bundle ID 时，默认策略为非直接覆盖：使用
   `bundleIdMode="sibling"` 会把主 App 及其扩展的 Bundle ID 真实改写为
   `<原 Bundle ID>.whale`（例如 `com.example.app.whale`），与原版独立共存，
   不覆盖、不卸载原版；App 默认 `preferDirectInstall` 为 `false`，即默认优先
   共存分身，仅在用户明确选择直装时才覆盖同名应用。

### 默认安全策略

WhaleCompat 默认开启以下保护，降低对系统与已装应用的影响：

- 目标 App 的危险私有 entitlements 会被无条件清洗并经过安装门禁；
- 保护系统 App 与 TrollStore 自身，禁止对其执行高危写入/替换；
- 高危扩展注入（可能破坏系统或原应用）被拦截；
- 安装/root 操作使用 helper 白名单，仅放行必要的固定子命令；
- 磁盘空间底线为 `max(8 GiB, 可用空间的 10%)`，不足时拒绝继续，避免写满设备；
- 安装失败码 `178` 等场景支持自动恢复/回滚尝试。

### 校验和（SHA-256）

```text
{sums or '(SHA256SUMS.txt missing)'}
```

### 协议边界与第三方组件

- **主程序、CoreKit、Swift 引擎、Patcher/RootBridge 胶水与构建脚本**：
  **GPL-3.0-or-later**（源码头 SPDX 为 `GPL-3.0-or-later`）。
- **`ldid`**：AGPL-3.0（精确提交
  `a23f0faadd29ec00a6b7fb2498c3d15af15a7100`，tag `v2.1.5`）。它被编译为独立
  可执行文件，在 App 内通过 `posix_spawn` 作为**独立子进程**调用，不与主程序或
  helper 静态/动态链接；按 GPLv3 第 13 条组合，AGPL 条款仅约束 ldid 部分。
  完整 AGPL 文本、精确对应源码与可复现构建命令随包提供（`Resources/Licenses/`、
  `ldid-COPYING.txt`、`ldid-SOURCE-INFO.txt`、`THIRD-PARTY-SOURCE.txt`），
  Release 另附 `ldid-corresponding-source.tar.gz`（含该 commit 完整源码与 `COPYING`）。
- **ChOma**：MIT，精确提交
  `964023ddac2286ef8e843f90df64d44ac6a673df`（Copyright (c) 2023 Lars Fröder）。
- **OpenSSL 3.2.1**（ChOma 自带 iOS 静态库 `libcrypto.a`）：Apache-2.0。
- **TrollStore RootHelper**：精确提交
  `88424f683b2a08f34a3f88985f790f97d84ce1df`（2.1.1）；`Files: *` 为 MIT，
  `RootHelper/uicache.m` 为 BSD-4-Clause。
- **Encore-Lite**：GPL-3.0，精确提交
  `21b9b75374254f456eb44e32f0ff9b6282a5fef8`（0.6.10）；`patch-helper` 为其
  衍生代码。**公开 `.tipa` 不内嵌其预编译 deb/Engine Pack**（版权隔离），设备端
  仅从官方 HTTPS 源 `https://repo.px86.dev/Packages` 按 `Packages` 索引的
  SHA-256 强校验拉取，也可手动导入用户自行下载的官方 `.deb`。
- **zsign**：默认不下载、不编译、不链接、不分发；仅在显式 `--with-zsign` 时作为
  可选参考源码。
- 本项目**不含、不内置、不下载、不捆绑** Muse / MusePlus / MuseCompat / LCSign
  等任何专有文件、文案、配置或 `.lcres` 资源。

完整声明见随包与 Release 资产 `THIRD_PARTY_NOTICES.md`，许可证全文见
`Resources/Licenses/` 与 Release 资产 `THIRD-PARTY-LICENSES.tar.gz`。

### 源码与复现

- 本次提交的 GitHub 自动源码归档（zip / tar.gz，即完整源码快照）：
  {archive_url}
- 复现构建：

```bash
python3 Scripts/fetch_deps.py
brew install openssl@3 libarchive pkg-config
python3 Scripts/generate_appicon.py
bash Scripts/build.sh --release --no-bundled-engine
```

仅处理用户合法拥有且已解密（`cryptid=0`）的 IPA；不破解 FairPlay DRM、不绕过付费、
不支持盗版分发。更多说明见仓库 `README.md`、`安装与使用说明.md` 与
`架构与构建说明.md`。
"""

    DIST.mkdir(parents=True, exist_ok=True)
    out = DIST / "release-notes.md"
    out.write_text(body, encoding="utf-8")
    print(out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
