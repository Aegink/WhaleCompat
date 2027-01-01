#!/usr/bin/env python3
"""fetch_engine_pack.py - fetch/import the Encore-Lite engine resources.

Downloads the official Debian package for the pinned Encore-Lite version
(default 0.6.10, arch iphoneos-arm64), verifies SHA-256/Size from the Debian
Packages index, extracts ONLY the data.tar.* member (maintainer scripts are
never executed) and lays out the Engine Pack directory the patched
patch-helper expects:

    <out>/manifest.json
    <out>/data/{catalog.tsv,forced.txt,split-overlays.txt,...}
    <out>/libraries/{EncoreApps16.dylib,libswift_*.dylib,ImagePlayground,...}
    <out>/17.0/data + 17.0/libraries
    <out>/17.1/... 17.2/... 17.3/...
    <out>/licenses/...

The mapping is derived from the actual rootless package layout produced by
upstream tweak/build.py and tweak/ios16/parts.py, tweak/ios17/parts.py:

  iOS 16 flat resources:
    var/jb/usr/share/encore-lite/<file>            -> data/<file>
    var/jb/usr/lib/encore-lite/<file>              -> libraries/<file>
    Library/MobileSubstrate/DynamicLibraries/EncoreUIKit16.dylib
                                                  -> libraries/EncoreUIKit16.dylib
  iOS 17 per-minor resources:
    var/jb/usr/share/encore-lite/17.x/<file>      -> 17.x/data/<file>
    var/jb/usr/lib/encore-lite/17.x/<file>        -> 17.x/libraries/<file>
  licenses:
    var/jb/usr/share/doc/encore-lite/<...>         -> licenses/<...>

Usage:
  python3 fetch_engine_pack.py --out EnginePack
  python3 fetch_engine_pack.py --deb-file enc.deb --packages-file Packages --out EnginePack
  python3 fetch_engine_pack.py --version 0.6.9 --out EnginePack069
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

DEFAULT_VERSION = "0.6.10"
DEFAULT_ARCH = "iphoneos-arm64"
DEFAULT_PACKAGE = "dev.px86.encore-lite"
DEFAULT_PACKAGES_URL = "https://repo.px86.dev/Packages"
DEFAULT_REPO_BASE = "https://repo.px86.dev/"
UPSTREAM_COMMIT = "21b9b75374254f456eb44e32f0ff9b6282a5fef8"
HELPER_API_MIN = 1
HELPER_API_MAX = 1

VERSION_DIR_RE = re.compile(r"^\d+\.\d+$")


class FetchError(RuntimeError):
    def __init__(self, message: str, code: int = 1):
        super().__init__(message)
        self.code = code


# ---------------------------------------------------------------------------
# Debian Packages index
# ---------------------------------------------------------------------------

def parse_packages(text: str) -> list[dict[str, str]]:
    """Parse a Debian Packages file into stanzas.

    Continuation lines (starting with whitespace) are folded into the
    preceding field.  The index is NOT treated as ordered-by-version; callers
    select by exact Package/Version/Architecture.
    """
    stanzas: list[dict[str, str]] = []
    current: dict[str, str] = {}
    last_key = None
    for raw in text.splitlines():
        if not raw.strip():
            if current:
                stanzas.append(current)
                current = {}
                last_key = None
            continue
        if raw[0] in " \t":
            if last_key is not None:
                current[last_key] += "\n" + raw.strip()
            continue
        if ":" not in raw:
            continue
        key, value = raw.split(":", 1)
        key = key.strip().lower()
        value = value.strip()
        current[key] = value
        last_key = key
    if current:
        stanzas.append(current)
    return stanzas


def select_stanza(stanzas: list[dict[str, str]], package: str,
                  version: str, arch: str) -> dict[str, str]:
    exact = [
        s for s in stanzas
        if s.get("package") == package
        and s.get("version") == version
        and s.get("architecture") == arch
    ]
    if len(exact) == 1:
        return exact[0]
    if len(exact) > 1:
        # Prefer the first; duplicates of the same version/arch should not
        # happen, but never silently take "the last" as newest.
        return exact[0]

    available = sorted({
        (s.get("version", "?"), s.get("architecture", "?"), s.get("filename", "?"))
        for s in stanzas if s.get("package") == package
    })
    lines = [f"no exact match for {package} {version} {arch}."]
    if available:
        lines.append("available versions (version, arch, filename):")
        for v, a, f in available:
            lines.append(f"  {v}  {a}  {f}")
    else:
        lines.append(f"no stanzas for package {package!r} at all.")
    raise FetchError("\n".join(lines), code=3)


# ---------------------------------------------------------------------------
# Download with resume + verification
# ---------------------------------------------------------------------------

def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def download_resume(url: str, dest: Path) -> None:
    """Download to dest.part with Range resume; restart if server ignores it."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_suffix(dest.suffix + ".part")
    pos = part.stat().st_size if part.exists() else 0
    headers = {"User-Agent": "WhaleCompat-fetch-engine-pack/1"}
    if pos:
        headers["Range"] = f"bytes={pos}-"
    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            status = getattr(resp, "status", 200)
            if status == 206 and pos:
                mode = "ab"
            else:
                mode = "wb"
                pos = 0
            with part.open(mode) as out:
                while True:
                    chunk = resp.read(1 << 20)
                    if not chunk:
                        break
                    out.write(chunk)
    except urllib.error.HTTPError as e:
        raise FetchError(f"download failed: {url}: HTTP {e.code}", code=2) from e
    except urllib.error.URLError as e:
        raise FetchError(f"download failed: {url}: {e.reason}", code=2) from e
    os.replace(part, dest)


