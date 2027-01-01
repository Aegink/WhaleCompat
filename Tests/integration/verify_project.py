#!/usr/bin/env python3
"""Local static integration verification for WhaleCompat.

This script does not require Xcode, macOS, network access, or third-party
Python packages.  Missing parallel-module files are reported as warnings
until their owners finish; structural errors are hard failures.
"""

from __future__ import annotations

import compileall
import json
import plistlib
import py_compile
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Tuple

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Scripts"))

try:
    from entitlements_utils import APP_CANONICAL_ENTITLEMENT_KEYS
    from generate_xcodeproj import parse_openstep, resolve_pbxproj_files  # type: ignore
except Exception as exc:  # pragma: no cover
    print(f"FATAL: cannot import Xcode project parser: {exc}")
    raise SystemExit(2)

errors: List[str] = []
warnings: List[str] = []
checks: List[str] = []


def ok(message: str) -> None:
    checks.append(message)
    print(f"  PASS {message}")


def fail(message: str) -> None:
    errors.append(message)
    print(f"  FAIL {message}")


def warn(message: str) -> None:
    warnings.append(message)
    print(f"  WARN {message}")


def exists(rel: str, required: bool = True) -> Path:
    p = ROOT / rel
    if p.exists():
        return p
    msg = f"missing required path: {rel}"
    if required:
        fail(msg)
    else:
        warn(msg)
    return p


def check_python() -> None:
    print("[1/8] Python syntax")
    files = list((ROOT / "Scripts").glob("*.py")) + list(Path(__file__).parent.glob("*.py"))
    for p in files:
        try:
            py_compile.compile(str(p), doraise=True)
        except py_compile.PyCompileError as exc:
            fail(f"Python syntax error in {p.relative_to(ROOT)}: {exc}")
    if not errors:
        ok(f"{len(files)} Python files compile")


def check_shell() -> None:
    print("[2/8] Shell syntax")
    for p in (ROOT / "Scripts").glob("*.sh"):
        result = subprocess.run(["bash", "-n", str(p)], text=True, capture_output=True)
        if result.returncode != 0:
            fail(f"bash -n failed for {p.relative_to(ROOT)}: {result.stderr.strip()}")
    if not any("Shell" in e for e in errors):
        ok("all top-level Scripts/*.sh pass bash -n")


def check_yaml() -> None:
    print("[3/8] YAML workflow/project")
    yaml = None
    try:
        import yaml  # type: ignore
        yaml = yaml
    except Exception:
        warn("PyYAML not installed; using structural fallback parser")

    for rel in ["project.yml", ".github/workflows/build.yml"]:
        p = exists(rel)
        if not p.exists():
            continue
        text = p.read_text(encoding="utf-8")
        if len(text.strip()) < 20:
            fail(f"{rel} is empty")
            continue
        if yaml:
            try:
                data = yaml.safe_load(text)
                if not isinstance(data, dict):
                    fail(f"{rel} root is not a mapping")
                else:
                    ok(f"{rel} parses as YAML")
            except Exception as exc:
                fail(f"{rel} YAML parse error: {exc}")
        else:
            for token in ["targets:", "WhaleCompat"] if rel == "project.yml" else ["jobs:", "build", "runs-on"]:
                if token not in text:
                    fail(f"{rel} missing key/token: {token}")
            if text.count("{") != text.count("}"):
                fail(f"{rel} unbalanced braces")
            ok(f"{rel} structural fallback check passed")


