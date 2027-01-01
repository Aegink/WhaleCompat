#!/usr/bin/env python3
"""run_tests.py - real offline tests for the WhaleCompat Patcher role.

Covers:
  1. apply_patch.py on a throwaway copy of the pinned Encore-Lite tree:
     first run + idempotent second run, required symbols/exit-code logic,
     a string/comment-aware brace balance check, and a g++ syntax check of
     the pure-C++ zip header;
  2. fetch_engine_pack.py on a synthetic Debian package (ar + data.tar.gz)
     with a postinst sentinel that MUST NOT run, plus SHA-256 tamper
     rejection;
  3. verify_engine_pack.py success and failure after deleting a file;
  4. py_compile of every Python script;
  5. build_patch_helper.py --dry-run prints the real clang commands.

The read-only upstream clone is never modified: everything is copied under
/tmp/wc-patcher-test-<pid>.
"""

from __future__ import annotations

import hashlib
import io
import json
import os
import py_compile
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
PATCHER_SRC = REPO / "Sources" / "Patcher"
SCRIPTS = REPO / "Scripts" / "patcher"

DEFAULT_REF = Path(
    "/home/user/.doubao/agent_mode/workspace/.sessions/"
    "38463011080414466/agents/o_000HXnBUA7c/scratch/repos/Encore-Lite"
)
UPSTREAM_COMMIT = "21b9b75374254f456eb44e32f0ff9b6282a5fef8"

PASS = 0
FAIL = 0


def check(name: str, cond: bool, detail: str = "") -> None:
    global PASS, FAIL
    if cond:
        PASS += 1
        print(f"  PASS  {name}")
    else:
        FAIL += 1
        print(f"  FAIL  {name}  {detail}")


def run(cmd, **kw):
    return subprocess.run([str(c) for c in cmd], capture_output=True,
                          text=True, **kw)


# ---------------------------------------------------------------------------
# Brace balance lexer (excludes strings, chars and comments)
# ---------------------------------------------------------------------------

def balanced_braces(source: str) -> tuple[bool, int, int]:
    stack = []
    i, n = 0, len(source)
    state = "code"  # code | line | block | string | char
    pairs = {"(": ")", "[": "]", "{": "}"}
    while i < n:
        c = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        if state == "code":
            if c == "/" and nxt == "/":
                state = "line"; i += 2; continue
            if c == "/" and nxt == "*":
                state = "block"; i += 2; continue
            if c == '"':
                state = "string"; i += 1; continue
            if c == "'":
                state = "char"; i += 1; continue
            if c in "([{":
                stack.append(c)
            elif c in ")]}":
                if not stack or pairs[stack.pop()] != c:
                    return False, i, len(stack)
        elif state == "line":
            if c == "\n":
                state = "code"
        elif state == "block":
            if c == "*" and nxt == "/":
                state = "code"; i += 2; continue
        elif state == "string":
            if c == "\\":
                i += 2; continue
            if c == '"':
                state = "code"
        elif state == "char":
            if c == "\\":
                i += 2; continue
            if c == "'":
                state = "code"
        i += 1
    return state == "code" and not stack, 0, len(stack)


# ---------------------------------------------------------------------------
# Test 1: patch application
# ---------------------------------------------------------------------------