def verify_deb(path: Path, expected_sha: str | None, expected_size: int | None,
               *, downloaded: bool) -> str:
    actual = sha256_file(path)
    if expected_sha and actual.lower() != expected_sha.lower():
        if downloaded:
            try:
                path.unlink()
            except OSError:
                pass
        raise FetchError(
            f"SHA-256 mismatch for {path.name}:\n  expected {expected_sha}\n"
            f"  actual   {actual}\n"
            + ("downloaded file removed." if downloaded else
               "local --deb-file was NOT deleted; please verify the file."),
            code=4,
        )
    if expected_size is not None and path.stat().st_size != expected_size:
        if downloaded:
            try:
                path.unlink()
            except OSError:
                pass
        raise FetchError(
            f"size mismatch for {path.name}: expected {expected_size}, "
            f"actual {path.stat().st_size}", code=4,
        )
    return actual


# ---------------------------------------------------------------------------
# ar + tar extraction (data.tar.* only)
# ---------------------------------------------------------------------------

def parse_ar_members(deb_path: Path) -> dict[str, bytes]:
    data = deb_path.read_bytes()
    if data[:8] != b"!<arch>\n":
        raise FetchError("not a valid ar/deb: missing !<arch> magic", code=5)
    members: dict[str, bytes] = {}
    long_names = b""
    pos = 8
    while pos + 60 <= len(data):
        header = data[pos:pos + 60]
        raw_name = header[0:16].decode("ascii", "replace").strip()
        try:
            size = int(header[48:58].decode("ascii").strip())
        except ValueError:
            raise FetchError("corrupt ar header size", code=5)
        payload_start = pos + 60
        payload = data[payload_start:payload_start + size]
        if len(payload) < size:
            raise FetchError("truncated ar member", code=5)
        if raw_name == "//":
            long_names = payload
        elif raw_name.startswith("#1/"):
            # BSD long name: first 4 bytes are the name length.
            nlen = int(raw_name[3:])
            name = payload[:nlen].split(b"\x00", 1)[0].decode("utf-8", "replace")
            members[name] = payload[nlen:]
        else:
            name = raw_name
            if name.endswith("/"):
                name = name[:-1]
            if name.startswith("/") and name[1:].isdigit():
                # GNU long name reference: "/<offset>/"
                off = int(name[1:].rstrip("/"))
                end = long_names.find(b"/\n", off)
                if end == -1:
                    end = len(long_names)
                name = long_names[off:end].decode("utf-8", "replace")
            members[name] = payload
        pos = payload_start + size + (size & 1)  # 2-byte alignment + newline
    return members


