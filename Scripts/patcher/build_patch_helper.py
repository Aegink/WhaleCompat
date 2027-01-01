#!/usr/bin/env python3
"""build_patch_helper.py - compile the WhaleCompat patch-helper for iOS.

This is the macOS build entry point for the patched Encore-Lite patcher.
It:

  1. copies the upstream Encore-Lite tree to a work directory and applies
     Sources/Patcher/apply_patch.py (idempotent);
  2. compiles every source listed in Sources/Patcher/BUILD_SOURCES.json with
     the same flags upstream tweak/build.py uses for the rootless
     iphoneos-arm64 device build, plus -DWHALE_TROLLSTORE=1;
  3. signs the result ad-hoc with the trimmed WhaleCompat entitlements
     (ldid preferred, codesign fallback);
  4. verifies LC_BUILD_VERSION.minos <= the requested deployment target;
  5. optionally validates/embeds an Engine Pack.

The script really invokes the compiler.  On a Linux build host without the
iPhoneOS SDK, use --dry-run to print the exact commands.

Examples:
  python3 build_patch_helper.py \
      --upstream /path/to/Encore-Lite \
      --output /path/to/WhaleCompat/Sources/Patcher/build \
      --engine-dir /path/to/EnginePack
  python3 build_patch_helper.py --upstream ... --dry-run
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
PATCHER_SRC_DIR = SCRIPT_DIR.parents[1] / "Sources" / "Patcher"
BUILD_SOURCES_JSON = PATCHER_SRC_DIR / "BUILD_SOURCES.json"
APPLY_PATCH = PATCHER_SRC_DIR / "apply_patch.py"
ENTITLEMENTS = PATCHER_SRC_DIR / "whale-helper.entitlements.plist"
VERIFY_ENGINE = SCRIPT_DIR / "verify_engine_pack.py"

PINNED_COMMIT = "21b9b75374254f456eb44e32f0ff9b6282a5fef8"


class BuildError(RuntimeError):
    pass


def run(cmd: list[str], *, dry_run: bool = False, cwd: Path | None = None) -> int:
    printable = " ".join(str(c) for c in cmd)
    print(f"+ {printable}")
    if dry_run:
        return 0
    proc = subprocess.run([str(c) for c in cmd], cwd=str(cwd) if cwd else None)
    if proc.returncode != 0:
        raise BuildError(
            f"command failed ({proc.returncode}):\n{printable}\n"
            "see stderr above."
        )
    return proc.returncode


def xcrun_sdk_path(sdk: str | None) -> str:
    if sdk:
        p = Path(sdk)
        if not p.is_dir():
            raise BuildError(f"--sdk path does not exist: {sdk}")
        return str(p)
    try:
        out = subprocess.check_output(
            ["xcrun", "--sdk", "iphoneos", "--show-sdk-path"],
            text=True, stderr=subprocess.DEVNULL,
        ).strip()
        if not out:
            raise BuildError("empty SDK path from xcrun")
        return out
    except (OSError, subprocess.CalledProcessError) as e:
        raise BuildError(
            "could not locate iPhoneOS.sdk (xcrun). Pass --sdk <path> or run on macOS. "
            f"({e})"
        ) from e


def version_tuple(v: str) -> tuple[int, ...]:
    parts = []
    for x in v.split("."):
        try:
            parts.append(int(x))
        except ValueError:
            parts.append(0)
    return tuple(parts)


# ---------------------------------------------------------------------------
# Mach-O minos inspection (no otool dependency).  Supports thin and fat
# binaries and both LC_BUILD_VERSION (0x32) and LC_VERSION_MIN_IPHONEOS (0x25).
# ---------------------------------------------------------------------------

def _parse_macho_minos(data: bytes, offset: int = 0) -> tuple[int, int] | None:
    if len(data) < offset + 32:
        return None
    magic = struct.unpack_from("<I", data, offset)[0]
    if magic == 0xfeedfacf:  # MH_MAGIC_64
        hdr_size = 32
        ncmds = struct.unpack_from("<I", data, offset + 16)[0]
        sizeofcmds = struct.unpack_from("<I", data, offset + 20)[0]
    elif magic == 0xfeedface:  # MH_MAGIC
        hdr_size = 28
        ncmds = struct.unpack_from("<I", data, offset + 16)[0]
        sizeofcmds = struct.unpack_from("<I", data, offset + 20)[0]
    else:
        return None
    pos = offset + hdr_size
    end = pos + sizeofcmds
    for _ in range(ncmds):
        if pos + 8 > end:
            break
        cmd, csize = struct.unpack_from("<II", data, pos)
        if cmd == 0x32 and csize >= 24:  # LC_BUILD_VERSION
            platform, minos = struct.unpack_from("<II", data, pos + 8)[0], \
                struct.unpack_from("<I", data, pos + 12)[0]
            return (minos >> 16) & 0xFFFF, (minos >> 8) & 0xFF
        if cmd == 0x25 and csize >= 16:  # LC_VERSION_MIN_IPHONEOS
            minos = struct.unpack_from("<I", data, pos + 8)[0]
            return (minos >> 16) & 0xFFFF, (minos >> 8) & 0xFF
        pos += csize
    return None


def read_minos(path: Path) -> tuple[int, int] | None:
    data = path.read_bytes()
    magic = struct.unpack_from(">I", data, 0)[0]
    if magic in (0xcafebabe, 0xcafebabf):  # fat
        nfat = struct.unpack_from(">I", data, 4)[0]
        for i in range(nfat):
            off = struct.unpack_from(">I", data, 8 + i * 20 + 8)[0]
            got = _parse_macho_minos(data, off)
            if got:
                return got
        return None
    return _parse_macho_minos(data, 0)


def check_minos(binary: Path, expected: str) -> None:
    expected_t = version_tuple(expected)
    got = read_minos(binary)
    if got is None:
        # Fall back to otool if present.
        if shutil.which("otool"):
            proc = subprocess.run(
                ["otool", "-l", str(binary)], capture_output=True, text=True
            )
            for line in proc.stdout.splitlines():
                if "minos" in line:
                    val = line.split("minos", 1)[1].strip().split()[0]
                    got = version_tuple(val)
                    break
        if got is None:
            raise BuildError(f"could not read LC_BUILD_VERSION of {binary}")
    if got > expected_t:
        raise BuildError(
            f"{binary.name} minos {got[0]}.{got[1]} exceeds requested {expected}"
        )
    print(f"minos check: {binary.name} -> {got[0]}.{got[1]} (<= {expected})")


# ---------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------

def prepare_tree(upstream: Path, work: Path, dry_run: bool) -> Path:
    if not upstream.is_dir():
        raise BuildError(f"upstream directory not found: {upstream}")
    if work.exists():
        shutil.rmtree(work)
    src = work / "src"
    src.mkdir(parents=True)
    ignore = shutil.ignore_patterns(".git", "build", "*.deb", "*.ipa", "*.o")
    shutil.copytree(upstream, src, dirs_exist_ok=True, ignore=ignore)
    if not dry_run:
        run([sys.executable, str(APPLY_PATCH), str(src)])
    else:
        print(f"[dry-run] would run apply_patch.py on {src}")
    return src


def build_arch(meta: dict, src: Path, sdk: str, arch: str, minos: str,
               out_part: Path, dry_run: bool) -> None:
    mcpu = "apple-a12" if arch == "arm64e" else "apple-a9"
    target = f"{arch}-apple-ios{minos}"
    cmd = [
        "clang++",
        "-target", target,
        "-isysroot", sdk,
        f"-mcpu={mcpu}",
    ]
    if arch == "arm64e":
        cmd.append("-fno-ptrauth-objc-class-ro")
    cmd += meta["cxxFlags"]
    for inc in meta["includeDirs"]:
        cmd.append(inc)
    for d in meta["defines"]:
        cmd.append(f"-D{d['name']}={d['value']}")
    for s in meta["sources"]:
        cmd.append(str(src / s["path"]))
    cmd += meta["frameworks"]
    # Defensive explicit UserNotifications link (see BUILD_SOURCES.json).
    cmd += ["-framework", "UserNotifications"]
    cmd += meta["linkLibraries"]
    cmd += ["-o", str(out_part)]
    # Resolve relative -I. / -Itweak / -Ishims/common against the copied tree.
    run(cmd, dry_run=dry_run, cwd=src)


def sign_binary(binary: Path, entitlements: Path, dry_run: bool,
                no_sign: bool) -> None:
    if no_sign:
        print(f"[sign] skipped (--no-sign): {binary}")
        return
    if not entitlements.is_file():
        raise BuildError(f"entitlements not found: {entitlements}")
    ldid = shutil.which("ldid")
    if ldid:
        run([ldid, f"-S{entitlements}", str(binary)], dry_run=dry_run)
        return
    codesign = shutil.which("codesign")
    if codesign:
        run([codesign, "-f", "-s", "-", "--entitlements", str(entitlements),
             str(binary)], dry_run=dry_run)
        return
    if dry_run:
        print(f"[dry-run] would sign {binary} with {entitlements}")
        return
    raise BuildError(
        "neither ldid nor codesign found; install ldid or pass --no-sign "
        "(the outer pipeline re-signs anyway)."
    )


def validate_engine(engine_dir: Path) -> None:
    if not engine_dir.is_dir():
        raise BuildError(f"--engine-dir not a directory: {engine_dir}")
    if not (engine_dir / "manifest.json").is_file():
        raise BuildError(f"engine pack has no manifest.json: {engine_dir}")
    if VERIFY_ENGINE.is_file():
        proc = subprocess.run(
            [sys.executable, str(VERIFY_ENGINE), str(engine_dir)],
            capture_output=True, text=True,
        )
        print(proc.stdout)
        if proc.returncode != 0:
            print(proc.stderr, file=sys.stderr)
            raise BuildError(f"engine pack verification failed: {engine_dir}")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--upstream", required=True,
                    help="Encore-Lite repo root at the pinned commit")
    ap.add_argument("--work", help="build work dir (default: <output>/work)")
    ap.add_argument("--output", required=True, help="output directory")
    ap.add_argument("--engine-dir", help="optional Engine Pack to validate")
    ap.add_argument("--embed-engine", action="store_true",
                    help="copy the validated Engine Pack into <output>/EnginePack")
    ap.add_argument("--sdk", help="iPhoneOS.sdk path (else xcrun)")
    ap.add_argument("--minos", default="15.0", help="deployment target (default 15.0)")
    ap.add_argument("--archs", default="arm64",
                    help="comma-separated archs, e.g. arm64 or arm64,arm64e")
    ap.add_argument("--entitlements", default=str(ENTITLEMENTS))
    ap.add_argument("--no-sign", action="store_true")
    ap.add_argument("--dry-run", action="store_true",
                    help="print commands without compiling/signing")
    args = ap.parse_args(argv)

    upstream = Path(args.upstream).resolve()
    output = Path(args.output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    work = Path(args.work).resolve() if args.work else output / "work"

    if not BUILD_SOURCES_JSON.is_file():
        raise BuildError(f"missing {BUILD_SOURCES_JSON}")
    meta = json.loads(BUILD_SOURCES_JSON.read_text(encoding="utf-8"))

    archs = [a.strip() for a in args.archs.split(",") if a.strip()]
    if not archs:
        raise BuildError("no architectures")

    if args.engine_dir:
        validate_engine(Path(args.engine_dir).resolve())
        if args.embed_engine:
            dest = output / "EnginePack"
            if dest.exists():
                shutil.rmtree(dest)
            shutil.copytree(Path(args.engine_dir).resolve(), dest)
            print(f"embedded engine pack -> {dest}")

    sdk = "/path/to/iPhoneOS.sdk" if args.dry_run else xcrun_sdk_path(args.sdk)
    print(f"SDK: {sdk}")

    src = prepare_tree(upstream, work, args.dry_run)

    parts: list[Path] = []
    for arch in archs:
        part = work / f"patch-helper.{arch}"
        build_arch(meta, src, sdk, arch, args.minos, part, args.dry_run)
        parts.append(part)

    final = output / "patch-helper"
    if len(parts) == 1:
        if not args.dry_run:
            shutil.copyfile(parts[0], final)
        else:
            print(f"[dry-run] would copy {parts[0]} -> {final}")
    else:
        if args.dry_run:
            print(f"[dry-run] would lipo -create {' '.join(map(str, parts))} -output {final}")
        else:
            run(["lipo", "-create", *parts, "-output", final])

    if not args.dry_run:
        os.chmod(final, 0o755)
        check_minos(final, args.minos)
        print(f"built {final}")
    sign_binary(final, Path(args.entitlements), args.dry_run, args.no_sign)
    if args.dry_run:
        print("[dry-run] build plan complete (no binary produced)")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except BuildError as e:
        print(f"error: {e}", file=sys.stderr)
        raise SystemExit(1)
