#!/usr/bin/env python3
"""Cross-module end-to-end integration check on Linux/macOS (no iOS SDK required).

Pipeline exercised with zero mocks:
  1. CoreKit fixture IPA + clean arm64 dylib (cross-compiled by LLVM clang).
  2. CoreKit `whale_core_cli` probe-ipa + inspect-plugin -> JSON.
  3. Engine Swift (`Sources/Engine/*.swift`) parses those dictionaries via
     `IPAProbeReport.from` and `PluginItem(fromPluginProbeDict:)`, runs
     `RecommendationEngine.recommend`, and serializes `toCorePlanJSON`.
  4. CoreKit `run-plan` consumes the Swift-produced JSON and produces an IPA.
  5. Offline validation must pass, injected dylib must be inside Payload/*.app/
     Frameworks/, and `llvm-objdump` must see LC_LOAD_DYLIB on the main binary.

Requires: swiftc (Swift 6 works with -swift-version 5), LLVM clang/ld.lld/llvm-objdump
(override via LLVM_BIN env var), and python3.
"""
from __future__ import annotations

import glob
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]


def run(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, text=True, capture_output=True, check=True, **kw)


def find_llvm() -> Path:
    env = os.environ.get("LLVM_BIN")
    if env and Path(env).is_dir():
        return Path(env)
    cand = Path("/home/user/toolchains/llvm17/bin")
    if (cand / "clang").exists():
        return cand
    return Path(shutil.which("clang") or "/usr/bin/clang").parent


def main() -> int:
    swift_bin = Path(os.environ.get("SWIFT_BIN_DIR", "/home/user/toolchains/swift/usr/bin"))
    swiftc = swift_bin / "swiftc"
    if not swiftc.exists():
        swiftc = Path(shutil.which("swiftc") or "")

    # Ensure CoreKit tests built fresh binaries + fixtures in /tmp/wc-corekit-tests.
    subprocess.run(["bash", str(ROOT / "Tests/corekit/run_tests.sh")], check=True, stdout=subprocess.DEVNULL)

    core_root = Path("/tmp/wc-corekit-tests")
    cli = core_root / "whale_core_cli"
    sample_ipa = core_root / "src/Example.ipa"
    llvm = find_llvm()
    clang, ld_lld, llvm_objdump = llvm / "clang", llvm / "ld.lld", llvm / "llvm-objdump"
    if not (cli.exists() and sample_ipa.exists()):
        raise SystemExit("CoreKit test artifacts missing under /tmp/wc-corekit-tests")

    with tempfile.TemporaryDirectory(prefix="whale-cross-e2e-") as td_s:
        td = Path(td_s)
        c_src = td / "WhaleSim.c"
        c_src.write_text(
            "int whale_sim_version_major(void) { return 16; }\n"
            "void setHoverStyle_hook(int style) { (void)style; }\n"
        )
        obj = td / "WhaleSim.o"
        dylib = td / "WhaleSim.dylib"
        run([str(clang), "-target", "arm64-apple-ios15.0", "-fPIC", "-c", str(c_src), "-o", str(obj)])
        run([str(ld_lld), "-flavor", "darwin", "-arch", "arm64", "-platform_version", "ios",
             "15.0", "17.0", "-dylib", str(obj), "-o", str(dylib)])

        probe_json = td / "probe.json"
        plugin_json = td / "plugin.json"
        probe_json.write_text(run([str(cli), "probe-ipa", str(sample_ipa)]).stdout)
        plugin_json.write_text(run([str(cli), "inspect-plugin", str(dylib)]).stdout)

        engine_files = sorted(str(p) for p in (ROOT / "Sources/Engine").glob("*.swift"))
        main_swift = td / "main.swift"
        main_swift.write_text(
            "import Foundation\n"
            f'let probeDict = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: {json.dumps(str(probe_json))}))) as! [String: Any]\n'
            f'let plugDict = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: {json.dumps(str(plugin_json))}))) as! [String: Any]\n'
            'let report = try! IPAProbeReport.from(dictionary: probeDict)\n'
            f'let simPath = {json.dumps(str(dylib))}\n'
            'let plugin = PluginItem(fromPluginProbeDict: plugDict, filePath: simPath)\n'
            'let prefs = UserPreferences.standard(forHostOS: "17.0")\n'
            f'let archive = CompatibilityArchive(directory: URL(fileURLWithPath: {json.dumps(str(td / "archive"))}))\n'
            'let plan = RecommendationEngine.recommend(report: report, plugins: [plugin], preferences: prefs, archive: archive)\n'
            'print("AUTO_PLAN", plan.mode.rawValue, plan.plugins.count, plan.recommendedInstallStrategy)\n'
            'guard !plan.plugins.isEmpty else { fatalError("auto recommendation selected 0 plugins") }\n'
            'let j = try! plan.toCorePlanJSON(pluginPathResolver: [plugin.id: simPath], enginePackPath: "", patchHelperPath: "", workSubdirName: "work")\n'
            f'try! j.write(toFile: {json.dumps(str(td / "plan.json"))}, atomically: true, encoding: .utf8)\n'
        )
        gen_bin = td / "gen_plan"
        run([str(swiftc), "-swift-version", "5", "-O", *engine_files, str(main_swift), "-o", str(gen_bin)])
        print(run([str(gen_bin)]).stdout.strip())
        _pj = json.loads(Path(td, "plan.json").read_text()); _pj["allowLowDiskReserveForTests"] = True; Path(td, "plan.json").write_text(json.dumps(_pj))

        out_ipa = td / "out.ipa"
        res = run([str(cli), "run-plan", str(sample_ipa), str(td / "work"), str(out_ipa), str(td / "plan.json")]).stdout
        plan_result = json.loads(res[res.index("{"):])
        assert plan_result.get("ok") and plan_result.get("passed"), f"CoreKit convert failed: {plan_result}"

        with zipfile.ZipFile(out_ipa) as zf:
            names = zf.namelist()
            import re
            app_entry = next(n for n in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n))
            app_rel = app_entry[len("Payload/"):-len("/Info.plist")]
            expected_member = f"Payload/{app_rel}/Frameworks/{dylib.name}"
            assert expected_member in names, f"missing {expected_member} in {names}"
            assert any("WhaleSimConfig.plist" in n for n in names), f"missing WhaleSim config plist in {names}"
            main_name = app_rel[:-len(".app")]
            main_member = f"Payload/{app_rel}/{main_name}"
            extracted_main = td / "main-extracted"
            extracted_main.parent.mkdir(parents=True, exist_ok=True)
            extracted_main.write_bytes(zf.read(main_member))

        objdump_out = run([str(llvm_objdump), "--macho", "--dylibs-used", str(extracted_main)]).stdout
        assert f"@rpath/" + dylib.name in objdump_out, f"LC_LOAD_DYLIB missing in llvm-objdump output:\n{objdump_out}"
        print("CROSS_MODULE_E2E_PASSED")
        return 0


if __name__ == "__main__":
    sys.exit(main())
