#!/usr/bin/env python3
"""Sign and package a WhaleCompat .app into a TrollStore-compatible .tipa.

The zip layout is intentionally the same as an iOS IPA:

    Payload/WhaleCompat.app/...

Executable bits and Mach-O files are preserved as Unix modes.  On macOS the
default signer is the bundled ldid; codesign is the fallback.  This script can
also run on Linux with --no-sign for bundle/zip layout tests.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import zipfile
import zlib
from datetime import datetime
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Tuple

ROOT = Path(__file__).resolve().parent.parent
# Pinned ldid v2.1.5 commit; the committed source tree is
# Vendor/ldid-a23f0faadd29ec00a6b7fb2498c3d15af15a7100/ .
# This constant is also asserted by integration tests.
LDID_EXPECTED_COMMIT = "a23f0faadd29ec00a6b7fb2498c3d15af15a7100"
LDID_TRACKED_DIR = f"Vendor/ldid-{LDID_EXPECTED_COMMIT}"
sys.path.insert(0, str(ROOT / "Scripts"))
from entitlements_utils import (  # noqa: E402
    load_entitlements,
    EntitlementValidationError,
    validate_app_entitlements,
    validate_no_legacy_short_keys,
)
from macho_utils import is_macho, read_macho  # noqa: E402


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def find_info_plist(app_bundle: Path) -> Path:
    candidates = [app_bundle / "Info.plist"]
    for p in candidates:
        if p.exists():
            return p
    matches = list(app_bundle.rglob("Info.plist"))
    if matches:
        return matches[0]
    raise FileNotFoundError(f"Info.plist not found in {app_bundle}")


def main_executable(app_bundle: Path) -> Path:
    info = plistlib.loads(find_info_plist(app_bundle).read_bytes())
    name = info.get("CFBundleExecutable") or app_bundle.name[:-4]
    binary = app_bundle / name
    if not binary.exists():
        # Fallback: choose the largest Mach-O at the bundle root.
        roots = [p for p in app_bundle.iterdir() if p.is_file() and is_macho(p)]
        if not roots:
            raise FileNotFoundError(f"main executable {name!r} not found in {app_bundle}")
        binary = max(roots, key=lambda p: p.stat().st_size)
    return binary


def find_entitlements(
    explicit: Optional[str],
    globs: Sequence[str],
    prefer_persona: bool = False,
    fallback: Optional[Path] = None,
) -> Optional[Path]:
    if explicit:
        p = Path(explicit)
        if not p.exists():
            raise FileNotFoundError(f"entitlements file not found: {p}")
        return p.resolve()

    candidates: List[Path] = []
    for pattern in globs:
        candidates.extend(ROOT.glob(pattern))
    candidates = [p.resolve() for p in candidates if p.is_file()]
    if not candidates and fallback and fallback.exists():
        candidates = [fallback.resolve()]

    if not candidates:
        return None

    if prefer_persona:
        persona = []
        for p in candidates:
            try:
                data = plistlib.loads(p.read_bytes())
                if data.get("com.apple.private.persona-mgmt") is True:
                    persona.append(p)
            except Exception:
                continue
        if persona:
            # Prefer the main app file name, then the shortest path.
            persona.sort(key=lambda p: (0 if "WhaleCompat" in p.name else 1, len(str(p)), str(p)))
            return persona[0]

    candidates.sort(key=lambda p: (0 if "WhaleCompat" in p.name else 1, len(str(p)), str(p)))
    return candidates[0]


def run_sign(binary: Path, entitlements: Optional[Path], ldid: Optional[str], allow_unsigned: bool) -> None:
    binary.chmod(binary.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    if not ldid or not Path(ldid).exists():
        if sys.platform != "darwin":
            if allow_unsigned:
                print(f"[package] skip signing (non-macOS/no ldid): {binary.name}")
                return
            raise FileNotFoundError("ldid not found and --allow-unsigned was not set")
        cmd = ["codesign", "--force", "--sign", "-"]
        if entitlements:
            cmd.extend(["--entitlements", str(entitlements)])
        cmd.append(str(binary))
    else:
        # Match upstream EncoreTroll/build.sh:
        # ldid -Cadhoc -S<entitlements> <binary>
        cmd = [ldid, "-Cadhoc"]
        if entitlements:
            cmd.append(f"-S{entitlements}")
        cmd.append(str(binary))

    print("[package] $ " + " ".join(cmd), flush=True)
    result = subprocess.run(cmd, text=True)
    if result.returncode != 0:
        if allow_unsigned:
            print(f"[package] WARNING: signing failed for {binary}, continuing unsigned", file=sys.stderr)
            return
        raise RuntimeError(f"signing failed for {binary}: {' '.join(cmd)}")


def remove_old_signatures(app_bundle: Path) -> None:
    for path in [app_bundle / "_CodeSignature", app_bundle / "embedded.mobileprovision"]:
        if path.is_dir():
            shutil.rmtree(path)
        elif path.exists():
            path.unlink()
    # Nested bundles may contain their own old signatures.
    for nested in app_bundle.rglob("_CodeSignature"):
        if nested.is_dir():
            shutil.rmtree(nested)


def load_ldid_pin() -> Dict[str, object]:
    pins_path = ROOT / "Vendor" / "UPSTREAM-PINS.json"
    if not pins_path.exists():
        raise FileNotFoundError(f"missing dependency pins: {pins_path}")
    data = json.loads(pins_path.read_text(encoding="utf-8"))
    pin = data.get("dependencies", {}).get("ldid", {})
    commit = pin.get("resolvedCommit") or pin.get("ref")
    if not commit:
        raise ValueError("Vendor/UPSTREAM-PINS.json has no ldid resolvedCommit/ref")
    return pin


def ldid_copying_path() -> Path:
    """Resolve the AGPL COPYING text without depending on the git-ignored
    Vendor/ldid download cache.

    Prefer the exact committed source directory
    Vendor/ldid-<commit>/COPYING, then the repository Licenses full text,
    then the legacy Vendor/ldid/COPYING cache (only if present).
    """
    commit = LDID_EXPECTED_COMMIT
    try:
        pin = load_ldid_pin()
        commit = str(pin.get("resolvedCommit") or pin.get("ref") or commit)
    except FileNotFoundError:
        pass
    candidates = [
        ROOT / f"Vendor/ldid-{commit}" / "COPYING",
        ROOT / "Licenses" / "AGPL-3.0-ldid-COPYING.txt",
        ROOT / "Vendor" / "ldid" / "COPYING",
    ]
    for candidate in candidates:
        if candidate.is_file():
            return candidate
    raise FileNotFoundError(
        "ldid COPYING not found: expected tracked "
        f"Vendor/ldid-{commit}/COPYING or Licenses/AGPL-3.0-ldid-COPYING.txt"
    )


def build_ldid_source_info(pin: Dict[str, object]) -> str:
    repo = str(pin.get("repo") or "https://github.com/ProcursusTeam/ldid")
    commit = str(pin.get("resolvedCommit") or pin.get("ref"))
    version = str(pin.get("version") or "unknown")
    archive_sha = pin.get("archiveSha256") or "not recorded"
    tree_sha = pin.get("treeSha256") or "not recorded"
    tracked_dir = f"Vendor/ldid-{commit}"
    upstream_tree = f"{repo}/tree/{commit}"
    raw_ldid_cpp = f"{repo}/raw/{commit}/ldid.cpp"
    return f"""ldid source and build information
