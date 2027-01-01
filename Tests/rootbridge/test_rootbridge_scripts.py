#!/usr/bin/env python3
"""Basic static and offline integration checks for RootBridge scripts.

The Swift logic tests are compiled separately by run.sh.  These tests verify:
  * Python scripts compile;
  * ObjC sources have balanced brackets and required symbols;
  * vendor_roothelper.py copies the pinned local TrollStore tree;
  * build_install_helper.py emits the expected official sources/link flags;
  * the minimal Mach-O minOS parser works on a synthetic file.
"""

from __future__ import annotations

import importlib.util
import json
import os
import py_compile
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "Scripts" / "roothelper"
REF_TROLLSTORE = Path(
    os.environ.get(
        "TROLLSTORE_REF",
        "/home/user/.doubao/agent_mode/workspace/.sessions/"
        "38463011080414466/agents/o_000HXnBUA7c/scratch/repos/TrollStore",
    )
)


def strip_comments_and_strings(source: str) -> str:
    out: list[str] = []
    i = 0
    n = len(source)
    state = "code"
    while i < n:
        c = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        if state == "code":
            if c == "/" and nxt == "/":
                state = "line-comment"
                i += 2
                continue
            if c == "/" and nxt == "*":
                state = "block-comment"
                i += 2
                continue
            if c == '"':
                state = "string"
                out.append(" ")
                i += 1
                continue
            if c == "'":
                state = "char"
                out.append(" ")
                i += 1
                continue
            out.append(c)
            i += 1
        elif state == "line-comment":
            if c == "\n":
                state = "code"
                out.append("\n")
            i += 1
        elif state == "block-comment":
            if c == "*" and nxt == "/":
                state = "code"
                i += 2
            else:
                if c == "\n":
                    out.append("\n")
                i += 1
        elif state == "string":
            if c == "\\":
                i += 2
                continue
            if c == '"':
                state = "code"
            if c == "\n":
                out.append("\n")
            i += 1
        elif state == "char":
            if c == "\\":
                i += 2
                continue
            if c == "'":
                state = "code"
            i += 1
    return "".join(out)


def balanced(source: str, open_char: str, close_char: str) -> bool:
    depth = 0
    for c in strip_comments_and_strings(source):
        if c == open_char:
            depth += 1
        elif c == close_char:
            depth -= 1
            if depth < 0:
                return False
    return depth == 0


class RootBridgeStaticTests(unittest.TestCase):
    def test_python_scripts_compile(self):
        for name in ("vendor_roothelper.py", "build_install_helper.py"):
            with self.subTest(name=name):
                py_compile.compile(str(SCRIPTS / name), doraise=True)

    def test_objc_brackets_balanced_and_symbols_present(self):
        files = [
            ROOT / "Sources/RootBridge/RootBridge.swift",
            ROOT / "Sources/RootBridge/InstallCommandLogic.swift",
            ROOT / "Sources/RootBridge/WCSubprocess.h",
            ROOT / "Sources/RootBridge/WCSubprocess.m",
            ROOT / "Sources/Helper/WCInstallHelperExtra.h",
            ROOT / "Sources/Helper/WCInstallHelperExtra.m",
            ROOT / "Sources/Helper/WCZipWriter.h",
            ROOT / "Sources/Helper/WCZipWriter.m",
        ]
        for path in files:
            with self.subTest(file=path.name):
                text = path.read_text(encoding="utf-8")
                self.assertTrue(balanced(text, "{", "}"), f"braces unbalanced: {path}")
                self.assertTrue(balanced(text, "(", ")"), f"parentheses unbalanced: {path}")

        subprocess_m = (ROOT / "Sources/RootBridge/WCSubprocess.m").read_text()
        self.assertIn("posix_spawnattr_set_persona_np", subprocess_m)
        self.assertIn("99", subprocess_m)
        self.assertIn("POSIX_SPAWN_SETPGROUP", subprocess_m)

        extra_m = (ROOT / "Sources/Helper/WCInstallHelperExtra.m").read_text()
        self.assertIn("trollstore_root_main", extra_m)
        self.assertIn("list-installed", extra_m)
        self.assertIn("extract", extra_m)
        self.assertIn("WCHelperEncryptedExitCode", extra_m)
        self.assertIn("return WCHelperEncryptedExitCode", extra_m)

    def test_swift_public_api_names(self):
        text = (ROOT / "Sources/RootBridge/RootBridge.swift").read_text(encoding="utf-8")
        for fragment in [
            "public struct WCInstalledApp",
            "public struct WCCommandResult",
            "public struct WCSelfTestItem",
            "public struct WCSelfTestReport",
            "public final class RootBridge",
            "public static let shared",
            "public func findBundledExecutable",
            "public func runCommand(",
            "public func runCommandAsync(",
            "public func cancelCommand",
            "public func installIPA(",
            "public func installViaURLScheme",
            "public func openInTrollStore",
            "public func shareFile",
            "public func uninstallApp",
            "public func listInstalledApps",
            "public func extractInstalledApp",
            "public func trollStoreVersion",
            "public func runSelfTest",
        ]:
            self.assertIn(fragment, text, f"missing public API: {fragment}")

        # Interface field names must remain exact.
        for field in [
            "bundleId", "name", "version", "build", "path", "minOS",
            "isTrollStore", "isEncrypted", "isSystem", "sizeBytes",
            "exitCode", "stdout", "stderr", "humanMessage", "rawJSON",
            "id", "title", "level", "detail", "fixHint",
            "hostOSVersion", "deviceModel", "trollStoreVersion",
            "items", "overallLevel", "generatedAt",
        ]:
            self.assertIn(field, text, f"missing field {field}")