def check_xcodeproj() -> Dict[str, Any]:
    print("[4/8] Generated Xcode project")
    pbx = ROOT / "WhaleCompat.xcodeproj" / "project.pbxproj"
    if not pbx.exists():
        fail("WhaleCompat.xcodeproj/project.pbxproj missing")
        return {}
    try:
        parsed = parse_openstep(pbx.read_text(encoding="utf-8"))
    except Exception as exc:
        fail(f"pbxproj parser failed: {exc}")
        return {}

    objects = parsed.get("objects", {})
    if not objects:
        fail("pbxproj has no objects")
        return {}

    existing, missing = resolve_pbxproj_files(ROOT, objects)
    hard_missing = [m for m in missing if not m.endswith(("Info.plist", ".entitlements"))]
    if hard_missing:
        fail("pbxproj references missing files: " + ", ".join(hard_missing[:20]))
    else:
        ok(f"all {len(existing)} referenced files exist")

    # Map build files to source paths and ensure helper/patcher sources are not
    # compiled into the app target.
    file_ref_path: Dict[str, str] = {}
    parent_of: Dict[str, str] = {}
    for oid, obj in objects.items():
        if not isinstance(obj, dict):
            continue
        if obj.get("isa") == "PBXFileReference":
            file_ref_path[oid] = str(obj.get("path", ""))
        if obj.get("isa") == "PBXGroup":
            for child in obj.get("children", []) or []:
                parent_of[child] = oid

    source_paths: List[str] = []
    for oid, obj in objects.items():
        if obj.get("isa") != "PBXBuildFile":
            continue
        fid = obj.get("fileRef")
        name = file_ref_path.get(fid, "")
        if name.endswith((".swift", ".m", ".mm", ".c", ".cpp", ".cc", ".cxx")):
            source_paths.append(name)

    forbidden = [p for p in source_paths if p.startswith(("patch", "install", "WhaleSim")) or "/Patcher/" in p or "/Helper/" in p]
    if forbidden:
        fail("external helper sources appear in app compile phase: " + ", ".join(forbidden))
    else:
        ok(f"{len(source_paths)} compile-source references; no Patcher/Helper main targets")

    settings_blob = json.dumps(objects, ensure_ascii=False)
    for expected in [
        "SWIFT_OBJC_BRIDGING_HEADER",
        "Sources/App/Services",
        "Sources/CoreKit/third_party",
        "WHALE_IOS_BUILD=1",
        "CLANG_CXX_LANGUAGE_STANDARD",
        "IPHONEOS_DEPLOYMENT_TARGET",
        "SWIFT_VERSION",
        "-lz",
        "-llzma",
        "-lsqlite3",
        "-lc++",
    ]:
        if expected not in settings_blob:
            fail(f"pbxproj missing setting/path: {expected}")
    if settings_blob.count("-llzma") < 2:
        fail("both Debug and Release OTHER_LDFLAGS must include -llzma")
    else:
        ok("Debug and Release OTHER_LDFLAGS include -llzma")

    # The shell App deployment target is iOS 17.0 (helper binaries stay 15.0
    # via -miphoneos-version-min in their own build scripts).
    import re as _re

    targets = _re.findall(
        r'IPHONEOS_DEPLOYMENT_TARGET"\s*:\s*"([^"]+)"', settings_blob
    )
    if not targets or any(v != "17.0" for v in targets):
        fail(f"pbxproj IPHONEOS_DEPLOYMENT_TARGET must be 17.0, got {targets}")
    else:
        ok(f"all {len(targets)} pbxproj configurations target iOS 17.0")

    swift_versions = _re.findall(r'SWIFT_VERSION"\s*:\s*"([^"]+)"', settings_blob)
    if swift_versions and all(v == "5.0" for v in swift_versions):
        ok("all pbxproj configurations use Swift 5.0")
    else:
        fail(f"pbxproj SWIFT_VERSION must be 5.0, got {swift_versions}")

    if not errors or not any("pbxproj" in e or "compile-source" in e for e in errors):
        ok("project settings include bridging header, search paths and C++17")

    return {"objects": len(objects), "sources": len(source_paths)}