def _decompress_zstd(raw: bytes) -> bytes:
    """Decompress a single-frame .zst payload.

    Prefer the ``zstandard`` Python module, then the ``zstd`` CLI, then a
    streaming ctypes binding to libzstd.  Raise FetchError if none works.
    """
    try:
        import zstandard  # type: ignore

        dctx = zstandard.ZstdDecompressor()
        return dctx.decompress(raw)
    except ImportError:
        pass

    zstd = shutil.which("zstd")
    if zstd:
        proc = subprocess.run(
            [zstd, "-d", "-c"], input=raw, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        if proc.returncode == 0:
            return proc.stdout
        raise FetchError(
            "zstd decompression failed: " + proc.stderr.decode(errors="replace"),
            code=5,
        )

    try:
        import ctypes
        import ctypes.util

        libname = ctypes.util.find_library("zstd") or "libzstd.so.1"
        lib = ctypes.CDLL(libname)

        class InBuffer(ctypes.Structure):
            _fields_ = [("src", ctypes.c_void_p), ("size", ctypes.c_size_t),
                        ("pos", ctypes.c_size_t)]

        class OutBuffer(ctypes.Structure):
            _fields_ = [("dst", ctypes.c_void_p), ("size", ctypes.c_size_t),
                        ("pos", ctypes.c_size_t)]

        lib.ZSTD_createDStream.restype = ctypes.c_void_p
        lib.ZSTD_initDStream.argtypes = [ctypes.c_void_p]
        lib.ZSTD_initDStream.restype = ctypes.c_size_t
        lib.ZSTD_decompressStream.argtypes = [
            ctypes.c_void_p, ctypes.POINTER(OutBuffer), ctypes.POINTER(InBuffer)]
        lib.ZSTD_decompressStream.restype = ctypes.c_size_t
        lib.ZSTD_isError.argtypes = [ctypes.c_size_t]
        lib.ZSTD_isError.restype = ctypes.c_uint
        lib.ZSTD_freeDStream.argtypes = [ctypes.c_void_p]

        ds = lib.ZSTD_createDStream()
        if not ds:
            raise OSError("ZSTD_createDStream returned NULL")
        try:
            lib.ZSTD_initDStream(ds)
            src_buf = ctypes.create_string_buffer(raw)
            inp = InBuffer()
            inp.src = ctypes.cast(src_buf, ctypes.c_void_p).value
            inp.size = len(raw)
            inp.pos = 0
            out = bytearray()
            chunk = 1 << 20
            while inp.pos < inp.size:
                dst_buf = ctypes.create_string_buffer(chunk)
                ob = OutBuffer()
                ob.dst = ctypes.cast(dst_buf, ctypes.c_void_p).value
                ob.size = chunk
                ob.pos = 0
                ret = lib.ZSTD_decompressStream(ds, ctypes.byref(ob),
                                               ctypes.byref(inp))
                if lib.ZSTD_isError(ret):
                    raise FetchError(
                        f"libzstd decompress error code {ret}", code=5)
                out.extend(dst_buf.raw[:ob.pos])
                if ret == 0 and ob.pos == 0:
                    break
            return bytes(out)
        finally:
            lib.ZSTD_freeDStream(ds)
    except (OSError, FetchError):
        raise
    except Exception as e:  # pragma: no cover - defensive
        raise FetchError(
            f"zstd unavailable (no zstandard module, zstd CLI or libzstd): {e}",
            code=5,
        ) from e


def extract_data_tar(deb_path: Path, work: Path) -> Path:
    members = parse_ar_members(deb_path)
    data_name = next((n for n in members if n.startswith("data.tar.")), None)
    if not data_name:
        raise FetchError("deb has no data.tar.* member", code=5)
    raw_path = work / data_name.replace("/", "_")
    raw_path.write_bytes(members[data_name])

    if data_name.endswith(".zst"):
        tar_path = work / "data.tar"
        tar_path.write_bytes(_decompress_zstd(raw_path.read_bytes()))
        archive = tar_path
    else:
        archive = raw_path  # tarfile auto-detects gz/xz/bz2

    root = work / "root"
    root.mkdir()
    with tarfile.open(archive, "r:*") as tf:
        for m in tf.getmembers():
            # Never extract absolute / traversal paths.
            norm = m.name.lstrip("./")
            if norm.startswith("/") or ".." in Path(norm).parts:
                raise FetchError(f"unsafe path in data.tar: {m.name}", code=5)
            target = root / norm
            if m.isdir():
                target.mkdir(parents=True, exist_ok=True)
            elif m.issym() or m.islnk():
                target.parent.mkdir(parents=True, exist_ok=True)
                if target.exists() or target.is_symlink():
                    target.unlink()
                if m.issym():
                    os.symlink(m.linkname, target)
                else:
                    src = root / m.linkname
                    if not src.exists():
                        raise FetchError(
                            f"hardlink target missing in deb: {m.name} -> {m.linkname}",
                            code=5,
                        )
                    shutil.copyfile(src, target)
            elif m.isfile():
                target.parent.mkdir(parents=True, exist_ok=True)
                src = tf.extractfile(m)
                if src is None:
                    continue
                with src, target.open("wb") as out:
                    shutil.copyfileobj(src, out)
                if m.mode & 0o111:
                    target.chmod(0o755)
                else:
                    target.chmod(0o644)
    return root


# ---------------------------------------------------------------------------
# Deb path -> Engine Pack layout
# ---------------------------------------------------------------------------

def strip_jailbreak_prefix(rel: str) -> str:
    rel = rel.lstrip("./")
    for prefix in ("var/jb/", "/var/jb/"):
        if rel.startswith(prefix):
            rel = rel[len(prefix):]
    return rel


def map_member(deb_rel: str) -> str | None:
    """Return the Engine Pack relative path, or None to ignore."""
    rel = strip_jailbreak_prefix(deb_rel)

    if rel.startswith("usr/share/doc/encore-lite/"):
        rest = rel[len("usr/share/doc/encore-lite/"):]
        return f"licenses/{rest}" if rest else None

    if rel.startswith("usr/share/encore-lite/"):
        rest = rel[len("usr/share/encore-lite/"):]
        parts = rest.split("/")
        if parts and VERSION_DIR_RE.match(parts[0]):
            ver, tail = parts[0], "/".join(parts[1:])
            return f"{ver}/data/{tail}" if tail else None
        return f"data/{rest}" if rest else None

    if rel.startswith("usr/lib/encore-lite/"):
        rest = rel[len("usr/lib/encore-lite/"):]
        parts = rest.split("/")
        if parts and VERSION_DIR_RE.match(parts[0]):
            ver, tail = parts[0], "/".join(parts[1:])
            return f"{ver}/libraries/{tail}" if tail else None
        return f"libraries/{rest}" if rest else None

    # UIKit helper lives in the tweak's MobileSubstrate directory, not under
    # usr/lib/encore-lite.  Upstream main.mm reads libraries/EncoreUIKit16.dylib.
    if rel.endswith("EncoreUIKit16.dylib") and "/DynamicLibraries/" in rel:
        return "libraries/EncoreUIKit16.dylib"

    return None


def materialize_and_copy(root: Path, out: Path) -> dict[str, str]:
    """Walk extracted root, copy every mapped file as a REAL regular file.

    Symlinks (including symlinks to directories) are followed and
    materialized so the packaged resources contain no dangling links inside
    an iOS app bundle.  ``os.walk(followlinks=True)`` descends into linked
    directories, unlike ``Path.rglob``.
    """
    files: dict[str, str] = {}
    for dirpath, _dirnames, filenames in os.walk(root, followlinks=True):
        for name in sorted(filenames):
            src = Path(dirpath) / name
            deb_rel = src.relative_to(root).as_posix()
            target_rel = map_member(deb_rel)
            if target_rel is None:
                continue
            # copyfile follows symlinks and fails on a dangling link, which we
            # surface instead of shipping a broken resource.
            if src.is_symlink() and not src.exists():
                raise FetchError(
                    f"dangling symlink in deb: {deb_rel} -> {os.readlink(src)}",
                    code=5,
                )
            dst = out / target_rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, dst)
            mode = src.stat().st_mode
            dst.chmod(0o755 if (mode & 0o111) or target_rel.endswith(".dylib")
                      else 0o644)
            files[target_rel] = sha256_file(dst)
    return files


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def resolve_filename(repo_base: str, filename: str) -> str:
    if filename.startswith(("http://", "https://")):
        return filename
    base = repo_base if repo_base.endswith("/") else repo_base + "/"
    if filename.startswith("/"):
        parts = urllib.parse.urlsplit(base)
        return f"{parts.scheme}://{parts.netloc}{filename}"
    return urllib.parse.urljoin(base, filename)