class VendorBuildIntegrationTests(unittest.TestCase):
    @unittest.skipUnless(REF_TROLLSTORE.exists(), "pinned TrollStore reference is unavailable")
    def test_vendor_real_reference_and_dry_run(self):
        with tempfile.TemporaryDirectory(prefix="wc-rootbridge-test-") as td:
            vendor = Path(td) / "Vendor"
            report_path = Path(td) / "build-report.json"

            vendor_cmd = [
                sys.executable,
                str(SCRIPTS / "vendor_roothelper.py"),
                "--src", str(REF_TROLLSTORE),
                "--output", str(vendor),
            ]
            result = subprocess.run(vendor_cmd, text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue((vendor / "RootHelper/main.m").exists())
            self.assertTrue((vendor / "RootHelper/Makefile").exists())
            self.assertTrue((vendor / "LICENSE").exists())
            self.assertTrue((vendor / "Shared/TSUtil.m").exists())

            build_cmd = [
                sys.executable,
                str(SCRIPTS / "build_install_helper.py"),
                "--vendor", str(vendor),
                "--output", str(Path(td) / "install-helper"),
                "--dry-run",
                "--report", str(report_path),
            ]
            result = subprocess.run(build_cmd, text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(report_path.read_text())
            self.assertTrue(report["dryRun"])
            self.assertIn("trollstore_root_main", " ".join(
                flag for cmd in report["compileCommands"] for flag in cmd
                if "-Dmain=" in flag
            ))
            link = " ".join(report["linkCommand"])
            for framework in [
                "CoreTelephony", "SpringBoardServices", "BackBoardServices",
                "MobileContainerManager", "FrontBoardServices", "RunningBoardServices",
            ]:
                self.assertIn(framework, link)
            self.assertIn("-larchive", link)
            # OpenSSL is linked from ChOma's bundled iOS static archive by
            # absolute path; the Homebrew -lcrypto/-L...lib must not leak into
            # the iPhoneOS link (that would pull in macOS dylibs).
            self.assertIn("ChOma/external/ios/libcrypto.a", link)
            self.assertNotIn("-lcrypto", link)
            self.assertNotIn("/opt/homebrew", link)
            self.assertNotIn("/usr/local/lib", link)
            self.assertIn("-ObjC", link)

    def test_macho_minos_parser(self):
        spec = importlib.util.spec_from_file_location(
            "build_install_helper", SCRIPTS / "build_install_helper.py"
        )
        module = importlib.util.module_from_spec(spec)
        assert spec.loader is not None
        spec.loader.exec_module(module)

        # mach_header_64 + one LC_BUILD_VERSION (24 bytes), minos 15.0.
        header = struct.pack(
            "<IiiIIIII",
            0xFEEDFACF, 0x0100000C, 0, 2, 1, 24, 0, 0,
        )
        load_command = struct.pack(
            "<IIIIII",
            0x32, 24, 1, (15 << 16), 0, 0,
        )
        with tempfile.NamedTemporaryFile(suffix=".macho", delete=False) as f:
            f.write(header + load_command)
            path = Path(f.name)
        try:
            self.assertEqual(module.read_macho_minos(path), "15.0")
        finally:
            path.unlink(missing_ok=True)


if __name__ == "__main__":
    unittest.main(verbosity=2)