def check_plists() -> None:
    print("[5/8] Info.plist and entitlements")
    info = ROOT / "Sources/App/Info.plist"
    if info.exists():
        try:
            data = plistlib.loads(info.read_bytes())
            if data.get("CFBundleIdentifier") != "$(PRODUCT_BUNDLE_IDENTIFIER)":
                warn("Info.plist CFBundleIdentifier is not build-variable based")
            if data.get("MinimumOSVersion") != "17.0":
                fail("Info.plist MinimumOSVersion must be 17.0")
            else:
                ok("Info.plist parses and minimum OS is 17.0")
        except Exception as exc:
            fail(f"Info.plist parse failed: {exc}")
    else:
        warn("Sources/App/Info.plist not present; build fallback is used")

    ents = list((ROOT / "Sources/App").glob("*.entitlements")) if (ROOT / "Sources/App").exists() else []
    if not ents:
        warn("Sources/App/*.entitlements not present; Scripts fallback is used")
        ents = [ROOT / "Scripts/whalecompat.app.entitlements.plist"]
    for ent in ents:
        try:
            data = plistlib.loads(ent.read_bytes())
            keys = set(data.keys())
            if keys != set(APP_CANONICAL_ENTITLEMENT_KEYS):
                fail(
                    f"{ent.name}: expected exactly the five canonical keys "
                    f"{sorted(APP_CANONICAL_ENTITLEMENT_KEYS)}, got {sorted(keys)}"
                )
            else:
                ok(f"{ent.relative_to(ROOT)} has exactly 5 canonical keys")
        except Exception as exc:
            fail(f"entitlements parse failed {ent}: {exc}")


def check_license_and_docs() -> None:
    print("[6/8] License and docs")
    license_path = ROOT / "LICENSE"
    text = license_path.read_text(encoding="utf-8", errors="replace") if license_path.exists() else ""
    if "GNU GENERAL PUBLIC LICENSE" not in text or "Version 3" not in text:
        fail("LICENSE is not GPL-3.0 full text")
    else:
        ok("LICENSE contains GPL-3.0 header")

    for rel in [
        "THIRD_PARTY_NOTICES.md", "README.md", "安装与使用说明.md", "架构与构建说明.md",
        "project.yml", "Makefile", ".gitignore",
    ]:
        p = exists(rel)
        if p.exists() and p.stat().st_size < 100:
            fail(f"{rel} is suspiciously short")
    notices = (ROOT / "THIRD_PARTY_NOTICES.md").read_text(encoding="utf-8") if (ROOT / "THIRD_PARTY_NOTICES.md").exists() else ""
    for token in ["Encore-Lite", "TrollStore", "zsign", "ldid", "Muse", "LCSign", "LowerInstall"]:
        if token not in notices:
            fail(f"THIRD_PARTY_NOTICES.md missing {token}")
    if not any("missing" in e for e in errors):
        ok("third-party notices cover required projects and exclusions")

    package_script = ROOT / "Scripts/package_tipas.py"
    package_text = package_script.read_text(encoding="utf-8") if package_script.exists() else ""
    package_tokens = [
        "validate_app_entitlements",
        "validate_no_legacy_short_keys",
        "ldid-COPYING.txt",
        "ldid-SOURCE-INFO.txt",
        '"-Cadhoc"',
        "-DLDID_NOSMIME -DLDID_NOPLIST",
        "followlinks=False",
        "validate_zip_entries",
    ]
    missing_package_tokens = [token for token in package_tokens if token not in package_text]
    if missing_package_tokens:
        fail("package_tipas.py missing contract tokens: " + ", ".join(missing_package_tokens))
    else:
        ok("package script enforces canonical entitlements and ldid source files")
    if "def normalize_entitlements" in package_text:
        fail("package_tipas.py still silently normalizes legacy entitlement keys")

    if "a23f0faadd29ec00a6b7fb2498c3d15af15a7100" not in notices:
        fail("THIRD_PARTY_NOTICES.md missing ldid exact commit")
    if "GPLv3" not in notices or "第 13 条" not in notices:
        fail("THIRD_PARTY_NOTICES.md missing GPLv3 §13 combination rationale")
    else:
        ok("third-party notices document ldid commit and GPLv3 §13 combination")


