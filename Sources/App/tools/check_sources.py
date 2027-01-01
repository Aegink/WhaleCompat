#!/usr/bin/env python3
"""WhaleCompat App 外壳静态检查。

本机没有 iPhoneOS SDK，无法链接 SwiftUI；本脚本只做确定性的源码结构检查，
不声称完成真机编译或运行验证。
"""
from __future__ import annotations

import json
import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
APP = Path(__file__).resolve().parents[1]
ERRORS: list[str] = []
WARNINGS: list[str] = []

ALLOWED_WHALE_CORE = {
    "probeIPA", "probeBinary", "inspectPlugin", "extractDebPlugin",
    "importPluginPackage", "runConversion", "cancelCurrentConversion",
    "validateIPA", "sha256OfFile",
}
ALLOWED_ROOT_BRIDGE = {
    "findBundledExecutable", "runCommand", "runCommandAsync", "cancelCommand",
    "installIPA", "installViaURLScheme", "openInTrollStore", "shareFile",
    "uninstallApp", "listInstalledApps", "extractInstalledApp",
    "trollStoreVersion", "runSelfTest",
}


def strip_comments_and_strings(source: str) -> str:
    out: list[str] = []
    i = 0
    n = len(source)
    state = "code"  # code, line_comment, block_comment, string, multiline_string
    string_quote = ""
    while i < n:
        c = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        if state == "code":
            if c == "/" and nxt == "/":
                state = "line_comment"; i += 2; continue
            if c == "/" and nxt == "*":
                state = "block_comment"; i += 2; continue
            if c == '"':
                state = "string"; string_quote = '"'; out.append(" "); i += 1; continue
            if c == "'":
                state = "string"; string_quote = "'"; out.append(" "); i += 1; continue
            out.append(c); i += 1; continue
        if state == "line_comment":
            if c == "\n":
                state = "code"; out.append("\n")
            else:
                out.append(" ")
            i += 1; continue
        if state == "block_comment":
            if c == "*" and nxt == "/":
                state = "code"; i += 2; continue
            out.append("\n" if c == "\n" else " "); i += 1; continue
        if state == "string":
            if c == "\\":
                i += 2; out.extend("  "); continue
            if c == string_quote:
                state = "code"; out.append(" "); i += 1; continue
            out.append("\n" if c == "\n" else " "); i += 1; continue
    return "".join(out)


def check_brackets(path: Path, source: str) -> None:
    stripped = strip_comments_and_strings(source)
    pairs = {")": "(", "]": "[", "}": "{"}
    stack: list[tuple[str, int]] = []
    for lineno, line in enumerate(stripped.splitlines(), 1):
        for ch in line:
            if ch in "([{":
                stack.append((ch, lineno))
            elif ch in ")]}":
                if not stack or stack[-1][0] != pairs[ch]:
                    ERRORS.append(f"{path.relative_to(ROOT)}:{lineno}: 括号不匹配 '{ch}'")
                    return
                stack.pop()
    if stack:
        ch, lineno = stack[-1]
        ERRORS.append(f"{path.relative_to(ROOT)}:{lineno}: 未闭合的 '{ch}'")


def check_placeholders(path: Path, source: str) -> None:
    for lineno, line in enumerate(source.splitlines(), 1):
        if re.search(r"\b(TODO|FIXME|XXX)\b", line, re.I):
            ERRORS.append(f"{path.relative_to(ROOT)}:{lineno}: 存在未完成标记 {line.strip()}")
        if "fatalError" in line and re.search(r'"(TODO|FIXME|未实现|占位)', line, re.I):
            ERRORS.append(f"{path.relative_to(ROOT)}:{lineno}: 空壳 fatalError")
    # 函数体只有 fatalError 的极简占位：允许错误处理，但禁止 TODO 语义。
    for match in re.finditer(r"func\s+\w+[^{]*\{\s*fatalError\([^)]*\)\s*\}", source, re.S):
        if re.search(r"TODO|FIXME|not implemented|未实现", match.group(0), re.I):
            ERRORS.append(f"{path.relative_to(ROOT)}: 存在 TODO 空函数")


def check_objc_calls(path: Path, source: str) -> None:
    for match in re.finditer(r"\bWhaleCore\.([A-Za-z_][A-Za-z0-9_]*)", source):
        method = match.group(1)
        if method not in ALLOWED_WHALE_CORE:
            ERRORS.append(f"{path.relative_to(ROOT)}: 调用了契约外 WhaleCore.{method}")
    for match in re.finditer(r"\bRootBridge\.shared\.([A-Za-z_][A-Za-z0-9_]*)", source):
        method = match.group(1)
        if method not in ALLOWED_ROOT_BRIDGE:
            ERRORS.append(f"{path.relative_to(ROOT)}: 调用了契约外 RootBridge.{method}")


