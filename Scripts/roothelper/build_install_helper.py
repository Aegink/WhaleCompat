#!/usr/bin/env python3
"""Build WhaleCompat's install-helper from pinned TrollStore RootHelper sources.

The official RootHelper main() is compiled with:

    -Dmain=trollstore_root_main

and WCInstallHelperExtra.m provides a new `main` that handles:
    version / selftest / list-installed / extract
then forwards every other command to trollstore_root_main().

Source groups are checked against RootHelper/Makefile at commit
88424f683b2a08f34a3f88985f790f97d84ce1df:
    $(wildcard *.m)
    $(wildcard ../Shared/*.m)
    $(wildcard ../ChOma/src/*.c)
    ../Exploits/fastPathSign/src/coretrust_bug.c
    ../Exploits/fastPathSign/src/codesign.m

Example:
  python3 build_install_helper.py \
    --vendor Vendor/TrollStore \
    --output build/install-helper \
    --sdk iphoneos \
    --ldid /path/to/ldid
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import struct
import subprocess
import sys
from pathlib import Path
from typing import Any

PINNED_COMMIT = "88424f683b2a08f34a3f88985f790f97d84ce1df"
DEFAULT_MINOS = "15.0"
DEFAULT_ARCH = "arm64"

PUBLIC_FRAMEWORKS = ["CoreTelephony"]
PRIVATE_FRAMEWORKS = [
    "SpringBoardServices",
    "BackBoardServices",
    "MobileContainerManager",
    "FrontBoardServices",
    "RunningBoardServices",
]

REQUIRED_ROOTHELPER = [
    "main.m", "Makefile", "entitlements.plist", "devmode.m", "jit.m",
    "uicache.m", "unarchive.m",
]


def project_root() -> Path:
    return Path(__file__).resolve().parents[2]


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def parse_makefile_sources(vendor: Path) -> tuple[list[Path], list[str]]:
    """Return source files using the wildcard groups in RootHelper/Makefile.

    The explicit fastPathSign files are appended because the Makefile adds
    them only outside the wildcard expression.
    """
    warnings: list[str] = []
    sources: list[Path] = []

    roothelper = vendor / "RootHelper"
    shared = vendor / "Shared"
    choma = vendor / "ChOma" / "src"
    fastpath = vendor / "Exploits" / "fastPathSign" / "src"

    for directory, pattern in [
        (roothelper, "*.m"),
        (shared, "*.m"),
        (choma, "*.c"),
    ]:
        if directory.exists():
            sources.extend(sorted(directory.glob(pattern)))
        else:
            warnings.append(f"missing source directory: {directory}")

    for name in ["coretrust_bug.c", "codesign.m"]:
        path = fastpath / name
        if path.exists():
            sources.append(path)
        else:
            warnings.append(f"missing fastPathSign source: {path}")

    # Deduplicate while preserving order.
    unique: list[Path] = []
    seen: set[str] = set()
    for path in sources:
        key = str(path.resolve())
        if key not in seen:
            seen.add(key)
            unique.append(path)

    if not any(p.name == "main.m" and p.parent == roothelper for p in unique):
        warnings.append("RootHelper/main.m was not found")

    unique = [p for p in unique if p.name not in ("TSListControllerShared.m", "TSPresentationDelegate.m")]
    return unique, warnings


def read_macho_minos(path: Path) -> str | None:
    """Read the highest LC_BUILD_VERSION/LC_VERSION_MIN_IPHONEOS minOS.

    This is intentionally minimal and supports thin and fat Mach-O files.
    """
    data = path.read_bytes()
    if len(data) < 32:
        return None

    def u32(offset: int, big: bool = False) -> int:
        value = struct.unpack_from(">I" if big else "<I", data, offset)[0]
        return value

    def parse_slice(offset: int, size: int) -> int:
        if offset + 32 > len(data) or size < 32:
            return 0
        magic = u32(offset)
        if magic in (0xCAFEBABE, 0xBEBAFECA):
            return 0
        is64 = magic in (0xFEEDFACF, 0xCFFAEDFE)
        header_size = 32 if is64 else 28
        ncmds = u32(offset + 16)
        sizeofcmds = u32(offset + 20)
        end = offset + header_size + sizeofcmds
        if end > len(data):
            return 0

        cmd_offset = offset + header_size
        highest = 0
        for _ in range(ncmds):
            if cmd_offset + 8 > end:
                break
            cmd = u32(cmd_offset)
            cmd_size = u32(cmd_offset + 4)
            if cmd_size < 8 or cmd_offset + cmd_size > end:
                break
            if cmd == 0x32 and cmd_size >= 20:  # LC_BUILD_VERSION
                highest = max(highest, u32(cmd_offset + 12))
            elif cmd == 0x25 and cmd_size >= 16:  # LC_VERSION_MIN_IPHONEOS
                highest = max(highest, u32(cmd_offset + 8))
            cmd_offset += cmd_size
        return highest

    magic = u32(0)
    if magic in (0xCAFEBABE, 0xBEBAFECA):
        big = magic == 0xCAFEBABE
        count = u32(4, big)
        highest = 0
        arch_offset = 8
        for _ in range(count):
            if arch_offset + 20 > len(data):
                break
            slice_offset = u32(arch_offset + 8, big)
            slice_size = u32(arch_offset + 12, big)
            highest = max(highest, parse_slice(slice_offset, slice_size))
            arch_offset += 20
        version = highest
    else:
        version = parse_slice(0, len(data))

    if version == 0:
        return None
    major = (version >> 16) & 0xFFFF
    minor = (version >> 8) & 0xFF
    patch = version & 0xFF
    return f"{major}.{minor}" if patch == 0 else f"{major}.{minor}.{patch}"


def version_tuple(value: str) -> tuple[int, ...]:
    parts = []
    for part in value.split("."):
        try:
            parts.append(int(part))
        except ValueError:
            parts.append(0)
    return tuple(parts)


def run_command(cmd: list[str], dry_run: bool) -> None:
    printable = " ".join(f"'{x}'" if " " in x else x for x in cmd)
    print(f"$ {printable}")
    if dry_run:
        return
    result = subprocess.run(cmd, text=True)
    if result.returncode != 0:
        raise SystemExit(f"command failed ({result.returncode}): {printable}")


def brew_prefix(package: str) -> Path | None:
    """Return a Homebrew prefix for `package` without requiring brew to be on
    PATH in a minimal CI image.  Used for HEADER search paths only."""
    import shutil

    brew = shutil.which("brew")
    if not brew:
        return None
    try:
        out = subprocess.check_output(
            [brew, "--prefix", package], text=True, stderr=subprocess.DEVNULL
        ).strip()
        p = Path(out)
        return p if p.is_dir() else None
    except (OSError, subprocess.CalledProcessError):
        return None


def build_include_dirs(vendor: Path, helper_dir: Path) -> list[Path]:
    """Header-only search paths.

    Homebrew openssl/libarchive prefixes are acceptable for -I because headers
    are platform independent; their shared libraries MUST NOT be linked into
    the iOS binary.
    """
    dirs = [
        vendor / "RootHelper",
        vendor / "Shared",
        vendor / "ChOma" / "src",
        vendor / "Exploits" / "fastPathSign" / "src",
        helper_dir,
        helper_dir / "Shims",
    ]
    for pkg, fallback in [
        ("openssl@3", Path("/opt/homebrew/opt/openssl@3")),
        ("openssl@3", Path("/usr/local/opt/openssl@3")),
        ("libarchive", Path("/opt/homebrew/opt/libarchive")),
        ("libarchive", Path("/usr/local/opt/libarchive")),
    ]:
        prefix = brew_prefix(pkg)
        if prefix is not None:
            dirs.append(prefix / "include")
        if fallback.exists():
            dirs.append(fallback / "include")
    dirs.extend([Path("/opt/homebrew/include"), Path("/usr/local/include")])
    # Honor CFLAGS/CPPFLAGS exported by CI (e.g. the OpenSSL include prefix).
    for env_name in ("CPPFLAGS", "CFLAGS"):
        for token in os.environ.get(env_name, "").split():
            if token.startswith("-I") and len(token) > 2:
                dirs.append(Path(token[2:]))
    # De-duplicate while preserving order.
    unique: list[Path] = []
    seen: set[str] = set()
    for d in dirs:
        key = str(d)
        if key not in seen:
            seen.add(key)
            unique.append(d)
    return unique


def build_link_lib_dirs(vendor: Path) -> list[Path]:
    """Library search paths for the iOS link.

    Only the ChOma iOS static-archive directory is allowed.  Homebrew
    lib/ directories (openssl@3, libarchive, generic /opt/homebrew/lib and
    /usr/local/lib) are intentionally excluded: linking macOS .dylibs into an
    -miphoneos-version-min binary fails and would embed non-iOS code.
    libarchive is resolved from the iPhoneOS SDK (system libarchive.tbd).
    """
    return [vendor / "ChOma" / "external" / "ios"]


def pkg_config_cflags() -> list[str]:
    """Compile-only pkg-config flags for OpenSSL headers.

    `--libs` is deliberately dropped: it would emit Homebrew -L/-l flags that
    must not be used for the iOS link (libcrypto is the ChOma static archive).
    """
    flags: list[str] = []
    for pkg in ("libcrypto",):
        try:
            out = subprocess.check_output(
                ["pkg-config", "--cflags", pkg], text=True
            ).split()
            flags.extend(out)
        except (OSError, subprocess.CalledProcessError):
            pass
    return flags


def verify_static_crypto(crypto_a: Path, dry_run: bool) -> None:
    if dry_run:
        # `make test` runs before `fetch_deps.py`; a missing archive must not
        # fail a link-command dry run. The real build still errors below.
        if crypto_a.is_file():
            print(f"[install-helper] dry-run: will link {crypto_a}")
        else:
            print(
                f"[install-helper] dry-run: {crypto_a} not present yet; "
                "the link line assumes it exists after fetch_deps"
            )
        return
    if not crypto_a.is_file():
        raise SystemExit(
            f"ChOma iOS static libcrypto.a not found: {crypto_a}\n"
            "Run Scripts/fetch_deps.py / vendor_roothelper.py and ensure "
            "Vendor/TrollStore/ChOma/external/ios/libcrypto.a is present."
        )
    # Confirm the archive contains an arm64 slice using the macOS-host tool
    # (xcrun lipo); llvm-lipo may report mixed IR/Mach-O members, which is
    # normal for a fat/bitcode archive, so only the arch presence is asserted.
    lipo = shutil_which("lipo") or (
        "/usr/bin/lipo" if Path("/usr/bin/lipo").exists() else None
    )
    if lipo:
        result = subprocess.run(
            [lipo, "-archs", str(crypto_a)], text=True, capture_output=True
        )
        if result.returncode != 0:
            # Some thin bitcode archives reject -archs; fall back to `file`.
            file_result = subprocess.run(
                ["file", str(crypto_a)], text=True, capture_output=True
            )
            if "arm64" not in file_result.stdout:
                raise SystemExit(
                    f"cannot confirm arm64 in {crypto_a}: "
                    f"{result.stderr.strip() or file_result.stdout}"
                )
        elif "arm64" not in result.stdout:
            raise SystemExit(
                f"ChOma libcrypto.a has no arm64 slice: {result.stdout.strip()}"
            )


def nonmodule_compile_source(source: Path, obj_dir: Path) -> Path:
    # Convert @import to textual include so module XPC guards do not hide extern decls.
    text = source.read_text(encoding='utf-8')
    def _repl(m):
        mod = m.group(1)
        if mod == 'Darwin':
            return '#import ' + chr(60) + 'sys/types.h' + chr(62) + chr(10) + '#import ' + chr(60) + 'sys/sysctl.h' + chr(62) + chr(10) + '#import ' + chr(60) + 'errno.h' + chr(62) + chr(10) + '#import ' + chr(60) + 'unistd.h' + chr(62)
        if mod == 'CoreServices':
            return '#import ' + chr(60) + 'Foundation/Foundation.h' + chr(62)
        hdr = mod + '/' + mod + '.h'
        return '#import ' + chr(60) + hdr + chr(62)
    pattern = r'(?m)^[ 	]*@import\s+([A-Za-z0-9_]+)\s*;[ 	]*$'
    converted, n = re.subn(pattern, _repl, text)
    if 'SpringBoardServices/SpringBoardServices.h' in converted:
        sb_decl = '@interface FBSSystemService : NSObject' + chr(10) + '+ (id)sharedService;' + chr(10) + '- (void)reboot;' + chr(10) + '@end'
        converted = converted.replace('#import ' + chr(60) + 'SpringBoardServices/SpringBoardServices.h' + chr(62), sb_decl)
        converted = converted.replace('#import ' + chr(60) + 'FrontBoardServices/FBSSystemService.h' + chr(62), '')
        n = max(n, 1)
    if 'xpc_connection_create_mach_service' in converted:
        alias_decl = "extern id whale_xpc_conn_create_mach_svc(const char *, void *, unsigned long long) __asm__(\"_xpc_connection_create_mach_service\");\n"
        converted = converted.replace("xpc_connection_create_mach_service", "whale_xpc_conn_create_mach_svc")
        _i = converted.index("\n") + 1
        converted = converted[:_i] + alias_decl + converted[_i:]
        n = max(n, 1)
    if 'kCFCoreFoundationVersionNumber_iOS_15_0' in converted:
        converted = '#define kCFCoreFoundationVersionNumber_iOS_15_0 1800.0' + chr(10) + converted
        n = max(n, 1)
    if n == 0:
        return source
    obj_dir.mkdir(parents=True, exist_ok=True)
    out = obj_dir / (source.stem + '.nonmodule-' + format(abs(hash(str(source)) & 0xffff), '04x') + '.m')
    out.write_text(converted, encoding='utf-8')
    return out


def main(argv: list[str] | None = None) -> int:
    root = project_root()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vendor", default=str(root / "Vendor" / "TrollStore"),
                        help="vendor_roothelper.py output directory")
    parser.add_argument("--output", default=str(root / "build" / "install-helper"))
    parser.add_argument("--sdk", default="iphoneos",
                        help="iphoneos or absolute path to iPhoneOS.sdk")
    parser.add_argument("--minos", default=DEFAULT_MINOS)
    parser.add_argument("--arch", default=DEFAULT_ARCH)
    parser.add_argument("--ldid", default=os.environ.get("LDID", "ldid"))
    parser.add_argument("--signer", choices=["auto", "ldid", "codesign", "none"],
                        default="auto")
    parser.add_argument("--entitlements",
                        default=str(root / "Sources" / "Helper" / "install-helper.entitlements"))
    parser.add_argument("--extra-include", action="append", default=[])
    parser.add_argument("--extra-lib", action="append", default=[])
    parser.add_argument("--extra-cflag", action="append", default=[])
    parser.add_argument("--extra-ldflag", action="append", default=[])
    parser.add_argument("--extra-source", action="append", default=[],
                        help="additional Objective-C/C/C++ source files")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--report", help="write build report JSON")
    parser.add_argument("--require-all-sources", action="store_true")
    args = parser.parse_args(argv)

    vendor = Path(args.vendor).resolve()
    output = Path(args.output).resolve()
    entitlements = Path(args.entitlements).resolve()
    helper_dir = root / "Sources" / "Helper"

    if not (vendor / "RootHelper" / "main.m").exists():
        raise SystemExit(
            f"vendor directory invalid: {vendor}\n"
            "Run Scripts/roothelper/vendor_roothelper.py --src <TrollStore>"
        )

    sources, warnings = parse_makefile_sources(vendor)
    for required in REQUIRED_ROOTHELPER:
        if not (vendor / "RootHelper" / required).exists():
            warnings.append(f"missing RootHelper/{required}")

    extra_sources = [
        helper_dir / "WCInstallHelperExtra.m",
        helper_dir / "WCZipWriter.m",
    ]
    extra_sources.extend(Path(p).resolve() for p in args.extra_source)
    for path in extra_sources:
        if not path.exists():
            warnings.append(f"missing extra source: {path}")

    if args.require_all_sources and warnings:
        for warning in warnings:
            print(f"error: {warning}", file=sys.stderr)
        return 2

    sdk_path: Path | None = None
    sdk_name = args.sdk
    if Path(args.sdk).exists():
        sdk_path = Path(args.sdk).resolve()
        sdk_name = "iphoneos"
    else:
        # Resolve the SDK path for -F/-I.  xcrun is still used for clang.
        try:
            resolved = subprocess.check_output(
                ["xcrun", "--sdk", args.sdk, "--show-sdk-path"],
                text=True,
            ).strip()
            if Path(resolved).exists():
                sdk_path = Path(resolved)
        except (OSError, subprocess.CalledProcessError):
            pass

    include_dirs = build_include_dirs(vendor, helper_dir)
    include_dirs.extend(Path(p) for p in args.extra_include)

    # Only the ChOma iOS archive dir is a link search path; Homebrew lib dirs
    # are intentionally not added (see build_link_lib_dirs).
    lib_dirs = build_link_lib_dirs(vendor)
    lib_dirs.extend(Path(p) for p in args.extra_lib)

    crypto_static = vendor / "ChOma" / "external" / "ios" / "libcrypto.a"
    verify_static_crypto(crypto_static, args.dry_run)

    # Header/compile flags only (no -L/-l from pkg-config).
    pkg_config_flags = pkg_config_cflags()

    compile_commands: list[list[str]] = []
    object_files: list[Path] = []
    obj_dir = output.parent / "obj"
    if not args.dry_run:
        output.parent.mkdir(parents=True, exist_ok=True)
        obj_dir.mkdir(parents=True, exist_ok=True)

    if not args.dry_run:
        for _f in vendor.rglob('*.h'):
            _t = _f.read_text()
            if '@import' in _t:
                _o = []
                for _ln in _t.splitlines():
                    _m = _ln.strip()
                    if _m.startswith('@import') and _m.endswith(';'):
                        _o.append('#import ' + chr(60) + 'Foundation/Foundation.h' + chr(62))
                    else:
                        _o.append(_ln)
                _f.write_text(chr(10).join(_o) + chr(10))

    if not args.dry_run:
        (vendor / "Shared" / "version.h").write_text("// version shim\n")

    for source in sources + extra_sources:
        if not source.exists():
            continue
        obj = obj_dir / (source.stem + f".{abs(hash(str(source)) & 0xffffffff):08x}.o")
        object_files.append(obj)

        cmd = [
            "xcrun", "--sdk", sdk_name, "clang",
            "-arch", args.arch,
            f"-miphoneos-version-min={args.minos}",
        ]
        if source.suffix == ".m":
            cmd.append("-fobjc-arc")
        cmd.extend(["-Wno-unused-command-line-argument", "-fvisibility=default"])
        if sdk_path:
            cmd.extend(["-isysroot", str(sdk_path)])
            cmd.extend(["-F", str(sdk_path / "System/Library/PrivateFrameworks")])
        for include in include_dirs:
            if include.exists():
                cmd.extend(["-I", str(include)])
        for lib in lib_dirs:
            if lib.exists():
                cmd.extend(["-L", str(lib)])
        cmd.extend(pkg_config_flags)
        cmd.extend(args.extra_cflag)

        if source.name == "main.m" and source.parent == vendor / "RootHelper":
            # Official main() becomes trollstore_root_main().  The wrapper's
            # own main is in WCInstallHelperExtra.m.
            cmd.append("-Dmain=trollstore_root_main")

        compile_path = source
        if source.suffix == ".m" and not args.dry_run:
            compile_path = nonmodule_compile_source(source, obj_dir)
        cmd.extend(["-c", str(compile_path), "-o", str(obj)])
        compile_commands.append(cmd)

    link_cmd = [
        "xcrun", "--sdk", sdk_name, "clang",
        "-arch", args.arch,
        f"-miphoneos-version-min={args.minos}",
        "-fobjc-arc",
        # ChOma is an ObjC-capable static archive; force category/class
        # loading so no category is dropped by the dead-stripping linker.
        "-ObjC",
    ]
    if sdk_path:
        link_cmd.extend(["-isysroot", str(sdk_path)])

    # Object files MUST precede libraries for the static linker's
    # left-to-right symbol resolution.
    link_cmd.extend(str(obj) for obj in object_files)

    for lib in lib_dirs:
        if lib.exists():
            link_cmd.extend(["-L", str(lib)])

    for framework in PUBLIC_FRAMEWORKS:
        link_cmd.extend(["-framework", framework])
    if sdk_path:
        private_frameworks = sdk_path / "System" / "Library" / "PrivateFrameworks"
        if private_frameworks.exists():
            link_cmd.extend(["-F", str(private_frameworks)])
    for framework in PRIVATE_FRAMEWORKS:
        link_cmd.extend(["-framework", framework])

    # libarchive resolves from the iPhoneOS SDK (system libarchive.tbd).
    # libcrypto is the ChOma-bundled OpenSSL 3.2.1 iOS static archive
    # (Apache-2.0), linked by absolute path; no Homebrew -L is used.
    link_cmd.extend(["-larchive", str(crypto_static)])
    link_cmd.extend(args.extra_ldflag)
    link_cmd.extend(["-o", str(output)])

    sign_cmd: list[str] = []
    signer = args.signer
    if signer == "auto":
        signer = "ldid" if shutil_which(args.ldid) else ("codesign" if shutil_which("codesign") else "none")

    if signer == "ldid":
        sign_cmd = [args.ldid, f"-S{entitlements}", "-Cadhoc", str(output)]
    elif signer == "codesign":
        sign_cmd = [
            "codesign", "--force", "--sign", "-",
            "--entitlements", str(entitlements),
            "--generate-entitlement-der", str(output),
        ]
    elif signer == "none":
        sign_cmd = []
    else:
        raise SystemExit(f"unknown signer: {signer}")

    report: dict[str, Any] = {
        "ok": False,
        "upstreamCommit": PINNED_COMMIT,
        "vendor": str(vendor),
        "output": str(output),
        "minos": args.minos,
        "arch": args.arch,
        "sources": [str(p) for p in sources + extra_sources],
        "warnings": warnings,
        "compileCommands": compile_commands,
        "linkCommand": link_cmd,
        "signCommand": sign_cmd,
        "signer": signer,
        "dryRun": args.dry_run,
    }

    if args.dry_run:
        report["ok"] = not (args.require_all_sources and warnings)
        print(json.dumps(report, indent=2, ensure_ascii=False))
        if args.report:
            Path(args.report).write_text(json.dumps(report, indent=2) + "\n")
        return 0 if not args.require_all_sources or not warnings else 2

    for cmd in compile_commands:
        run_command(cmd, False)
    run_command(link_cmd, False)

    if sign_cmd:
        if not entitlements.exists():
            raise SystemExit(f"entitlements not found: {entitlements}")
        run_command(sign_cmd, False)

    actual_minos = read_macho_minos(output)
    if actual_minos and version_tuple(actual_minos) > version_tuple(args.minos):
        raise SystemExit(
            f"built binary minOS {actual_minos} is higher than requested {args.minos}"
        )

    report["ok"] = True
    report["actualMinos"] = actual_minos
    report["sha256"] = sha256_file(output)
    report["sizeBytes"] = output.stat().st_size if output.exists() else 0

    if args.report:
        Path(args.report).write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps(report, indent=2, ensure_ascii=False))
    return 0


def shutil_which(name: str) -> str | None:
    import shutil
    return shutil.which(name)


if __name__ == "__main__":
    raise SystemExit(main())