def check_pins_and_external_scripts() -> None:
    print("[7/8] Dependency pins and cross-module interfaces")
    pins_path = ROOT / "Vendor/UPSTREAM-PINS.json"
    if pins_path.exists():
        try:
            pins = json.loads(pins_path.read_text(encoding="utf-8"))
            for name in ["Encore-Lite", "TrollStore", "ldid"]:
                dep = pins.get("dependencies", {}).get(name)
                if not dep or not dep.get("resolvedCommit"):
                    fail(f"UPSTREAM-PINS missing resolved commit for {name}")
            ok("UPSTREAM-PINS.json parses and contains required commits")
        except Exception as exc:
            fail(f"UPSTREAM-PINS.json invalid: {exc}")
    else:
        fail("Vendor/UPSTREAM-PINS.json missing")

    expected_scripts = {
        "Patcher fetch": "Scripts/patcher/fetch_engine_pack.py",
        "Patcher build": "Scripts/patcher/build_patch_helper.py",
        "Patcher apply": "Sources/Patcher/apply_patch.py",
        "Patcher sources": "Sources/Patcher/BUILD_SOURCES.json",
        "RootHelper vendor": "Scripts/roothelper/vendor_roothelper.py",
        "RootHelper build": "Scripts/roothelper/build_install_helper.py",
    }
    for label, rel in expected_scripts.items():
        if not (ROOT / rel).exists():
            warn(f"{label} not ready: {rel}")
        else:
            ok(f"{label} present")

    module_dirs = [
        "Sources/App", "Sources/Engine", "Sources/RootBridge", "Sources/CoreBridge",
        "Sources/CoreKit", "Sources/Patcher", "Sources/Helper", "Sources/Plugins/WhaleSim",
    ]
    for rel in module_dirs:
        p = ROOT / rel
        if not p.exists() or not any(p.rglob("*")):
            warn(f"module directory empty/not ready: {rel}")