====================================

This WhaleCompat .app distributes the independently built ldid executable in
its root directory. ldid is licensed under the GNU Affero General Public
License v3.0 (AGPL-3.0-only). The complete upstream license text is included
as ldid-COPYING.txt and as Licenses/AGPL-3.0-ldid-COPYING.txt.

Upstream repository:
  {repo}

Pinned release/tag:
  {version}

Exact source commit:
  {commit}

Permanent upstream source tree:
  {upstream_tree}

Exact ldid.cpp at that commit:
  {raw_ldid_cpp}

Source archive SHA-256:
  {archive_sha}

Source tree SHA-256:
  {tree_sha}

Corresponding source in this repository:
  {tracked_dir}/   (tracked plain-text tree, 15 files: ldid.cpp, ldid.hpp,
                    lookup2.c, sha1.h, COPYING and build scripts; no .git)

The same directory is archived as
dist/ldid-corresponding-source.tar.gz together with
Scripts/build_ldid.py, Licenses/AGPL-3.0-ldid-COPYING.txt and
THIRD-PARTY-SOURCE.txt.

Source retrieval (alternative):
  git clone {repo}.git
  cd ldid
  git checkout {commit}

Build configuration:
  The default WhaleCompat build compiles only the minimal ad-hoc signing
  subset with these preprocessor definitions. Scripts/build_ldid.py uses the
  tracked {tracked_dir} source directory (never the git-ignored
  Vendor/ldid cache). The exact command is:

    xcrun --sdk iphoneos clang++ \\
      -arch arm64 \\
      -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" \\
      -miphoneos-version-min=15.0 \\
      -O2 -std=c++17 \\
      -DLDID_NOSMIME -DLDID_NOPLIST \\
      -I {tracked_dir} \\
      {tracked_dir}/ldid.cpp \\
      -framework CoreFoundation \\
      -o ldid

  If a future pinned version factors lookup2.c out of ldid.cpp,
  build_ldid.py additionally compiles lookup2.c; for this commit the command
  above is sufficient. No source modifications are applied to ldid.

