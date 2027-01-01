#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
安全收尾静态核查（只读，不修改任何源码）。
被 run_tests.sh 在纯 Foundation 单测之后调用。
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SRC = ROOT / "Sources"

failures = []
checks = 0


def read(rel: str) -> str:
    p = SRC / rel
    if not p.exists():
        failures.append(f"缺少文件: {rel}")
        return ""
    return p.read_text(encoding="utf-8")


def assert_true(cond: bool, label: str):
    global checks
    checks += 1
    if cond:
        print(f"  ok - {label}")
    else:
        failures.append(label)
        print(f"  FAIL - {label}")


def assert_contains(text: str, needle: str, label: str):
    assert_true(needle in text, label)


def assert_not_contains(text: str, needle: str, label: str):
    assert_true(needle not in text, label)


print("== 静态核查：ConversionCoordinator")
coord = read("App/Services/ConversionCoordinator.swift")

# 182/184 不得与成功条件出现在同一判定行（旧代码把它们当成功）。
bad_success_lines = []
for i, line in enumerate(coord.splitlines(), 1):
    if ("182" in line or "184" in line):
        if "succeeded" in line or re.search(r"==\s*0\b", line):
            # 允许注释里出现“非 0”等说明，但真正的成功 if 不能并列 182/184。
            if "//" not in line or "||" in line:
                bad_success_lines.append(f"{i}: {line.strip()}")
assert_true(not bad_success_lines,
           "182/184 不再被当作成功分支" + (f"（发现: {bad_success_lines}）" if bad_success_lines else ""))

# 不再有无弹窗自动 force 的 preferDirectInstall 重试分支。
assert_not_contains(coord, "preferDirectInstall",
                    "ConversionCoordinator 不再读取 preferDirectInstall 自动强装")
assert_contains(coord, "shouldPromptForceConfirmation",
                "171 统一走用户确认判定")
assert_contains(coord, "recoverFrom178",
                "新增 178 自动覆盖恢复")
assert_contains(coord, "isRecoveryAttempt",
                "178 恢复带防重入/恢复尝试标记语义")
assert_contains(coord, "force: true",
                "恢复/确认覆盖仍显式 force（由 RootBridge 硬闸兜底）")
assert_contains(coord, "assertConversionDiskSpace",
                "转换前接入磁盘安全预检")
assert_contains(coord, "entitlementsCleanSummary",
                "权限清洗摘要写入日志")

print("== 静态核查：EnginePackRuntime")
engine = read("App/Services/EnginePackRuntime.swift")
extra = read("App/Services/SafetyPolicyExtra.swift")

assert_contains(engine, "SafeTarExtractor.extract",
                "TarArchive.extract 委托安全解包器")
assert_contains(extra, "isSafeArchiveEntryName",
                "解包器校验归档条目名")
assert_contains(extra, "isSafeArchiveSymlinkTarget",
                "解包器校验符号链接目标")
assert_contains(extra, "createSymbolicLink",
                "符号链接统一创建")
assert_contains(extra, "firstSymlinkAncestor",
                "创建链接前检查父目录是否为符号链接")
assert_contains(extra, "unsupportedTypeFlag",
                "拒绝 hardlink/设备/FIFO 等特殊类型")
assert_contains(extra, "extractionBomb",
                "具备解压总量上限")
assert_contains(engine, "isSafeEngineVersion",
                "引擎版本经过安全校验")
assert_contains(engine, "SafePath.isWithin",
                "引擎目录/解析符号链接做根内包含校验")
assert_contains(engine, "removeItem(at: work)",
                "解包临时 work 目录 defer 清理")

print("== 静态核查：WorkspaceStore")
store = read("App/Services/WorkspaceStore.swift")
assert_contains(store, "linkItem", "基线优先同卷硬链接")
assert_contains(store, "copyItem", "硬链接失败降级复制")
assert_contains(store, "isProtectedBundleId", "导入时拒绝受保护 Bundle")
assert_contains(store, "isProtectedBundleId", "探针布尔与策略双重判定")
assert_contains(store, "assertConversionDiskSpace", "磁盘预检方法")
assert_contains(store, "conversionDiskBudget", "接入转换峰值+底线预算")
assert_contains(store, "cleanupOrphanEngineTemp", "孤儿临时目录清理")
assert_contains(store, "pruneDuplicateBaselines", "同原 IPA 基线去重")

print("== 静态核查：视图文案")
settings = read("App/Views/SettingsView.swift")
assert_contains(settings, "直接覆盖安装（了解数据风险）",
                "SettingsView 新 Toggle 标题")
assert_contains(settings, ".whale", "SettingsView 说明优先共存分身")
assert_not_contains(settings, "仅在同名冲突且置信度较低时生成独立 Bundle ID 分身",
                    "移除旧的“仅低置信度分身”描述")

detail = read("App/Views/WorkspaceDetailView.swift")
assert_contains(detail, "共存分身试装", "171 弹窗优先推荐共存分身")
assert_contains(detail, "schema 不兼容", "回滚弹窗含数据库/偏好 schema 警示")
assert_contains(detail, "isHighRiskExtensionPoint", "详情页展示高危扩展警示")
assert_contains(detail, "CoreKit 拦截", "高危扩展说明由 CoreKit 拦截")

installed = read("App/Views/InstalledAppsView.swift")
assert_contains(installed, "不在小鲸内卸载", "卸载按钮改为安全说明弹窗")
assert_contains(installed, "dataContainer", "引用官方卸载会删除 dataContainer")
assert_contains(installed, "groupContainer", "引用 groupContainer 删除行为")
assert_contains(installed, "TrollStore 手动确认", "引导前往 TrollStore 手动卸载")
assert_not_contains(installed, "Button(\"确认卸载\"",
                    "不再提供应用内“确认卸载”按钮")
assert_contains(installed, "retainedInstallURL",
                "171 强装重试保留安装 URL（无确认不自动循环）")

print("== 静态核查：新增纯函数文件")
assert_contains(extra, "shouldAttempt178Recovery", "178 恢复决策纯函数")
assert_contains(extra, "conversionDecision", "磁盘决策纯函数")
assert_contains(extra, "isOrphanTempItem", "孤儿临时清理决策纯函数")
assert_contains(extra, "blockMessage", "CoreKit 错误码中文映射")

print()
if failures:
    print(f"静态核查失败 {len(failures)} 项：")
    for f in failures:
        print(f"  - {f}")
    sys.exit(1)

print(f"静态核查全部通过（{checks} 项）。")
sys.exit(0)