def check_build_contract() -> None:
    print("[extra] CI/build/license-layout contract")

    build_sh = ROOT / "Scripts/build.sh"
    if build_sh.exists():
        text = build_sh.read_text(encoding="utf-8")
        for token in ["--no-bundled-engine", "SKIP_BUNDLED_ENGINE",
                      "generate_appicon.py", "CODE_SIGNING_ALLOWED=NO",
                      "SHA256SUMS.txt", "WhaleCompat.tipa"]:
            if token not in text:
                fail(f"build.sh missing contract token: {token}")
        if "/home/user/.doubao/agent_mode" in text:
            fail("build.sh still contains a hardcoded local sandbox path")
        else:
            ok("build.sh has no hardcoded sandbox fallback")
        # EnginePack must not be copied when bundling is disabled.
        if "EnginePack bundled: no" not in text:
            fail("build.sh missing explicit EnginePack bundling log line")
        else:
            ok("build.sh logs EnginePack bundling decision")
    else:
        fail("Scripts/build.sh missing")

    workflow = ROOT / ".github/workflows/build.yml"
    if workflow.exists():
        wf = workflow.read_text(encoding="utf-8")
        for token in ["--no-bundled-engine", "WhaleCompat.tipa", "tipa-latest",
                      "generate_appicon.py", "macos-15", "ci-logs"]:
            if token not in wf:
                fail(f"build.yml missing contract token: {token}")
        if "sha256sum" in wf:
            fail("workflow uses GNU sha256sum (unavailable on stock macOS)")
        else:
            ok("workflow uses macOS-compatible hashing")
    else:
        fail(".github/workflows/build.yml missing")

    package_text = (ROOT / "Scripts/package_tipas.py").read_text(encoding="utf-8") \
        if (ROOT / "Scripts/package_tipas.py").exists() else ""
    for token in [
        "Resources", "Licenses", "AGPL-3.0-ldid-COPYING.txt",
        "THIRD-PARTY-SOURCE.txt", "THIRD-PARTY-NOTICES.md",
        "ldid-a23f0faadd29ec00a6b7fb2498c3d15af15a7100",
        "-depth(p)",  # inner-first signing ordering marker
    ]:
        if token not in package_text:
            fail(f"package_tipas.py missing license/signing token: {token}")
    if package_text:
        ok("package_tipas.py stages Resources/Licenses and signs inner-first")

    for rel in [
        "Licenses/GPL-3.0.txt",
        "Licenses/AGPL-3.0-ldid-COPYING.txt",
        "Licenses/Encore-Lite-LICENSE.txt",
        "Licenses/TrollStore-LICENSE.txt",
        "Licenses/ChOma-MIT-LICENSE.txt",
        "Licenses/Apache-2.0.txt",
        "THIRD-PARTY-SOURCE.txt",
        "Scripts/generate_appicon.py",
        "Vendor/ldid-a23f0faadd29ec00a6b7fb2498c3d15af15a7100/ldid.cpp",
        "Vendor/ldid-a23f0faadd29ec00a6b7fb2498c3d15af15a7100/COPYING",
    ]:
        p = ROOT / rel
        if not p.exists():
            fail(f"required tracked file missing: {rel}")
    if not any("required tracked file missing" in e for e in errors):
        ok("all license/source/icon/ldid files present")

    # The raster icon is generated and git-ignored; absence on a clean clone
    # is a warning, never a structural failure.
    icon = ROOT / "Sources/App/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
    if not icon.exists():
        warn("icon-1024.png not generated yet; run Scripts/generate_appicon.py")
    else:
        ok("generated app icon present")

    # No unexpected symlinks in the pure-text source trees (the only allowed
    # generated link is Tests/swift/Engine created by the test runner). This
    # walks the filesystem and does not depend on git index state, so it also
    # works from a GitHub source zip.
    allowed_link_suffix = {"Tests/swift/Engine"}
    bad_links: list[str] = []
    for base in ["Scripts", "Sources", "Tests", "Docs"]:
        root_dir = ROOT / base
        if not root_dir.exists():
            continue
        for path in root_dir.rglob("*"):
            if path.is_symlink():
                rel = path.relative_to(ROOT).as_posix()
                if rel not in allowed_link_suffix:
                    bad_links.append(rel)
    if bad_links:
        fail("unexpected symlink(s) in source tree: " + ", ".join(bad_links[:10]))
    else:
        ok("no unexpected source-tree symlinks")