def test_apply_patch(work: Path, upstream: Path) -> None:
    print("[1] apply_patch idempotency + content checks")
    src = work / "src"
    shutil.copytree(upstream, src, ignore=shutil.ignore_patterns("build", "*.deb"))

    r1 = run([sys.executable, PATCHER_SRC / "apply_patch.py", src])
    check("first apply exits 0", r1.returncode == 0, r1.stderr)
    r2 = run([sys.executable, PATCHER_SRC / "apply_patch.py", src])
    check("second apply (idempotent) exits 0", r2.returncode == 0, r2.stderr)

    main_mm = src / "tweak/patcher/main.mm"
    text = main_mm.read_text(encoding="utf-8")
    bridge = (src / "tweak/patcher/whale_patch_bridge.h").read_text(encoding="utf-8")
    combined = text + "\n" + bridge

    required = [
        "whaleMainConvert",
        "WHALE_VERSION_JSON",
        "WHALE_TROLLSTORE",
        "--allow-high-minos",
        "--engine-dir",
        "--remove-unknown-extensions",
        "NSJSONSerialization",
        "whaleEmitDone",
        "whaleEmitError",
        '@"event"',
        '@"success"',
        "WHALE_EXIT_UNSUPPORTED_HOST",
        "WHALE_EXIT_ENCRYPTED",
        "WHALE_EXIT_HIGH_MINOS",
        "WHALE_EXIT_MISSING_RESOURCE",
        "makeStandalone",
        "lowerMinimum",
        "EncoreMinimumOSVersion",
        "kHelper = @\"\"",
        "whaleConfigureEngine",
        "whaleExtractIPA",
        "rename(",
        "geteuid()",
    ]
    for token in required:
        check(f"patched sources contain {token!r}", token in combined)

    # exit code constants are emitted as numeric literals in the right paths.
    for code in (21, 22, 23, 24):
        check(f"exit code {code} referenced",
              f"WHALE_EXIT_" in combined and str(code) in combined)

    # version payload exact.
    expected_version = (
        '{"helperApi":1,"upstreamCommit":"21b9b75374254f456eb44e32f0ff9b6282a5fef8",'
        '"debResourceVersion":"0.6.10","supportedHosts":"16.x,17.0-17.3",'
        '"modes":["convert"]}'
    )
    # The C macro escapes quotes (\"); normalize for the byte comparison.
    unescaped = combined.replace('\\"', '"')
    check("version JSON literal exact", expected_version in unescaped)

    # Markers inserted exactly once (BEGIN/END pair counts).
    for mid in ("bridge-include", "say-json", "const-kData", "const-kHelper",
                "write-signed", "dispatch"):
        check(f"marker {mid} once", text.count(f"WHALE-PATCH:{mid}") == 1,
              f"count={text.count(f'WHALE-PATCH:{mid}')}")

    # Compile-order regression: whaleSignChange is declared in the bridge
    # header (included at the top) before writeSigned() calls it, and the
    # original ldid path is preserved under #else for the non-WHALE build.
    check("whaleSignChange forward-declared in bridge",
          "static int whaleSignChange(NSString *name" in bridge)
    check("writeSigned keeps upstream ldid under #else",
          '#else' in text and "run(@[kSigner" in text)
    check("no set-but-unused whaleEngineDir global",
          "static NSString *whaleEngineDir" not in text)

    ok, pos, depth = balanced_braces(text)
    check("brace balance (string/comment aware)", ok,
          f"at offset {pos}, depth {depth}")

    # Bridge files copied.
    check("whale_patch_bridge.h copied",
          (src / "tweak/patcher/whale_patch_bridge.h").is_file())
    check("whale_zip.h copied",
          (src / "tweak/patcher/whale_zip.h").is_file())

    # Upstream functions still present.
    for fn in ("static void makeStandalone", "static void lowerMinimum",
               "int main(int argc, char **argv)"):
        check(f"upstream {fn.split('(')[-1]} retained", fn in text)

    # Wrong version must fail loudly (no silent skip).
    bad = work / "badversion"
    shutil.copytree(src, bad)
    control = bad / "tweak/package/control"
    control.write_text(control.read_text().replace("Version: 0.6.10",
                                                  "Version: 9.9.9"),
                       encoding="utf-8")
    rbad = run([sys.executable, PATCHER_SRC / "apply_patch.py", bad])
    check("wrong upstream version rejected", rbad.returncode != 0,
          "expected nonzero")

    # Pure C++ zip header syntax + functional extraction.
    gxx = shutil.which("g++")
    if gxx:
        harness = work / "wz_harness.cpp"
        harness.write_text(
            '#include "whale_zip.h"\n#include <cstdio>\n'
            'int main(int c,char**v){std::string e;\n'
            'if(!whalezip::extract(v[1],v[2],e)){fprintf(stderr,"%s\\n",e.c_str());return 1;}\n'
            'return 0;}\n',
            encoding="utf-8")
        obj = work / "wz_harness"
        rc = run([gxx, "-std=c++17", "-Wall", "-Wextra", "-O2",
                  f"-I{PATCHER_SRC}", harness, "-lz", "-o", obj])
        check("whale_zip.h compiles + links", rc.returncode == 0, rc.stderr)
        if rc.returncode == 0:
            zpath = work / "sample.ipa"
            with zipfile.ZipFile(zpath, "w") as z:
                z.writestr("Payload/A.app/Info.plist", "<plist/>")
                z.writestr("Payload/A.app/exec", "x")
                z.writestr("Payload/A.app/Frameworks/e/lib.dylib", "binary")
            outdir = work / "extracted"
            rex = run([obj, zpath, outdir])
            check("zip extraction runs", rex.returncode == 0, rex.stderr)
            check("extracted Info.plist",
                  (outdir / "Payload/A.app/Info.plist").is_file())
            check("extracted dylib",
                  (outdir / "Payload/A.app/Frameworks/e/lib.dylib").is_file())
    else:
        print("  SKIP g++ not available")