Invocation at runtime:
  WhaleCompat invokes ldid as an independent child process via
  posix_spawn, e.g. `ldid -Cadhoc -S<entitlements.plist> <binary>`. It is
  not statically or dynamically linked into the main App or any helper.

AGPL source availability:
  The corresponding source for the distributed binary is the exact commit
  above and the tracked {tracked_dir} directory. If WhaleCompat applies a
  source patch to ldid in the future, the patch and corresponding source
  must also be made available under AGPL-3.0.
"""


# Files copied into .app/Licenses/. Each entry is (source path
# relative to repo root, destination file name). Missing sources are hard
# errors only for the core license set; optional upstream text is warned.
LICENSE_RESOURCE_FILES: List[Tuple[str, str, bool]] = [
    ("LICENSE", "GPL-3.0.txt", True),
    ("Licenses/AGPL-3.0-ldid-COPYING.txt", "AGPL-3.0-ldid-COPYING.txt", True),
    ("Licenses/Encore-Lite-LICENSE.txt", "Encore-Lite-LICENSE.txt", True),
    ("Licenses/TrollStore-LICENSE.txt", "TrollStore-LICENSE.txt", True),
    ("Licenses/ChOma-MIT-LICENSE.txt", "ChOma-MIT-LICENSE.txt", True),
    ("Licenses/Apache-2.0.txt", "Apache-2.0.txt", True),
    ("Sources/App/Resources/LICENSE.txt", "LICENSE.txt", False),
    ("THIRD_PARTY_NOTICES.md", "THIRD-PARTY-NOTICES.md", True),
    ("THIRD_PARTY_SOURCES_PLACEHOLDER", "THIRD-PARTY-SOURCE.txt", True),
]


def stage_legal_files(app_bundle: Path) -> List[str]:
    """Copy license/source information into the .app.

    Root-level files preserve the legacy layout (LICENSE,
    THIRD_PARTY_NOTICES.md, ldid-COPYING.txt, ldid-SOURCE-INFO.txt).  The full
    license set is additionally collected under .app/Licenses/ for in-app
    viewing.

    IMPORTANT: never stage a top-level "Resources" directory inside .app.
    CoreFoundation's _CFBundleGetBundleVersionForURL treats any non-framework
    bundle containing a top-level Resources/ (or Contents/ or Support Files/)
    directory as a legacy version-0/1/2 Mac bundle and looks for
    Resources/Info.plist instead of root Info.plist.  That makes CFBundle
    return an empty info dictionary, causing both MIBundle Code=35
    (PackageInspectionFailed) and LaunchServices registration failure
    (TrollStore error 181).
    """
    copied: List[str] = []

    for source_name, destination_name in [
        ("LICENSE", "LICENSE"),
        ("THIRD_PARTY_NOTICES.md", "THIRD_PARTY_NOTICES.md"),
    ]:
        source = ROOT / source_name
        if source.exists():
            shutil.copy2(source, app_bundle / destination_name)
            copied.append(destination_name)

    licenses_dir = app_bundle / "Licenses"
    licenses_dir.mkdir(parents=True, exist_ok=True)

    for source_rel, dest_name, required in LICENSE_RESOURCE_FILES:
        if source_rel == "THIRD_PARTY_SOURCES_PLACEHOLDER":
            source = ROOT / "THIRD-PARTY-SOURCE.txt"
        else:
            source = ROOT / source_rel
        if source.exists():
            shutil.copy2(source, licenses_dir / dest_name)
            copied.append(f"Licenses/{dest_name}")
        elif required:
            raise FileNotFoundError(
                f"required license/source file missing: {source_rel}"
            )

    # Keep a copy of THIRD_PARTY_NOTICES.md under the conventional name used
    # by the in-app license browser as well.
    notices_src = ROOT / "THIRD_PARTY_NOTICES.md"
    if notices_src.exists():
        shutil.copy2(notices_src, licenses_dir / "THIRD_PARTY_NOTICES.md")
        copied.append("Licenses/THIRD_PARTY_NOTICES.md")

    # The ldid license/source documentation is always staged even when the
    # ldid executable is not present in a local layout test, so a pure clone
    # (no Vendor/ldid build cache) still ships the AGPL text and Corresponding
    # Source pointer.  The COPYING text resolves from the tracked commit tree
    # or Licenses/AGPL-3.0-ldid-COPYING.txt.
    copying = ldid_copying_path()
    shutil.copy2(copying, app_bundle / "ldid-COPYING.txt")
    shutil.copy2(copying, licenses_dir / "AGPL-3.0-ldid-COPYING.txt")
    copied.append("ldid-COPYING.txt")
    copied.append("Licenses/AGPL-3.0-ldid-COPYING.txt")

    pin = load_ldid_pin()
    info = build_ldid_source_info(pin)
    (app_bundle / "ldid-SOURCE-INFO.txt").write_text(info, encoding="utf-8")
    (licenses_dir / "ldid-SOURCE-INFO.txt").write_text(info, encoding="utf-8")
    copied.append("ldid-SOURCE-INFO.txt")
    copied.append("Licenses/ldid-SOURCE-INFO.txt")

    return copied


def sign_bundle(
    app_bundle: Path,
    ldid: Optional[str],
    app_ent: Optional[Path],
    patch_ent: Optional[Path],
    install_ent: Optional[Path],
    ldid_ent: Optional[Path],
    allow_unsigned: bool,
) -> Dict[str, int]:
    counts = {"explicit": 0, "macho": 0}
    main_bin = main_executable(app_bundle).resolve()

    # Entitlements for the named top-level helper executables.  The main App
    # binary is signed LAST (outermost) with the five canonical keys.
    helper_ent: Dict[Path, Optional[Path]] = {}
    for name, ent in [
        ("patch-helper", patch_ent),
        ("install-helper", install_ent),
        ("ldid", ldid_ent or install_ent),
    ]:
        candidate = (app_bundle / name).resolve()
        if candidate.exists():
            helper_ent[candidate] = ent

    # Collect every Mach-O inside the bundle (nested dylibs, frameworks,
    # appex, plugins).  Sign deepest paths first: an outer binary that links
    # a nested dylib must be re-signed after the dylib's signature is in place.
    all_macho: List[Path] = []
    for root, _dirs, files in os.walk(app_bundle, topdown=False, followlinks=False):
        for name in files:
            path = Path(root) / name
            if path.is_symlink():
                continue
            if is_macho(path):
                all_macho.append(path.resolve())

    def depth(p: Path) -> int:
        try:
            return len(p.relative_to(app_bundle).parts)
        except ValueError:
            return 0

    all_macho.sort(key=lambda p: (-depth(p), str(p)))

    for binary in all_macho:
        if binary == main_bin:
            continue
        ent = helper_ent.get(binary)
        run_sign(binary, ent, ldid, allow_unsigned)
        if ent is not None:
            counts["explicit"] += 1
        else:
            counts["macho"] += 1

    # Main executable last: baseline registration test with standard
    # App Store-style identifier entitlements only (no private sandbox,
    # persona, or storage keys) so lsd registers it via the normal app path.
    if main_bin.exists() and is_macho(main_bin):
        bundle_id = plistlib.loads(find_info_plist(app_bundle).read_bytes())["CFBundleIdentifier"]
        main_ent = {
            "application-identifier": f"TROLLTROLL.{bundle_id}",
            "com.apple.developer.team-identifier": "TROLLTROLL",
        }
        tmp_fd, tmp_path = tempfile.mkstemp(prefix="whalecompat-main-ent-", suffix=".plist")
        os.close(tmp_fd)
        tmp_plist = Path(tmp_path)
        try:
            tmp_plist.write_bytes(plistlib.dumps(main_ent, fmt=plistlib.FMT_BINARY, sort_keys=False))
            run_sign(main_bin, tmp_plist, ldid, allow_unsigned)
        finally:
            tmp_plist.unlink(missing_ok=True)
        counts["explicit"] += 1

    return counts


def add_directory(zf: zipfile.ZipFile, path: Path, arcname: str) -> None:
    info = zipfile.ZipInfo(arcname.rstrip("/") + "/", date_time=zip_time(path))
    info.external_attr = (0o040755 << 16) | 0x10
    info.compress_type = zipfile.ZIP_DEFLATED
    zf.writestr(info, b"")


def add_symlink(zf: zipfile.ZipFile, path: Path, arcname: str) -> None:
    info = zipfile.ZipInfo(arcname, date_time=zip_time(path, follow_symlinks=False))
    info.external_attr = (0o120777 << 16)
    info.create_system = 3
    zf.writestr(info, os.readlink(path).encode("utf-8"))


def zip_time(path: Path, follow_symlinks: bool = True) -> Tuple[int, int, int, int, int, int]:
    try:
        st = path.stat() if follow_symlinks else os.lstat(path)
        ts = datetime.fromtimestamp(st.st_mtime)
        return (ts.year, ts.month, ts.day, ts.hour, ts.minute, ts.second)
    except Exception:
        return (1980, 1, 1, 0, 0, 0)


def validate_zip_entries(infos: Iterable[zipfile.ZipInfo]) -> None:
    """Reject duplicate names and same-path directory/file conflicts.

    A symlink-to-directory is stored as a non-directory symlink entry and must
    not also be emitted as a trailing-slash directory entry.
    """
    exact_names: set[str] = set()
    normalized_kinds: Dict[str, str] = {}
    for info in infos:
        name = info.filename
        if name in exact_names:
            raise RuntimeError(f"duplicate zip entry: {name}")
        exact_names.add(name)

        normalized = name.rstrip("/")
        mode = (info.external_attr >> 16) & 0xFFFF
        is_directory = name.endswith("/") or stat.S_ISDIR(mode)
        kind = "directory" if is_directory else "non-directory"
        previous = normalized_kinds.get(normalized)
        if previous is not None and previous != kind:
            raise RuntimeError(
                f"zip path {normalized!r} has conflicting entries: {previous} and {kind}"
            )
        normalized_kinds[normalized] = kind


def _downscale_rgba(pixels: bytes, src: int, dst: int) -> bytes:
    out = bytearray(dst * dst * 4)
    ratio = src / dst
    for y in range(dst):
        y0, y1 = int(y * ratio), max(int((y + 1) * ratio), int(y * ratio) + 1)
        y1 = min(y1, src)
        for x in range(dst):
            x0, x1 = int(x * ratio), max(int((x + 1) * ratio), int(x * ratio) + 1)
            x1 = min(x1, src)
            acc = [0, 0, 0, 0]
            n = 0
            for yy in range(y0, y1):
                base = yy * src * 4
                for xx in range(x0, x1):
                    p = base + xx * 4
                    acc[0] += pixels[p]
                    acc[1] += pixels[p + 1]
                    acc[2] += pixels[p + 2]
                    acc[3] += pixels[p + 3]
                    n += 1
            o = (y * dst + x) * 4
            out[o:o + 4] = bytes(v // max(n, 1) for v in acc)
    return bytes(out)


def _png_bytes_from_rgba(rgba: bytes, size: int) -> bytes:
    def chunk(tag: bytes, data: bytes) -> bytes:
        return (
            struct.pack(">I", len(data)) + tag + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )
    raw = b"".join(b"\x00" + rgba[y * size * 4:(y + 1) * size * 4] for y in range(size))
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw, 9))
        + chunk(b"IEND", b"")
    )


def ensure_icon_and_version(app_bundle: Path, build_number: str) -> List[str]:
    """Stage plain filesystem PNG icons and minimal registration metadata.

    TrollStore error 181 (ERR_ICON_CACHE_FAILED) happens when
    LSApplicationWorkspace registerApplicationDictionary: returns NO.  Keep
    the packaged Info.plist and icons free of asset-catalog lookups (no
    Assets.car / AccentColor reference) and free of UTI / document-type
    claims, matching bundles known to register cleanly on TrollStore.
    """
    written: List[str] = []
    info_path = app_bundle / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())

    source_png = (
        ROOT / "Sources" / "App" / "Assets.xcassets" / "AppIcon.appiconset" / "icon-1024.png"
    )
    icon_pngs = ("AppIcon60x60.png", "AppIcon60x60@2x.png", "AppIcon60x60@3x.png")
    if source_png.is_file():
        raw = source_png.read_bytes()
        pos, idat = 8, bytearray()
        width = height = 0
        while pos + 12 <= len(raw):
            length = struct.unpack(">I", raw[pos:pos + 4])[0]
            tag = raw[pos + 4:pos + 8]
            payload = raw[pos + 8:pos + 8 + length]
            if tag == b"IHDR":
                width, height = struct.unpack(">II", payload[:8])
            elif tag == b"IDAT":
                idat.extend(payload)
            elif tag == b"IEND":
                break
            pos += 12 + length
        decoded = zlib.decompress(bytes(idat))
        if width == height and width >= 180 and len(decoded) == width * (1 + width * 4):
            pixels = b"".join(
                decoded[y * (1 + width * 4) + 1:(y + 1) * (1 + width * 4)]
                for y in range(height)
            )
            for size, name in ((60, "AppIcon60x60.png"), (120, "AppIcon60x60@2x.png"), (180, "AppIcon60x60@3x.png")):
                (app_bundle / name).write_bytes(_png_bytes_from_rgba(_downscale_rgba(pixels, width, size), size))
                written.append(name)

    # Remove Assets.car from the staged bundle so neither LaunchServices icon
    # cache nor UILaunchScreen resolution consults the asset catalog.
    assets_car = app_bundle / "Assets.car"
    if assets_car.exists():
        assets_car.unlink()

    if all((app_bundle / name).is_file() for name in icon_pngs):
        icon_entry = {"CFBundleIconFiles": ["AppIcon60x60"], "UIPrerenderedIcon": True}
        info["CFBundleIcons"] = {"CFBundlePrimaryIcon": icon_entry}
        info["CFBundleIconFiles"] = ["AppIcon60x60"]

    # No document types or imported/exported UTIs during initial registration.
    for key in (
        "UTExportedTypeDeclarations",
        "UTImportedTypeDeclarations",
        "CFBundleDocumentTypes",
        "LSApplicationQueriesSchemes",
    ):
        info.pop(key, None)
    info["UILaunchScreen"] = {}
    info["CFBundleDevelopmentRegion"] = "zh-Hans"

    # Use a fresh bundle identity so prior failed LS registrations for
    # older bundle IDs are never consulted.
    info["CFBundleIdentifier"] = "dev.whalecompat.app.v4"

    if build_number:
        info["CFBundleVersion"] = str(build_number)
    # Write Info.plist as a standard binary plist (bplist00). The root cause
    # of earlier Code=35 was the top-level Resources/ directory shadowing
    # root Info.plist from CFBundle, not the XML vs binary encoding.
    info_path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY, sort_keys=False))
    return written


RESERVED_BUNDLE_TOP_DIRS = ("Resources", "Contents", "Support Files")


def assert_no_reserved_bundle_dirs(app_bundle: Path) -> None:
    """Ensure shallow iOS .app root has no legacy Mac bundle subdirectories.

    Any top-level Resources/, Contents/ or Support Files/ directory (matched
    case-insensitively) causes CFBundle to set _version != 3 and ignore root
    Info.plist, breaking both MIBundle validation and LaunchServices
    registration (TrollStore install error 181).
    """
    lowered = {name.lower() for name in RESERVED_BUNDLE_TOP_DIRS}
    bad = sorted(
        entry.name
        for entry in app_bundle.iterdir()
        if entry.is_dir() and entry.name.lower() in lowered
    )
    if bad:
        raise RuntimeError(
            f"reserved legacy bundle directories present at .app root: {bad}; "
            "CFBundle would ignore root Info.plist (MIBundle Code=35 / LS 181)"
        )


def make_tipa(app_bundle: Path, output: Path, app_name: str) -> None:
    assert_no_reserved_bundle_dirs(app_bundle)
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        output.unlink()
    payload_root = Path("Payload") / app_name
    with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        add_directory(zf, app_bundle.parent, "Payload/")
        add_directory(zf, app_bundle, str(payload_root) + "/")

        # os.walk(followlinks=False) is essential: a symlink to a directory
        # must be emitted as one symlink entry and must not be recursed into or
        # also emitted as a real directory.
        for dirpath, dirnames, filenames in os.walk(app_bundle, followlinks=False):
            dirnames.sort()
            filenames.sort()
            current = Path(dirpath)

            for dirname in list(dirnames):
                path = current / dirname
                rel = path.relative_to(app_bundle)
                arcname = str(payload_root / rel)
                if path.is_symlink():
                    add_symlink(zf, path, arcname)
                    # Prevent os.walk from descending through the link.
                    dirnames.remove(dirname)
                else:
                    add_directory(zf, path, arcname)

            for filename in filenames:
                path = current / filename
                rel = path.relative_to(app_bundle)
                arcname = str(payload_root / rel)
                if path.is_symlink():
                    add_symlink(zf, path, arcname)
                    continue

                info = zipfile.ZipInfo(arcname, date_time=zip_time(path))
                is_exec = (path.stat().st_mode & stat.S_IXUSR) or is_macho(path)
                perm = 0o755 if is_exec else 0o644
                info.external_attr = ((stat.S_IFREG | perm) << 16)
                info.create_system = 3
                info.compress_type = zipfile.ZIP_DEFLATED
                # zf.write(path, arcname) rebuilds ZipInfo from disk and would
                # discard the adjusted executable mode, so copy via info.
                with path.open("rb") as source, zf.open(info, "w") as destination:
                    shutil.copyfileobj(source, destination, length=1024 * 1024)

        validate_zip_entries(zf.infolist())


def update_sha256sums(dist_dir: Path, output: Path, digest: str) -> Path:
    sums = dist_dir / "SHA256SUMS.txt"
    line = f"{digest}  {output.name}\n"
    existing = []
    if sums.exists():
        for old in sums.read_text(encoding="utf-8").splitlines():
            if old.strip() and not old.endswith(f"  {output.name}"):
                existing.append(old)
    sums.write_text("\n".join(existing + [line.rstrip()]) + "\n", encoding="utf-8")
    return sums


def verify_tipa(tipa: Path, app_name: str = "WhaleCompat.app") -> Dict[str, object]:
    if not tipa.exists():
        raise FileNotFoundError(tipa)
    with zipfile.ZipFile(tipa) as zf:
        bad = zf.testzip()
        if bad:
            raise RuntimeError(f"corrupt zip member: {bad}")
        validate_zip_entries(zf.infolist())
        names = zf.namelist()
        prefix = f"Payload/{app_name}/"
        lowered_reserved = {d.lower() for d in RESERVED_BUNDLE_TOP_DIRS}
        for n in names:
            if not n.startswith(prefix) or n.endswith("/"):
                continue
            rel = n[len(prefix):]
            if "/" in rel:
                top = rel.split("/", 1)[0]
                # Only flag explicit directory entries or paths under a dir
                if top.lower() in lowered_reserved and f"{prefix}{top}/" in names:
                    raise RuntimeError(f"reserved directory in .app root: {top}")
        if not any(n.startswith(prefix) for n in names):
            raise RuntimeError(f"missing {prefix} entries")
        executable = f"{prefix}WhaleCompat"
        if executable not in names:
            # The executable name may differ if Info.plist was customized.
            info_names = [n for n in names if n.endswith(f"{prefix}Info.plist")]
            if not info_names:
                raise RuntimeError("missing Info.plist")
            data = zf.read(info_names[0])
            info = plistlib.loads(data)
            executable = prefix + info.get("CFBundleExecutable", "WhaleCompat")
        if executable not in names:
            raise RuntimeError(f"missing main executable {executable}")
        modes = {}
        for info in zf.infolist():
            modes[info.filename] = (info.external_attr >> 16) & 0xFFFF
        if not (modes.get(executable, 0) & 0o111):
            raise RuntimeError(f"main executable is not executable in zip: {executable}")
        return {"ok": True, "entries": len(names), "executable": executable, "size": tipa.stat().st_size}


def parse_args(argv: Optional[Sequence[str]] = None) -> argparse.Namespace:
    p = argparse.ArgumentParser(description="Sign and package a TrollStore .tipa")
    p.add_argument("--app-bundle", type=Path, default=None)
    p.add_argument("--output", type=Path, default=None)
    p.add_argument("--ldid", type=str, default=os.environ.get("LDID_PATH", "ldid"))
    p.add_argument("--version", default="1.0.0")
    p.add_argument("--build", default="1")
    p.add_argument("--app-name", default="WhaleCompat.app")
    p.add_argument("--app-entitlements", type=str, default=None)
    p.add_argument("--patch-entitlements", type=str, default=None)
    p.add_argument("--install-entitlements", type=str, default=None)
    p.add_argument("--ldid-entitlements", type=str, default=None)
    p.add_argument("--no-sign", action="store_true", help="do not invoke ldid/codesign")
    p.add_argument("--allow-unsigned", action="store_true", help="continue if signing unavailable/fails")
    p.add_argument("--keep-old-signature", action="store_true", help="do not remove _CodeSignature")
    p.add_argument("--verify-only", type=Path, default=None, help="verify an existing .tipa and exit")
    p.add_argument("--json", action="store_true")
    return p.parse_args(argv)


def main(argv: Optional[Sequence[str]] = None) -> int:
    args = parse_args(argv)
    if args.verify_only:
        result = verify_tipa(args.verify_only, args.app_name)
        print(json.dumps(result, indent=2, ensure_ascii=False))
        return 0

    if args.app_bundle is None or args.output is None:
        raise SystemExit("--app-bundle and --output are required unless --verify-only is used")

    app_bundle = args.app_bundle.resolve()
    if not app_bundle.is_dir():
        raise NotADirectoryError(app_bundle)

    fallback_app_ent = ROOT / "Scripts" / "whalecompat.app.entitlements.plist"
    app_ent = find_entitlements(
        args.app_entitlements,
        [
            "Sources/App/**/*.entitlements",
            "Sources/App/**/*.entitlements.plist",
            "Sources/App/Resources/**/*.entitlements",
            "Sources/App/Resources/**/*.entitlements.plist",
        ],
        prefer_persona=True, fallback=fallback_app_ent,
    )
    patch_ent = find_entitlements(
        args.patch_entitlements,
        [
            "Sources/Patcher/**/*.entitlements",
            "Sources/Patcher/**/*.entitlements.plist",
            "Sources/Patcher/**/*entitlement*.plist",
        ],
        prefer_persona=False,
    )
    install_ent = find_entitlements(
        args.install_entitlements,
        [
            "Sources/Helper/**/*.entitlements",
            "Sources/Helper/**/*.entitlements.plist",
            "Sources/RootBridge/**/*.entitlements",
            "Sources/RootBridge/**/*.entitlements.plist",
        ],
        prefer_persona=False,
    )
    ldid_ent = find_entitlements(
        args.ldid_entitlements,
        [
            "Sources/Helper/**/*.entitlements",
            "Sources/Helper/**/*.entitlements.plist",
        ],
        prefer_persona=False,
    )

    # Validate the files exactly as they will be passed to ldid.  No temporary
    # normalized copy is generated: a short key must be fixed in the source.
    if app_ent is not None:
        validate_app_entitlements(app_ent)
    for label, ent in [
        ("patch-helper entitlements", patch_ent),
        ("install-helper entitlements", install_ent),
        ("ldid entitlements", ldid_ent),
    ]:
        if ent is not None:
            validate_no_legacy_short_keys(ent, label=label)

    legal_files = stage_legal_files(app_bundle)
    ensure_icon_and_version(app_bundle, str(args.build or ""))

    if not args.keep_old_signature:
        remove_old_signatures(app_bundle)

    sign_counts = {"explicit": 0, "macho": 0}
    if not args.no_sign:
        sign_counts = sign_bundle(
            app_bundle, args.ldid, app_ent, patch_ent, install_ent, ldid_ent,
            args.allow_unsigned,
        )

    output = args.output.resolve()
    make_tipa(app_bundle, output, args.app_name)
    digest = sha256_file(output)
    sums = update_sha256sums(output.parent, output, digest)
    verification = verify_tipa(output, args.app_name)

    result = {
        "ok": True,
        "tipa": str(output),
        "sha256": digest,
        "sizeBytes": output.stat().st_size,
        "sizeMB": round(output.stat().st_size / 1024 / 1024, 2),
        "sha256Sums": str(sums),
        "signing": sign_counts,
        "legalFiles": legal_files,
        "entitlements": {
            "app": str(app_ent) if app_ent else None,
            "patchHelper": str(patch_ent) if patch_ent else None,
            "installHelper": str(install_ent) if install_ent else None,
            "ldid": str(ldid_ent) if ldid_ent else None,
        },
        "zip": verification,
    }
    if args.json:
        print(json.dumps(result, indent=2, ensure_ascii=False))
    else:
        print(f"[package] {output}")
        print(f"[package] SHA-256 {digest}")
        print(f"[package] {result['sizeMB']} MB; sums={sums}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
