#!/usr/bin/env python3
"""Build/verify the bundled iOS arm64 `ldid` used by patch-helper/RootHelper.

Upstream evidence:
  EncoreTroll/build.sh lines 10-12 and 43-52 pinned ProcursusTeam/ldid and
  compiled only ldid.cpp with:
    -DLDID_NOSMIME -DLDID_NOPLIST -framework CoreFoundation
  This avoids the full libplist/OpenSSL dependency chain for ad-hoc signing.

The pinned v2.1.5 source still contains the same compile guards.  If a future
pin genuinely needs lookup2.c, the fallback below adds it.
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "Scripts"))
from macho_utils import assert_min_os, read_macho  # noqa: E402


def run(cmd: list[str], cwd: Path | None = None) -> None:
    print("[ldid] $ " + " ".join(cmd), flush=True)
    result = subprocess.run(cmd, cwd=str(cwd) if cwd else None, text=True)
    if result.returncode != 0:
        raise RuntimeError(f"command failed ({result.returncode}): {' '.join(cmd)}")


def tracked_source_dir() -> Path:
    """Return the committed ldid source tree.

    Prefer Vendor/ldid-<resolvedCommit>/ so a clean git clone builds without
    the git-ignored Vendor/ldid fetch cache.  Fall back to the legacy cache
    only when the pinned directory is absent (e.g. an older checkout).
    """
    pins = ROOT / "Vendor" / "UPSTREAM-PINS.json"
    commit = ""
    try:
        import json

        data = json.loads(pins.read_text(encoding="utf-8"))
        commit = str(
            data.get("dependencies", {})
            .get("ldid", {})
            .get("resolvedCommit", "")
        )
    except Exception:
        commit = ""
    if commit:
        tracked = ROOT / f"Vendor/ldid-{commit}"
        if (tracked / "ldid.cpp").exists():
            return tracked
    legacy = ROOT / "Vendor" / "ldid"
    if (legacy / "ldid.cpp").exists():
        return legacy
    return ROOT / "Vendor" / "ldid"


def ensure_source(source: Path, offline: bool) -> Path:
    if (source / "ldid.cpp").exists():
        return source
    if offline:
        raise FileNotFoundError(
            f"ldid source not found at {source}; run Scripts/fetch_deps.py without --offline"
        )
    fetch = ROOT / "Scripts" / "fetch_deps.py"
    run([sys.executable, str(fetch), "--no-zsign"])
    if not (source / "ldid.cpp").exists():
        raise FileNotFoundError(f"fetch_deps did not populate {source}")
    return source


def compile_arch(source: Path, out: Path, sdk: str, min_os: str, arch: str) -> None:
    out.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        "xcrun", "--sdk", "iphoneos", "clang++",
        "-arch", arch,
        "-isysroot", sdk,
        f"-miphoneos-version-min={min_os}",
        "-O2", "-std=c++17",
        "-DLDID_NOSMIME", "-DLDID_NOPLIST", "-Dauto_ptr=unique_ptr",
        f"-I{source}",
        str(source / "ldid.cpp"),
        "-x", "c", str(source / "lookup2.c"),
        "-framework", "CoreFoundation",
        "-o", str(out),
    ]
    try:
        run(cmd)
        return
    except RuntimeError as first:
        # Some ldid versions factor lookup2.c out of ldid.cpp.  The normal
        # pinned build does not need this, but adding it as a fallback keeps
        # the script useful across minor source layout changes.
        lookup = source / "lookup2.c"
        if not lookup.exists() or "lookup2" not in str(first).lower():
            raise
        cmd.insert(-2, str(lookup))
        run(cmd)


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description="Build iOS ldid for WhaleCompat")
    p.add_argument("--source", type=Path, default=tracked_source_dir())
    p.add_argument("--output", type=Path, default=ROOT / "build" / "ldid" / "ldid")
    p.add_argument("--sdk", default=os.environ.get("IPHONEOS_SDK", ""))
    p.add_argument("--min-os", default="15.0")
    p.add_argument("--archs", default="arm64", help="comma-separated architectures")
    p.add_argument("--skip-build", action="store_true", help="only verify an existing binary")
    p.add_argument("--offline", action="store_true")
    p.add_argument("--no-strip", action="store_true")
    args = p.parse_args(argv)

    output = args.output.resolve()
    if args.skip_build:
        if not output.exists():
            raise FileNotFoundError(f"ldid not found: {output}")
    else:
        if sys.platform != "darwin":
            raise SystemExit(
                "ldid cross-compilation requires macOS + iPhoneOS SDK. "
                "On Linux use --verify with a prebuilt Mach-O, or run Scripts/build.sh on macOS."
            )
        sdk = args.sdk
        if not sdk:
            sdk = subprocess.check_output(
                ["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True
            ).strip()
        source = ensure_source(args.source.resolve(), args.offline)
        archs = [a.strip() for a in args.archs.split(",") if a.strip()]
        slices = []
        for arch in archs:
            tmp = output.with_name(f"ldid-{arch}")
            compile_arch(source, tmp, sdk, args.min_os, arch)
            slices.append(tmp)
        if len(slices) == 1:
            shutil.move(str(slices[0]), str(output))
        else:
            run(["xcrun", "lipo", "-create", *map(str, slices), "-output", str(output)])
            for item in slices:
                item.unlink(missing_ok=True)
        if not args.no_strip:
            try:
                run(["xcrun", "strip", "-x", str(output)])
            except RuntimeError:
                pass
        output.chmod(0o755)

    info = read_macho(output)
    assert_min_os(output, args.min_os)
    print(f"[ldid] ready: {output} archs={info.archs} minOS={info.min_os} sdk={info.sdk}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
