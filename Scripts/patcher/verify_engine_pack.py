#!/usr/bin/env python3
"""verify_engine_pack.py - validate a WhaleCompat Engine Pack.

Checks:
  * manifest.json parses and has schemaVersion == 1 and a helperApi range
    compatible with helperApiMin <= 1 <= helperApiMax;
  * every file listed in manifest.files exists and its SHA-256 matches;
  * the iOS 16 flat resources are present
    (libraries/EncoreApps16.dylib + data/{catalog,forced,split-overlays});
  * every versioned 17.x directory present in the pack has its own
    data/ three-file set and libraries/EncoreApps16.dylib;
  * optionally reports files on disk not recorded in the manifest.

Prints a JSON report and exits 0 when valid, 1 otherwise.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path

REQUIRED_DATA = ("catalog.tsv", "forced.txt", "split-overlays.txt")
VERSION_RE = __import__("re").compile(r"^17\.\d+$")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def verify(pack_dir: Path) -> dict:
    report = {
        "ok": False,
        "packDir": str(pack_dir),
        "schemaVersion": None,
        "engineId": None,
        "version": None,
        "checkedFiles": 0,
        "errors": [],
        "warnings": [],
        "missing": [],
        "hashMismatch": [],
        "unlistedFiles": [],
    }

    manifest_path = pack_dir / "manifest.json"
    if not manifest_path.is_file():
        report["errors"].append("manifest.json is missing")
        return report

    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError) as e:
        report["errors"].append(f"manifest.json cannot be parsed: {e}")
        return report

    report["schemaVersion"] = manifest.get("schemaVersion")
    report["engineId"] = manifest.get("engineId")
    report["version"] = manifest.get("version")

    if manifest.get("schemaVersion") != 1:
        report["errors"].append(
            f"unsupported schemaVersion {manifest.get('schemaVersion')!r} (expected 1)"
        )

    api_min = manifest.get("helperApiMin")
    api_max = manifest.get("helperApiMax")
    if not isinstance(api_min, int) or not isinstance(api_max, int):
        report["errors"].append("helperApiMin/helperApiMax must be integers")
    elif not (api_min <= 1 <= api_max):
        report["errors"].append(
            f"helper API 1 outside supported range [{api_min},{api_max}]"
        )

    files = manifest.get("files")
    if not isinstance(files, dict) or not files:
        report["errors"].append("manifest.files must be a non-empty object")
        files = {}

    listed: set[str] = set()
    for rel, expected in files.items():
        listed.add(rel)
        p = pack_dir / rel
        if not p.is_file():
            report["missing"].append(rel)
            report["errors"].append(f"listed file missing: {rel}")
            continue
        actual = sha256_file(p)
        report["checkedFiles"] += 1
        if actual.lower() != str(expected).lower():
            report["hashMismatch"].append(rel)
            report["errors"].append(
                f"SHA-256 mismatch for {rel}: expected {expected}, actual {actual}"
            )

    # Required iOS 16 flat layout.
    for name in REQUIRED_DATA:
        rel = f"data/{name}"
        if rel not in files or not (pack_dir / rel).is_file():
            report["errors"].append(f"required iOS16 resource missing: {rel}")
    if "libraries/EncoreApps16.dylib" not in files or not (
        pack_dir / "libraries/EncoreApps16.dylib"
    ).is_file():
        report["errors"].append(
            "required iOS16 resource missing: libraries/EncoreApps16.dylib"
        )

    # Every 17.x directory shipped must be self-contained.
    for child in sorted(pack_dir.iterdir()):
        if child.is_dir() and VERSION_RE.match(child.name):
            for name in REQUIRED_DATA:
                rel = f"{child.name}/data/{name}"
                if not (pack_dir / rel).is_file():
                    report["errors"].append(
                        f"required iOS17 resource missing: {rel}"
                    )
            compat = child / "libraries/EncoreApps16.dylib"
            if not compat.is_file():
                report["errors"].append(
                    f"required iOS17 resource missing: {child.name}/libraries/EncoreApps16.dylib"
                )

    # Unlisted regular files (excluding manifest itself).
    for p in pack_dir.rglob("*"):
        if not p.is_file():
            continue
        rel = p.relative_to(pack_dir).as_posix()
        if rel == "manifest.json":
            continue
        if rel not in listed:
            report["unlistedFiles"].append(rel)
            report["warnings"].append(f"file on disk not in manifest: {rel}")

    report["ok"] = not report["errors"]
    return report


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("pack_dir", help="Engine Pack directory")
    ap.add_argument("--quiet", action="store_true", help="only print on failure")
    args = ap.parse_args(argv)

    pack_dir = Path(args.pack_dir).resolve()
    if not pack_dir.is_dir():
        print(json.dumps({"ok": False, "errors": [f"not a directory: {pack_dir}"]},
                         ensure_ascii=False))
        return 2

    report = verify(pack_dir)
    if not args.quiet or not report["ok"]:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
