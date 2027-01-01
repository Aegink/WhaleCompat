#!/usr/bin/env python3
"""Vendor the pinned TrollStore 2.1.1 RootHelper source set.

The script copies only the source trees required by RootHelper/Makefile:
  - RootHelper/
  - Shared/
  - ChOma/ (git submodule; may be empty in a plain codeload tarball)
  - Exploits/fastPathSign/src/
  - LICENSE

It never modifies the upstream source tree.  The official RootHelper main()
is renamed at compile time with -Dmain=trollstore_root_main, so no source
patch is required for the thin WhaleCompat wrapper.

Examples:
  python3 vendor_roothelper.py --src /path/to/TrollStore
  python3 vendor_roothelper.py --fetch --sha256 <optional-sha256>
  python3 vendor_roothelper.py --src /path/to/TrollStore --choma-src /path/to/ChOma
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
from pathlib import Path
from typing import Iterable

PINNED_COMMIT = "88424f683b2a08f34a3f88985f790f97d84ce1df"
UPSTREAM_URL = (
    "https://codeload.github.com/opa334/TrollStore/tar.gz/"
    + PINNED_COMMIT
)
DEFAULT_CHOMA_COMMIT = "964023ddac2286ef8e843f90df64d44ac6a673df"

# Directories copied preserving their relative path.
REQUIRED_DIRS = [
    Path("RootHelper"),
    Path("Shared"),
    Path("ChOma"),
    Path("Exploits/fastPathSign"),
]
REQUIRED_FILES = [
    Path("LICENSE"),
    Path(".gitmodules"),
]
EXPECTED_ROOTHELPER_FILES = [
    "main.m",
    "Makefile",
    "entitlements.plist",
    "devmode.h",
    "devmode.m",
    "jit.h",
    "jit.m",
    "uicache.h",
    "uicache.m",
    "unarchive.h",
    "unarchive.m",
]
EXPECTED_FASTPATH_FILES = [
    "coretrust_bug.c",
    "coretrust_bug.h",
    "codesign.m",
    "codesign.h",
]


def project_root() -> Path:
    return Path(__file__).resolve().parents[2]


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def safe_extract_tar(tar_path: Path, dest: Path) -> Path:
    dest.mkdir(parents=True, exist_ok=True)
    with tarfile.open(tar_path, "r:gz") as tf:
        for member in tf.getmembers():
            target = dest / member.name
            try:
                target.resolve(strict=False).relative_to(dest.resolve())
            except ValueError as exc:
                raise RuntimeError(f"unsafe path in tarball: {member.name}") from exc
        tf.extractall(dest, filter="data")

    roots = [p for p in dest.iterdir() if p.is_dir()]
    if len(roots) != 1:
        raise RuntimeError(f"expected one extracted top-level directory, got {roots}")
    return roots[0]


def fetch_tarball(output_dir: Path, expected_sha256: str | None) -> Path:
    output_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="wc-roothelper-fetch-") as td:
        archive = Path(td) / "TrollStore.tar.gz"
        print(f"Downloading {UPSTREAM_URL}")
        urllib.request.urlretrieve(UPSTREAM_URL, archive)

        actual = sha256_file(archive)
        if expected_sha256 and actual.lower() != expected_sha256.lower():
            raise RuntimeError(
                f"SHA-256 mismatch: expected {expected_sha256}, got {actual}"
            )

        source_root = safe_extract_tar(archive, Path(td) / "extracted")
        if (source_root / "RootHelper" / "main.m").exists() is False:
            raise RuntimeError("downloaded archive does not contain RootHelper/main.m")
        return source_root


def copy_tree(src: Path, dst: Path) -> int:
    if not src.exists():
        return 0
    dst.mkdir(parents=True, exist_ok=True)
    count = 0
    for item in src.rglob("*"):
        rel = item.relative_to(src)
        target = dst / rel
        if item.is_dir():
            target.mkdir(parents=True, exist_ok=True)
        elif item.is_file():
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(item, target)
            count += 1
    return count


def copy_optional_file(source_root: Path, dst: Path, rel: Path) -> bool:
    src = source_root / rel
    if not src.exists() or not src.is_file():
        return False
    target = dst / rel
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src, target)
    return True


def clone_choma(choma_src: str | None, commit: str) -> Path | None:
    if choma_src:
        path = Path(choma_src).expanduser().resolve()
        if not (path / "src").exists():
            raise RuntimeError(f"--choma-src does not contain src/: {path}")
        return path

    with tempfile.TemporaryDirectory(prefix="wc-choma-") as td:
        target = Path(td) / "ChOma"
        url = "https://github.com/opa334/ChOma.git"
        print(f"Fetching ChOma submodule {commit}")
        subprocess.run(
            ["git", "clone", "--quiet", url, str(target)],
            check=True,
        )
        subprocess.run(
            ["git", "-C", str(target), "checkout", "--quiet", commit],
            check=True,
        )
        # Copy before temp directory is removed.
        permanent = Path(tempfile.mkdtemp(prefix="wc-choma-vendor-")) / "ChOma"
        shutil.copytree(target, permanent)
        return permanent


def verify_vendor(vendor: Path) -> dict:
    missing: list[str] = []
    for name in EXPECTED_ROOTHELPER_FILES:
        if not (vendor / "RootHelper" / name).exists():
            missing.append(f"RootHelper/{name}")
    for name in EXPECTED_FASTPATH_FILES:
        if not (vendor / "Exploits/fastPathSign/src" / name).exists():
            missing.append(f"Exploits/fastPathSign/src/{name}")

    choma_files = list((vendor / "ChOma" / "src").glob("*")) if (vendor / "ChOma" / "src").exists() else []
    if not choma_files:
        missing.append("ChOma/src/* (submodule not initialized)")

    return {
        "ok": not missing,
        "missing": missing,
        "chomaSourceFileCount": len(choma_files),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--src", help="local pinned TrollStore repository path")
    parser.add_argument("--fetch", action="store_true",
                        help="download the fixed commit from GitHub codeload")
    parser.add_argument("--output", default=str(project_root() / "Vendor" / "TrollStore"),
                        help="vendor output directory")
    parser.add_argument("--sha256", help="optional expected tarball SHA-256")
    parser.add_argument("--choma-src", help="optional local ChOma checkout")
    parser.add_argument("--fetch-choma", action="store_true",
                        help="clone pinned ChOma commit when submodule is empty")
    parser.add_argument("--choma-commit", default=DEFAULT_CHOMA_COMMIT)
    parser.add_argument("--verify", action="store_true",
                        help="only verify an existing vendor directory")
    args = parser.parse_args()

    vendor = Path(args.output).expanduser().resolve()

    if args.verify:
        report = verify_vendor(vendor)
        print(json.dumps(report, indent=2))
        return 0 if report["ok"] else 2

    if args.fetch and args.src:
        parser.error("--fetch and --src are mutually exclusive")
    if not args.fetch and not args.src:
        default_ref = Path(
            "/home/user/.doubao/agent_mode/workspace/.sessions/"
            "38463011080414466/agents/o_000HXnBUA7c/scratch/repos/TrollStore"
        )
        if default_ref.exists():
            args.src = str(default_ref)
        else:
            parser.error("either --src or --fetch is required")

    if args.fetch:
        source_root = fetch_tarball(vendor, args.sha256)
    else:
        source_root = Path(args.src).expanduser().resolve()
        if not (source_root / "RootHelper" / "main.m").exists():
            raise SystemExit(f"not a TrollStore root (RootHelper/main.m missing): {source_root}")

    if vendor.exists():
        shutil.rmtree(vendor)
    vendor.mkdir(parents=True, exist_ok=True)

    copied_files = 0
    copied_dirs: list[str] = []
    for rel in REQUIRED_DIRS:
        src_dir = source_root / rel
        if not src_dir.exists():
            print(f"warning: missing optional source directory {rel}", file=sys.stderr)
            continue
        copied = copy_tree(src_dir, vendor / rel)
        copied_files += copied
        copied_dirs.append(str(rel))

    for rel in REQUIRED_FILES:
        if copy_optional_file(source_root, vendor, rel):
            copied_files += 1

    choma_source: Path | None = None
    if args.choma_src:
        choma_source = Path(args.choma_src).expanduser().resolve()
    elif args.fetch_choma and not any((vendor / "ChOma" / "src").iterdir() if (vendor / "ChOma" / "src").exists() else []):
        choma_source = clone_choma(None, args.choma_commit)

    if choma_source is not None:
        shutil.rmtree(vendor / "ChOma", ignore_errors=True)
        copied_files += copy_tree(choma_source, vendor / "ChOma")

    verification = verify_vendor(vendor)
    manifest = {
        "upstream": "opa334/TrollStore",
        "commit": PINNED_COMMIT,
        "source": str(source_root),
        "sourceSha256": sha256_file(source_root / "RootHelper" / "main.m")
        if (source_root / "RootHelper" / "main.m").exists() else None,
        "copiedDirectories": copied_dirs,
        "copiedFileCount": copied_files,
        "license": "LICENSE",
        "chomaCommit": args.choma_commit if args.fetch_choma or args.choma_src else None,
        "verification": verification,
        "note": "Official main.m is unmodified; compile renames main via -Dmain=trollstore_root_main.",
    }
    (vendor / "WC-VENDOR-MANIFEST.json").write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )

    print(json.dumps(manifest, indent=2, ensure_ascii=False))
    if not verification["ok"]:
        print("warning: required source files are missing; initialize ChOma or pass --choma-src/--fetch-choma.",
              file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