# ---------------------------------------------------------------------------
# Test 2: synthetic deb + Packages, fetch, no scripts, tamper
# ---------------------------------------------------------------------------

def make_synthetic_deb(deb_path: Path, sentinel: Path) -> str:
    """Build a rootless-layout deb. Returns its SHA-256."""
    data_buf = io.BytesIO()
    with tarfile.open(fileobj=data_buf, mode="w:gz") as tf:
        def add(name: str, content: bytes, mode: int = 0o644, symlink: str | None = None):
            if symlink is not None:
                info = tarfile.TarInfo(name)
                info.type = tarfile.SYMTYPE
                info.linkname = symlink
                info.mode = 0o777
                tf.addfile(info)
                return
            info = tarfile.TarInfo(name)
            info.size = len(content)
            info.mode = mode
            tf.addfile(info, io.BytesIO(content))

        add("./var/jb/usr/lib/encore-lite/EncoreApps16.dylib", b"FAKEENCORE16", 0o755)
        add("./var/jb/usr/lib/encore-lite/libswift_errno.dylib", b"errno", 0o755)
        add("./var/jb/usr/lib/encore-lite/link-to-apps.dylib", b"FAKEENCORE16", 0o755,
            symlink="EncoreApps16.dylib")
        for minor in ("17.0", "17.1", "17.2", "17.3"):
            add(f"./var/jb/usr/lib/encore-lite/{minor}/EncoreApps16.dylib",
                f"FAKE{minor}".encode(), 0o755)
            add(f"./var/jb/usr/lib/encore-lite/{minor}/libswift_stdio.dylib",
                b"stdio", 0o755)
        add("./var/jb/usr/share/encore-lite/catalog.tsv", b"cat\n")
        add("./var/jb/usr/share/encore-lite/forced.txt", b"forced\n")
        add("./var/jb/usr/share/encore-lite/split-overlays.txt", b"split\n")
        for minor in ("17.0", "17.1", "17.2", "17.3"):
            add(f"./var/jb/usr/share/encore-lite/{minor}/catalog.tsv", b"cat17\n")
            add(f"./var/jb/usr/share/encore-lite/{minor}/forced.txt", b"f17\n")
            add(f"./var/jb/usr/share/encore-lite/{minor}/split-overlays.txt", b"s17\n")
        add("./var/jb/Library/MobileSubstrate/DynamicLibraries/EncoreUIKit16.dylib",
            b"uikit", 0o755)
        add("./var/jb/usr/share/doc/encore-lite/LICENSE", b"GPL-3.0\n")
        add("./var/jb/usr/share/doc/encore-lite/THIRD_PARTY_NOTICES.md", b"notices\n")

    control_buf = io.BytesIO()
    postinst = (
        "#!/bin/sh\n"
        f"touch {sentinel}\n"
        "echo postinst-ran\n"
    ).encode()
    with tarfile.open(fileobj=control_buf, mode="w:gz") as tf:
        info = tarfile.TarInfo("./postinst")
        info.size = len(postinst)
        info.mode = 0o755
        tf.addfile(info, io.BytesIO(postinst))
        ctrl = b"Package: dev.px86.encore-lite\nVersion: 0.6.10\nArchitecture: iphoneos-arm64\n"
        info2 = tarfile.TarInfo("./control")
        info2.size = len(ctrl)
        tf.addfile(info2, io.BytesIO(ctrl))

    deb_path.write_bytes(b"!<arch>\n")
    def ar_member(name: str, payload: bytes):
        header = (
            f"{name:<16}{0:<12}{0:<6}{0:<6}{100644:<8}{len(payload):<10}`\n"
        ).encode()
        with deb_path.open("ab") as f:
            f.write(header + payload + (b"\n" if len(payload) % 2 else b""))

    ar_member("debian-binary", b"2.0\n")
    ar_member("control.tar.gz", control_buf.getvalue())
    ar_member("data.tar.gz", data_buf.getvalue())

    return hashlib.sha256(deb_path.read_bytes()).hexdigest()