def build_pack(args: argparse.Namespace) -> Path:
    out = Path(args.out).resolve()
    if out.exists() and any(out.iterdir()) and not args.force:
        raise FetchError(
            f"output directory not empty: {out} (pass --force to overwrite)",
            code=2,
        )
    out.mkdir(parents=True, exist_ok=True)

    packages_text: str | None = None
    if args.packages_file:
        packages_text = Path(args.packages_file).read_text(encoding="utf-8")
    elif not args.deb_file:
        try:
            with urllib.request.urlopen(args.packages_url, timeout=60) as r:
                packages_text = r.read().decode("utf-8", "replace")
        except urllib.error.URLError as e:
            raise FetchError(f"cannot fetch Packages index: {e}", code=2) from e

    stanza: dict[str, str] | None = None
    if packages_text is not None:
        stanzas = parse_packages(packages_text)
        stanza = select_stanza(stanzas, args.package, args.version, args.arch)

    deb_path: Path
    downloaded = False
    if args.deb_file:
        deb_path = Path(args.deb_file).resolve()
        if not deb_path.is_file():
            raise FetchError(f"--deb-file not found: {deb_path}", code=2)
    else:
        if stanza is None:
            raise FetchError(
                "no Packages index and no --deb-file; cannot locate the deb",
                code=2,
            )
        url = resolve_filename(args.repo_base, stanza["filename"])
        deb_path = out / Path(stanza["filename"]).name
        print(f"downloading {url}")
        download_resume(url, deb_path)
        downloaded = True

    expected_sha = (stanza or {}).get("sha256")
    expected_size = None
    if (stanza or {}).get("size"):
        try:
            expected_size = int(stanza["size"])
        except ValueError:
            expected_size = None
    deb_sha = verify_deb(deb_path, expected_sha, expected_size,
                         downloaded=downloaded)
    print(f"deb SHA-256: {deb_sha}")

    with tempfile.TemporaryDirectory(prefix="encore-pack-") as td:
        work = Path(td)
        root = extract_data_tar(deb_path, work)
        files = materialize_and_copy(root, out)

    if not files:
        raise FetchError("no resource files were mapped from data.tar", code=5)

    # Required core resources (the patcher refuses to run without these).
    required = [
        "libraries/EncoreApps16.dylib",
        "data/catalog.tsv",
        "data/forced.txt",
        "data/split-overlays.txt",
    ]
    missing = [r for r in required if r not in files]
    if missing:
        raise FetchError(
            "mapped pack is missing required files: " + ", ".join(missing),
            code=5,
        )

    manifest = {
        "schemaVersion": 1,
        "engineId": f"encore-{args.version}",
        "version": args.version,
        "upstreamCommit": UPSTREAM_COMMIT,
        "debVersion": args.version,
        "debSHA256": deb_sha,
        "arch": args.arch,
        "helperApiMin": HELPER_API_MIN,
        "helperApiMax": HELPER_API_MAX,
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "source": {
            "packagesUrl": args.packages_url if not args.deb_file else None,
            "repoBase": args.repo_base,
            "debFile": str(deb_path),
            "downloaded": downloaded,
            "filename": (stanza or {}).get("filename"),
        },
        "files": dict(sorted(files.items())),
    }
    manifest_path = out / "manifest.json"
    tmp_manifest = manifest_path.with_suffix(".json.tmp")
    tmp_manifest.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    os.replace(tmp_manifest, manifest_path)

    print(f"Engine Pack written to {out} ({len(files)} files)")
    return out


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--version", default=DEFAULT_VERSION)
    ap.add_argument("--arch", default=DEFAULT_ARCH)
    ap.add_argument("--package", default=DEFAULT_PACKAGE)
    ap.add_argument("--packages-url", default=DEFAULT_PACKAGES_URL)
    ap.add_argument("--packages-file", help="local Debian Packages index")
    ap.add_argument("--repo-base", default=DEFAULT_REPO_BASE)
    ap.add_argument("--deb-file", help="import a local deb instead of downloading")
    ap.add_argument("--out", required=True)
    ap.add_argument("--force", action="store_true")
    args = ap.parse_args(argv)

    try:
        build_pack(args)
    except FetchError as e:
        print(f"error: {e}", file=sys.stderr)
        return e.code
    except (OSError, tarfile.TarError, ValueError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 5
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
