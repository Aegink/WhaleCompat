#!/usr/bin/env python3
"""Fetch and pin WhaleCompat build dependencies.

The script is intentionally Python-standard-library only and idempotent.

Default dependencies:
  * Encore-Lite @ pinned commit (local reference cache supported)
  * TrollStore @ pinned commit (local reference cache supported)
  * ldid @ pinned v2.1.5 commit (minimal ad-hoc signing build)

zsign is optional because the default build uses CoreKit's built-in signer
and/or the bundled ldid. Pass --with-zsign to also fetch it.

The resolved commit, archive SHA-256 and a working-tree SHA-256 are written
back to Vendor/UPSTREAM-PINS.json.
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
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, Iterable, Optional, Tuple

MARKER = ".whalecompat-fetch.json"
IGNORE_DIRS = {".git", "__pycache__", "node_modules", ".venv", "venv"}


def log(message: str) -> None:
    print(f"[fetch-deps] {message}", flush=True)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def tree_sha256(root: Path) -> str:
    """Hash relative file paths and contents, excluding VCS/metadata."""
    h = hashlib.sha256()
    files = []
    for path in root.rglob("*"):
        if not path.is_file() or path.is_symlink():
            continue
        rel_parts = path.relative_to(root).parts
        if any(part in IGNORE_DIRS or part == MARKER for part in rel_parts):
            continue
        files.append(path)
    for path in sorted(files, key=lambda p: str(p.relative_to(root))):
        rel = path.relative_to(root).as_posix()
        h.update(rel.encode("utf-8"))
        h.update(b"\0")
        h.update(path.read_bytes())
        h.update(b"\0")
    return h.hexdigest()


def run_git(args: Iterable[str], cwd: Path) -> str:
    result = subprocess.run(
        ["git", *args], cwd=str(cwd), check=False, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or f"git {' '.join(args)} failed")
    return result.stdout.strip()


def git_commit(dir_path: Path) -> Optional[str]:
    if not (dir_path / ".git").exists():
        return None
    try:
        return run_git(["rev-parse", "HEAD"], dir_path)
    except Exception:
        return None


def copy_local_git_archive(source: Path, destination: Path) -> str:
    """Extract tracked files via git archive, excluding .git."""
    destination.mkdir(parents=True, exist_ok=True)
    archive = subprocess.run(
        ["git", "archive", "--format=tar", "HEAD"],
        cwd=str(source), check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    with tarfile.open(fileobj=__import__("io").BytesIO(archive.stdout), mode="r:") as tf:
        tf.extractall(destination)
    return run_git(["rev-parse", "HEAD"], source)


def copy_local_worktree(source: Path, destination: Path) -> None:
    def ignore(_dir: str, names: list[str]) -> set[str]:
        return {n for n in names if n in IGNORE_DIRS or n == MARKER}

    if destination.exists():
        shutil.rmtree(destination)
    shutil.copytree(source, destination, ignore=ignore)


def download_tarball(url: str, target: Path) -> Tuple[str, Path]:
    target.parent.mkdir(parents=True, exist_ok=True)
    request = urllib.request.Request(url, headers={"User-Agent": "WhaleCompat-fetch-deps/1.0"})
    with urllib.request.urlopen(request, timeout=120) as response:
        data = response.read()
    target.write_bytes(data)
    return hashlib.sha256(data).hexdigest(), target


def extract_tarball(archive: Path, destination: Path) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="wc-extract-", dir=destination.parent) as tmp_name:
        tmp_dir = Path(tmp_name)
        with tarfile.open(archive, "r:gz") as tf:
            members = tf.getmembers()
            if not members:
                raise RuntimeError(f"empty tarball: {archive}")
            # Prevent path traversal.
            for member in members:
                target = (tmp_dir / member.name).resolve()
                if not str(target).startswith(str(tmp_dir.resolve())):
                    raise RuntimeError(f"unsafe path in tarball: {member.name}")
            try:
                tf.extractall(tmp_dir, filter="data")
            except TypeError:
                # Python < 3.12 has no extraction filter argument.
                tf.extractall(tmp_dir)

        roots = [p for p in tmp_dir.iterdir() if p.is_dir()]
        if len(roots) != 1:
            raise RuntimeError(
                f"tarball must contain exactly one top-level directory, got {roots}: {archive}"
            )
        extracted = roots[0]
        if destination.exists():
            shutil.rmtree(destination)
        shutil.move(str(extracted), str(destination))


def write_marker(destination: Path, info: Dict[str, Any]) -> None:
    destination.mkdir(parents=True, exist_ok=True)
    payload = dict(info)
    payload["fetchedAt"] = datetime.now(timezone.utc).isoformat()
    (destination / MARKER).write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def read_marker(destination: Path) -> Optional[Dict[str, Any]]:
    path = destination / MARKER
    if not path.exists():
        return None
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return None


def fetch_one(
    name: str,
    spec: Dict[str, Any],
    vendor: Path,
    local_cache: Optional[Path],
    offline: bool,
    force: bool,
    strict: bool,
) -> Dict[str, Any]:
    destination = vendor / name
    expected = spec["resolvedCommit"]
    result: Dict[str, Any] = {
        "name": name,
        "destination": str(destination),
        "resolvedCommit": expected,
        "archiveSha256": spec.get("archiveSha256"),
        "treeSha256": spec.get("treeSha256"),
        "source": None,
        "warnings": [],
    }

    marker = read_marker(destination)
    if not force and destination.exists() and any(destination.iterdir()) and marker:
        actual_commit = git_commit(destination) or marker.get("resolvedCommit")
        if actual_commit == expected or not expected:
            result["source"] = "cached"
            result["resolvedCommit"] = actual_commit
            result["treeSha256"] = marker.get("treeSha256") or tree_sha256(destination)
            log(f"{name}: already present at {actual_commit[:12]}")
            return result
        result["warnings"].append(
            f"cached commit {actual_commit[:12]} differs from pinned {expected[:12]}; refetching"
        )

    local_source = None
    if local_cache:
        candidate = local_cache / spec.get("localCacheName", name)
        if candidate.exists():
            local_source = candidate

    if local_source:
        log(f"{name}: copying from local cache {local_source}")
        actual_commit = git_commit(local_source)
        if (local_source / ".git").exists():
            actual_commit = copy_local_git_archive(local_source, destination)
        else:
            copy_local_worktree(local_source, destination)
        result["source"] = "local-cache"
        result["resolvedCommit"] = actual_commit or expected
        result["treeSha256"] = tree_sha256(destination)
        if expected and actual_commit and actual_commit != expected:
            msg = f"{name}: local cache commit {actual_commit} != pin {expected}"
            result["warnings"].append(msg)
            if strict:
                raise RuntimeError(msg)
        write_marker(destination, result)
        return result

    if offline:
        raise RuntimeError(
            f"{name}: offline mode and no local cache/source at {destination}; "
            "pass --local-cache DIR or remove --offline"
        )

    owner = spec["owner"]
    repo = spec["name"]
    url = f"https://codeload.github.com/{owner}/{repo}/tar.gz/{expected}"
    log(f"{name}: downloading {url}")
    with tempfile.TemporaryDirectory(prefix="wc-fetch-") as td:
        archive = Path(td) / f"{name}.tar.gz"
        archive_sha, _ = download_tarball(url, archive)
        extract_tarball(archive, destination)
    result["source"] = "github-tarball"
    result["archiveSha256"] = archive_sha
    result["treeSha256"] = tree_sha256(destination)
    write_marker(destination, result)
    log(f"{name}: ready, archive sha256={archive_sha[:16]}…")
    return result


def update_pins(pins_path: Path, updates: Dict[str, Dict[str, Any]]) -> None:
    data = json.loads(pins_path.read_text(encoding="utf-8"))
    for name, result in updates.items():
        dep = data["dependencies"].setdefault(name, {})
        dep["resolvedCommit"] = result.get("resolvedCommit") or dep.get("resolvedCommit")
        dep["archiveSha256"] = result.get("archiveSha256")
        dep["treeSha256"] = result.get("treeSha256")
        dep["lastFetchSource"] = result.get("source")
        dep["lastFetchAt"] = datetime.now(timezone.utc).isoformat()
        if result.get("warnings"):
            dep["lastWarnings"] = result["warnings"]
    pins_path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def parse_args(argv: Optional[list[str]] = None) -> argparse.Namespace:
    root = Path(__file__).resolve().parent.parent
    p = argparse.ArgumentParser(description="Fetch pinned WhaleCompat dependencies")
    p.add_argument("--root", type=Path, default=root)
    p.add_argument("--pins", type=Path, default=None)
    p.add_argument("--vendor", type=Path, default=None)
    p.add_argument("--local-cache", type=Path, default=None,
                   help="Directory containing Encore-Lite/, TrollStore/ and optionally ldid/")
    p.add_argument("--offline", action="store_true", help="Do not use network")
    p.add_argument("--force", action="store_true", help="Refetch even if marker exists")
    p.add_argument("--strict", action="store_true", help="Fail on commit mismatch")
    p.add_argument("--with-zsign", action="store_true", help="Also fetch optional zsign")
    p.add_argument("--no-zsign", action="store_true", help="Do not fetch zsign (default)")
    p.add_argument("--json", action="store_true", help="Print machine-readable JSON")
    return p.parse_args(argv)


def main(argv: Optional[list[str]] = None) -> int:
    args = parse_args(argv)
    root: Path = args.root.resolve()
    pins_path = (args.pins or (root / "Vendor" / "UPSTREAM-PINS.json")).resolve()
    vendor = (args.vendor or (root / "Vendor")).resolve()
    if not pins_path.exists():
        raise FileNotFoundError(f"missing pins file: {pins_path}")
    vendor.mkdir(parents=True, exist_ok=True)

    pins = json.loads(pins_path.read_text(encoding="utf-8"))
    deps = pins.get("dependencies", {})
    requested = ["Encore-Lite", "TrollStore", "ldid"]
    if args.with_zsign and not args.no_zsign:
        requested.append("zsign")

    updates: Dict[str, Dict[str, Any]] = {}
    errors = []
    for name in requested:
        spec = deps.get(name)
        if not spec:
            errors.append(f"missing dependency spec: {name}")
            continue
        try:
            updates[name] = fetch_one(
                name, spec, vendor, args.local_cache.resolve() if args.local_cache else None,
                args.offline, args.force, args.strict,
            )
        except Exception as exc:  # noqa: BLE001 - CLI boundary
            errors.append(f"{name}: {exc}")
            log(f"ERROR: {exc}")

    update_pins(pins_path, updates)
    if args.json:
        print(json.dumps({"ok": not errors, "updates": updates, "errors": errors},
                         indent=2, ensure_ascii=False))
    if errors:
        print("[fetch-deps] failed: " + "; ".join(errors), file=sys.stderr)
        return 1
    log("all requested dependencies are ready")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