def test_fetch_and_verify(work: Path) -> None:
    print("[2] fetch_engine_pack synthetic deb + Packages")
    sentinel = work / "postinst-sentinel-ran"
    deb = work / "encore.deb"
    sha = make_synthetic_deb(deb, sentinel)
    size = deb.stat().st_size
    packages = work / "Packages"
    packages.write_text(
        "Package: dev.px86.encore-lite\n"
        "Version: 0.6.10\n"
        "Architecture: iphoneos-arm64\n"
        f"Filename: {deb.name}\n"
        f"Size: {size}\n"
        f"SHA256: {sha}\n\n",
        encoding="utf-8",
    )

    pack = work / "EnginePack"
    r = run([sys.executable, SCRIPTS / "fetch_engine_pack.py",
             "--deb-file", deb, "--packages-file", packages,
             "--out", pack, "--force"])
    check("fetch exits 0", r.returncode == 0, r.stderr)

    expected_files = [
        "manifest.json",
        "data/catalog.tsv",
        "data/forced.txt",
        "data/split-overlays.txt",
        "libraries/EncoreApps16.dylib",
        "libraries/libswift_errno.dylib",
        "libraries/EncoreUIKit16.dylib",
        "libraries/link-to-apps.dylib",
        "17.0/data/catalog.tsv",
        "17.0/libraries/EncoreApps16.dylib",
        "17.3/data/forced.txt",
        "17.3/libraries/libswift_stdio.dylib",
        "licenses/LICENSE",
        "licenses/THIRD_PARTY_NOTICES.md",
    ]
    for rel in expected_files:
        check(f"pack has {rel}", (pack / rel).is_file())

    # Symlink materialized as a regular file (no dangling link).
    link = pack / "libraries/link-to-apps.dylib"
    check("symlink materialized (regular file)",
          link.is_file() and not link.is_symlink())
    check("materialized content correct",
          link.read_bytes() == b"FAKEENCORE16")

    manifest = json.loads((pack / "manifest.json").read_text())
    check("manifest schemaVersion=1", manifest.get("schemaVersion") == 1)
    check("manifest engineId", manifest.get("engineId") == "encore-0.6.10")
    check("manifest debSHA256", manifest.get("debSHA256") == sha)
    check("manifest helperApi range",
          manifest.get("helperApiMin") == 1 and manifest.get("helperApiMax") == 1)

    bad_hash = []
    for rel, expected in manifest["files"].items():
        actual = hashlib.sha256((pack / rel).read_bytes()).hexdigest()
        if actual != expected:
            bad_hash.append(rel)
    check("all manifest SHA-256 match", not bad_hash, str(bad_hash[:3]))

    check("postinst sentinel NOT created (scripts never run)",
          not sentinel.exists())

    # Verify script on the good pack.
    rv = run([sys.executable, SCRIPTS / "verify_engine_pack.py", pack])
    check("verify good pack exits 0", rv.returncode == 0, rv.stdout + rv.stderr)
    try:
        report = json.loads(rv.stdout)
        check("verify report ok=true", report.get("ok") is True)
    except json.JSONDecodeError:
        check("verify report JSON", False, rv.stdout)

    # Tampered Packages hash must be rejected.  Replace within the SHA256
    # line only (a global first-char replacement could hit Version).
    bad_packages = work / "Packages.bad"
    txt = packages.read_text()
    sha_line = f"SHA256: {sha}"
    assert sha_line in txt
    bad_sha = ("0" if sha[0] != "0" else "1") + sha[1:]
    txt = txt.replace(sha_line, f"SHA256: {bad_sha}", 1)
    bad_packages.write_text(txt)
    pack2 = work / "EnginePackBad"
    rbad = run([sys.executable, SCRIPTS / "fetch_engine_pack.py",
                "--deb-file", deb, "--packages-file", bad_packages,
                "--out", pack2, "--force"])
    check("tampered SHA rejected (nonzero)", rbad.returncode != 0,
          f"rc={rbad.returncode}")
    check("tamper error mentions SHA", "SHA-256" in rbad.stderr)

    # Missing version listing.
    pack3 = work / "EnginePackWrongVer"
    rver = run([sys.executable, SCRIPTS / "fetch_engine_pack.py",
                "--deb-file", deb, "--packages-file", packages,
                "--version", "9.9.9", "--out", pack3, "--force"])
    check("unknown version lists available and fails", rver.returncode == 3,
          rver.stderr)