def check_plists() -> None:
    for name in ["Info.plist", "WhaleCompat.entitlements"]:
        path = APP / name
        if not path.exists():
            ERRORS.append(f"缺少 {name}")
            continue
        try:
            with path.open("rb") as f:
                plist = plistlib.load(f)
        except Exception as exc:  # noqa: BLE001
            ERRORS.append(f"{name} 无法解析: {exc}")
            continue
        if name == "WhaleCompat.entitlements":
            expected = {
                "platform-application",
                "com.apple.private.security.no-sandbox",
                "com.apple.private.persona-mgmt",
                "com.apple.private.security.storage.AppDataContainers",
                "com.apple.private.security.storage.AppBundles",
            }
            legacy_short_keys = {
                "no-sandbox",
                "persona-mgmt",
                "storage.AppDataContainers",
                "storage.AppBundles",
            }
            actual = set(plist.keys())
            if actual != expected:
                ERRORS.append(f"entitlements 键必须恰好为 5 个完整键，实际 {sorted(actual)}")
            for key, value in plist.items():
                if value is not True:
                    ERRORS.append(f"entitlements.{key} 必须为 true")
            raw_entitlements = (APP / "WhaleCompat.entitlements").read_text()
            for legacy in legacy_short_keys:
                if re.search(rf"<key>{re.escape(legacy)}</key>", raw_entitlements):
                    ERRORS.append(f"entitlements 残留简写键 {legacy}，必须替换为完整系统键名")
            forbidden = {
                "get-task-allow", "run-unsigned-code", "dynamic-codesigning",
                "com.apple.private.skip-library-validation",
                "com.apple.private.cs.debugger",
            }
            overlap = forbidden & actual
            if overlap:
                ERRORS.append(f"entitlements 含禁止键: {sorted(overlap)}")
        else:
            required = {
                "CFBundleDisplayName": "WhaleCompat",
                "CFBundleShortVersionString": "1.0.0",
                "CFBundleVersion": "1",
                "MinimumOSVersion": "17.0",
                "UIFileSharingEnabled": True,
                "LSSupportsOpeningDocumentsInPlace": True,
                "UIRequiredDeviceCapabilities": ["arm64"],
            }
            for key, value in required.items():
                if plist.get(key) != value:
                    ERRORS.append(f"Info.plist.{key} 应为 {value!r}，实际 {plist.get(key)!r}")
            if "com.apple.itunes.ipa" not in json.dumps(plist.get("CFBundleDocumentTypes", [])):
                ERRORS.append("Info.plist 未声明 com.apple.itunes.ipa 文档类型")
            imported = plist.get("UTImportedTypeDeclarations", [])
            if not any("ipa" in json.dumps(item) and "tipa" in json.dumps(item) for item in imported):
                ERRORS.append("UTImportedTypeDeclarations 未同时声明 ipa/tipa")


def check_assets() -> None:
    icon_json = APP / "Assets.xcassets" / "AppIcon.appiconset" / "Contents.json"
    if not icon_json.exists():
        ERRORS.append("缺少 AppIcon Contents.json")
    else:
        try:
            data = json.loads(icon_json.read_text())
            images = data.get("images", [])
            if not images or images[0].get("size") != "1024x1024":
                ERRORS.append("AppIcon Contents.json 未配置 1024x1024 单尺寸")
            icon = APP / "Assets.xcassets" / "AppIcon.appiconset" / images[0].get("filename", "")
            if not icon.exists():
                # The raster icon is a build-time generated, git-ignored
                # artifact (Scripts/generate_appicon.py). A clean clone must
                # still pass static checks; CI generates it before xcodebuild.
                WARNINGS.append(
                    f"图标文件尚未生成（运行 python3 Scripts/generate_appicon.py）: {icon}"
                )
            else:
                try:
                    from PIL import Image
                    with Image.open(icon) as im:
                        if im.size != (1024, 1024):
                            ERRORS.append(f"图标尺寸不是 1024x1024: {im.size}")
                except ImportError:
                    WARNINGS.append("PIL 不可用，跳过 PNG 尺寸检查")
        except Exception as exc:  # noqa: BLE001
            ERRORS.append(f"AppIcon JSON 非法: {exc}")

    accent = APP / "Assets.xcassets" / "AccentColor.colorset" / "Contents.json"
    if not accent.exists():
        ERRORS.append("缺少 AccentColor Contents.json")
    else:
        json.loads(accent.read_text())


def check_reachability() -> None:
    swift_files = list(APP.rglob("*.swift"))
    all_text = "\n".join(p.read_text(errors="ignore") for p in swift_files)
    for path in swift_files:
        text = path.read_text(errors="ignore")
        for match in re.finditer(r"(?:struct|class|enum)\s+([A-Za-z_][A-Za-z0-9_]*View)\b", text):
            name = match.group(1)
            count = len(re.findall(rf"\b{re.escape(name)}\b", all_text))
            if count <= 1:
                ERRORS.append(f"{path.relative_to(ROOT)}: 页面 {name} 没有被任何导航/Sheet 引用")
    if "RootTabView" not in all_text or "@main" not in (APP / "WhaleCompatApp.swift").read_text():
        ERRORS.append("缺少 @main 或 RootTabView 入口")
    for tab in ["WorkspacesView", "PluginLibraryView", "InstalledAppsView", "HistoryDiagnosticsView", "SettingsView"]:
        if tab not in all_text:
            ERRORS.append(f"根 Tab 缺少 {tab}")


def main() -> int:
    if not APP.exists():
        print(f"App 目录不存在: {APP}", file=sys.stderr)
        return 2

    for path in APP.rglob("*"):
        if path.suffix not in {".swift", ".c", ".h"}:
            continue
        source = path.read_text(errors="ignore")
        check_brackets(path, source)
        check_placeholders(path, source)
        if path.suffix == ".swift":
            check_objc_calls(path, source)

    check_plists()
    check_assets()
    check_reachability()

    for warning in WARNINGS:
        print(f"WARN: {warning}")
    if ERRORS:
        print("静态检查失败：", file=sys.stderr)
        for error in ERRORS:
            print(f"ERROR: {error}", file=sys.stderr)
        return 1
    print(f"OK: 已检查 {len(list(APP.rglob('*.swift')))} 个 Swift 文件、C/头文件、Plist、entitlements、Assets 与页面入口。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