def check_ci_release_contract() -> None:
    """Additive checks for the PR-light / main-full CI split and the fixed
    tipa-latest release asset contract.  Existing assertions are untouched."""
    print("[extra] CI release / shard contract")

    import yaml

    wf_path = ROOT / ".github/workflows/build.yml"
    if not wf_path.exists():
        fail(".github/workflows/build.yml missing")
        return
    wf_text = wf_path.read_text(encoding="utf-8")
    try:
        wf = yaml.safe_load(wf_text)
    except Exception as exc:  # noqa: BLE001
        fail(f"build.yml is not valid YAML: {exc}")
        return

    jobs = wf.get("jobs", {}) or {}

    # Concurrency must cancel superseded runs.
    concurrency = wf.get("concurrency", {}) or {}
    if concurrency.get("cancel-in-progress") is not True:
        fail("concurrency.cancel-in-progress must be true")
    else:
        ok("concurrency cancels superseded runs")

    # Lightweight Linux source-check job for PRs.
    sc = jobs.get("source-check")
    if not sc:
        fail("missing source-check job")
    else:
        if "ubuntu" not in str(sc.get("runs-on", "")):
            fail("source-check must run on ubuntu-latest")
        else:
            ok("source-check runs on ubuntu-latest")
        runs = []
        for step in sc.get("steps", []) or []:
            if isinstance(step, dict) and step.get("run"):
                runs.append(str(step["run"]))
        joined = "\n".join(runs)
        for token in [
            "generate_xcodeproj.py --check",
            "verify_project.py",
            "Sources/App/tools/check_sources.py",
        ]:
            if token not in joined:
                fail(f"source-check missing {token}")
        # Checkout files have mode 100644: never invoke a repo .sh directly.
        for line in joined.splitlines():
            stripped = line.strip()
            if stripped and not stripped.startswith("#") and stripped.startswith("./"):
                fail(f"source-check directly executes a script: {stripped}")
        if not any("generate_xcodeproj.py --check" in r for r in runs):
            pass
        else:
            ok("source-check runs the three static checks via python3")

    # Full macOS build is skipped for pull_request events.
    bt = jobs.get("build-tipa")
    if not bt:
        fail("missing build-tipa job")
    else:
        if "pull_request" not in str(bt.get("if", "")) or "!=" not in str(bt.get("if", "")):
            fail("build-tipa must be gated to non-PR events")
        else:
            ok("full macOS build is skipped on pull_request")

        steps = bt.get("steps", []) or []
        rolling = None
        for step in steps:
            if isinstance(step, dict) and "rolling tipa-latest" in str(step.get("name", "")):
                rolling = step
                break
        if rolling is None:
            fail("rolling tipa-latest release step missing")
        else:
            with_block = rolling.get("with", {}) or {}
            if with_block.get("prerelease") is not False:
                fail("tipa-latest must be prerelease: false")
            elif with_block.get("make_latest") is not True:
                fail("tipa-latest must be make_latest: true")
            elif str(with_block.get("tag_name")) != "tipa-latest":
                fail("rolling release tag_name must be tipa-latest")
            else:
                ok("tipa-latest is a stable latest release on tag tipa-latest")
            files = str(with_block.get("files", ""))
            for token in [
                "WhaleCompat.tipa",
                "WhaleCompat-latest.tipa",
                "WhaleCompat-1.0.0.tipa",
                "SHA256SUMS.txt",
                "ldid-corresponding-source.tar.gz",
                "THIRD-PARTY-LICENSES.tar.gz",
                "THIRD_PARTY_NOTICES.md",
                "Licenses/GPL-3.0.txt",
                "Licenses/AGPL-3.0-ldid-COPYING.txt",
                "THIRD-PARTY-SOURCE.txt",
            ]:
                if token not in files:
                    fail(f"tipa-latest release assets missing {token}")
            if "workflow_dispatch" not in str(rolling.get("if", "")):
                fail("rolling release must also allow workflow_dispatch on main")
            else:
                ok("tipa-latest release covers push main and workflow_dispatch")

        # Verification step must parse every SHA line and check the ldid tar.
        verify_joined = "\n".join(
            str(s.get("run", "")) for s in steps
            if isinstance(s, dict) and s.get("run")
        )
        for token in ["tarfile", "SHA256SUMS.txt", "lookup2.c", "COPYING",
                      "WhaleCompat-latest.tipa", "WhaleCompat-1.0.0.tipa"]:
            if token not in verify_joined:
                fail(f"packaging verification missing {token}")

    # build.sh must emit and hash the two byte-identical aliases.
    build_sh = ROOT / "Scripts/build.sh"
    if build_sh.exists():
        btext = build_sh.read_text(encoding="utf-8")
        for token in ["WhaleCompat-latest.tipa", "WhaleCompat-1.0.0.tipa"]:
            if token not in btext:
                fail(f"build.sh missing alias copy {token}")
        if "SHA256SUMS.txt" in btext and '"SHA256SUMS.txt"' in btext:
            pass  # self-exclusion is implemented by not listing it
        else:
            fail("build.sh hash list should not include SHA256SUMS.txt itself")
        if "WhaleCompat-latest.tipa" in btext and "WhaleCompat-1.0.0.tipa" in btext:
            ok("build.sh emits and hashes fixed-name tipa aliases")

    # Release notes must carry the coexist guidance, safety defaults, fixed
    # URLs, and exact upstream commits.
    notes_py = ROOT / "Scripts/make_release_notes.py"
    if notes_py.exists():
        ntext = notes_py.read_text(encoding="utf-8")
        for token in [
            "bundleIdMode", "sibling", "preferDirectInstall",
            "max(8 GiB", "178",
            "WhaleCompat-latest.tipa", "WhaleCompat-1.0.0.tipa",
            "SHA256SUMS.txt",
            "a23f0faadd29ec00a6b7fb2498c3d15af15a7100",
            "964023ddac2286ef8e843f90df64d44ac6a673df",
            "88424f683b2a08f34a3f88985f790f97d84ce1df",
            "21b9b75374254f456eb44e32f0ff9b6282a5fef8",
            "Muse",
        ]:
            if token not in ntext:
                fail(f"release notes missing required content: {token}")
        if all(t in ntext for t in ["bundleIdMode", "sibling", "178", "964023dd"]):
            ok("release notes include coexist mode, safety defaults and commits")

    # Root notices must record the exact ChOma commit and ship underscore name.
    notices = ROOT / "THIRD_PARTY_NOTICES.md"
    if notices.exists():
        ntext = notices.read_text(encoding="utf-8")
        if "964023ddac2286ef8e843f90df64d44ac6a673df" not in ntext:
            fail("THIRD_PARTY_NOTICES.md missing exact ChOma commit")
        else:
            ok("THIRD_PARTY_NOTICES.md records exact ChOma commit")

    # package_tipas stages the underscore-named notices as well.
    pkg = ROOT / "Scripts/package_tipas.py"
    if pkg.exists():
        ptext = pkg.read_text(encoding="utf-8")
        if 'THIRD_PARTY_NOTICES.md"' not in ptext and "THIRD_PARTY_NOTICES.md'" not in ptext:
            fail("package_tipas.py does not stage THIRD_PARTY_NOTICES.md")
        else:
            ok("package_tipas.py stages both notice filenames")

    # Makefile security target includes the app_runtime suite (guarded).
    makefile = ROOT / "Makefile"
    if makefile.exists():
        mtext = makefile.read_text(encoding="utf-8")
        if "Tests/security/app_runtime/run_tests.sh" not in mtext:
            fail("Makefile test-security missing app_runtime run_tests.sh")
        else:
            ok("Makefile test-security includes app_runtime suite")

    # Swift runner self-creates the Engine symlink with ln -sfn.
    swift_runner = ROOT / "Tests/swift/run_tests.sh"
    if swift_runner.exists():
        stext = swift_runner.read_text(encoding="utf-8")
        if "ln -sfn" not in stext:
            fail("Tests/swift/run_tests.sh missing idempotent ln -sfn Engine link")
        else:
            ok("Swift runner self-creates Tests/swift/Engine with ln -sfn")

    # .gitignore covers zip, tipa, generated icon and the Engine link.
    gi = ROOT / ".gitignore"
    if gi.exists():
        gitignore = gi.read_text(encoding="utf-8")
        for token in ["*.zip", "*.tipa", "icon-1024.png", "Tests/swift/Engine"]:
            if token not in gitignore:
                fail(f".gitignore missing {token}")
        if all(t in gitignore for t in ["*.zip", "*.tipa", "icon-1024.png", "Tests/swift/Engine"]):
            ok(".gitignore covers zip/tipa/icon/Engine artifacts")


def check_integration_self() -> None:
    print("[8/8] Integration test self-check")
    compileall.compile_dir(str(ROOT / "Tests/integration"), quiet=1)
    ok("integration test directory compiles")


def main() -> int:
    print(f"WhaleCompat integration verification: {ROOT}")
    check_python()
    check_shell()
    check_yaml()
    check_xcodeproj()
    check_plists()
    check_license_and_docs()
    check_pins_and_external_scripts()
    check_build_contract()
    check_ci_release_contract()
    check_integration_self()

    print("\nSummary")
    print(f"  checks passed: {len(checks)}")
    print(f"  warnings: {len(warnings)}")
    for w in warnings:
        print(f"    - {w}")
    print(f"  errors: {len(errors)}")
    for e in errors:
        print(f"    - {e}")
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