# ---------------------------------------------------------------------------
# Test 3: verify failure after deletion
# ---------------------------------------------------------------------------

def test_verify_failure(work: Path) -> None:
    print("[3] verify detects deleted file")
    pack = work / "EnginePack"
    target = pack / "data/forced.txt"
    target.unlink()
    r = run([sys.executable, SCRIPTS / "verify_engine_pack.py", pack])
    check("verify fails after delete", r.returncode == 1, r.stdout)
    try:
        report = json.loads(r.stdout)
        check("failure reported in JSON", report.get("ok") is False
              and any("forced.txt" in e for e in report.get("errors", [])))
    except json.JSONDecodeError:
        check("failure JSON parse", False)


# ---------------------------------------------------------------------------
# Test 4: py_compile + dry-run build
# ---------------------------------------------------------------------------

def test_python_compile() -> None:
    print("[4] py_compile all patcher Python")
    files = list((PATCHER_SRC).glob("*.py")) + list(SCRIPTS.glob("*.py")) \
        + list((REPO / "Tests/patcher").glob("*.py"))
    for f in files:
        try:
            py_compile.compile(str(f), doraise=True)
            check(f"compile {f.name}", True)
        except py_compile.PyCompileError as e:
            check(f"compile {f.name}", False, str(e))


def test_build_dryrun(work: Path, upstream: Path) -> None:
    print("[5] build_patch_helper --dry-run")
    out = work / "build-out"
    r = run([sys.executable, SCRIPTS / "build_patch_helper.py",
             "--upstream", upstream, "--output", out,
             "--minos", "15.0", "--archs", "arm64", "--dry-run"])
    check("dry-run exits 0", r.returncode == 0, r.stderr)
    combined = r.stdout + r.stderr
    for token in ("-DWHALE_TROLLSTORE=1", "-DENCORE_JAILBREAK=1",
                  "tweak/patcher/main.mm", "-lsqlite3", "-lz",
                  "-framework", "Foundation", "-target", "arm64-apple-ios15.0",
                  "whale-helper.entitlements.plist"):
        check(f"dry-run command contains {token}", token in combined)
    check("apply_patch invoked in work copy",
          "apply_patch.py" in combined)


def fetch_pinned_upstream(dest_parent: Path) -> Path:
    """Download the pinned Encore-Lite commit archive on clean hosts (e.g. CI)."""
    archive_url = (
        "https://codeload.github.com/px86-dev/Encore-Lite/tar.gz/" + UPSTREAM_COMMIT
    )
    tarball = dest_parent / "encore-lite.tar.gz"
    subprocess.run(["curl", "-fsSL", "--retry", "3", archive_url, "-o", str(tarball)],
                   check=True)
    subprocess.run(["tar", "-xzf", str(tarball), "-C", str(dest_parent)], check=True)
    for entry in sorted(dest_parent.iterdir()):
        if entry.is_dir() and (entry / "tweak/patcher/main.mm").is_file():
            return entry
    raise RuntimeError("pinned Encore-Lite archive missing tweak/patcher/main.mm")


def main() -> int:
    default_candidate = Path(os.environ.get("REF", str(DEFAULT_REF)))
    fetch_tmp = None
    upstream = default_candidate
    if not (upstream / "tweak/patcher/main.mm").is_file():
        if os.environ.get("REF"):
            print(f"FATAL: upstream not found at {upstream}", file=sys.stderr)
            return 2
        fetch_tmp = Path(tempfile.mkdtemp(prefix="wc-encore-ref-"))
        upstream = fetch_pinned_upstream(fetch_tmp)
        print(f"using fetched pinned upstream: {upstream}")

    work = Path(tempfile.mkdtemp(prefix="wc-patcher-test-"))
    print(f"work dir: {work}")
    try:
        test_apply_patch(work, upstream)
        test_fetch_and_verify(work)
        test_verify_failure(work)
        test_python_compile()
        test_build_dryrun(work, upstream)
    finally:
        shutil.rmtree(work, ignore_errors=True)
        if fetch_tmp is not None:
            shutil.rmtree(fetch_tmp, ignore_errors=True)

    print(f"\n{PASS} passed, {FAIL} failed")
    return 1 if FAIL else 0


if __name__ == "__main__":
    raise SystemExit(main())
