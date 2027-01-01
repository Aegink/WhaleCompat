#!/usr/bin/env python3
"""Minimal Mach-O inspection helpers used by packaging and verification.

The parser intentionally reads only load commands needed to verify that a
bundled binary has an iOS deployment target no newer than the shell's
deployment target. It does not modify binaries.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass
from pathlib import Path
from typing import List, Optional, Tuple

MH_MAGIC = 0xFEEDFACE
MH_CIGAM = 0xCEFAEDFE
MH_MAGIC_64 = 0xFEEDFACF
MH_CIGAM_64 = 0xCFFAEDFE
FAT_MAGIC = 0xCAFEBABE
FAT_CIGAM = 0xBEBAFECA

LC_VERSION_MIN_IPHONEOS = 0x25
LC_BUILD_VERSION = 0x32
CPU_TYPE_ARM64 = 0x0100000C
CPU_TYPE_ARM64E = CPU_TYPE_ARM64 | 0x80000000


@dataclass
class MachOInfo:
    path: str
    is_fat: bool
    archs: List[str]
    min_os: Optional[str]
    sdk: Optional[str]
    platform: Optional[int]
    slices: List["MachOSlice"]


@dataclass
class MachOSlice:
    arch: str
    min_os: Optional[str]
    sdk: Optional[str]
    platform: Optional[int]
    offset: int = 0
    size: int = 0


def _u32(data: bytes, offset: int, endian: str) -> int:
    return struct.unpack_from(endian + "I", data, offset)[0]


def _packed_version(value: int) -> str:
    major = (value >> 16) & 0xFFFF
    minor = (value >> 8) & 0xFF
    patch = value & 0xFF
    return f"{major}.{minor}.{patch}"


def _parse_thin(data: bytes, offset: int = 0, arch: str = "unknown") -> MachOSlice:
    magic = _u32(data, offset, ">")
    if magic in (MH_MAGIC, MH_MAGIC_64):
        endian = "<" if magic == MH_MAGIC else ">"
        is64 = magic == MH_MAGIC_64
    elif magic in (MH_CIGAM, MH_CIGAM_64):
        endian = "<"
        is64 = magic == MH_CIGAM_64
    else:
        raise ValueError("not a Mach-O file")

    cputype = _u32(data, offset + 4, endian)
    if cputype == CPU_TYPE_ARM64:
        arch = "arm64e" if _u32(data, offset + 8, endian) & 0x80000000 else "arm64"
    elif cputype == 12:
        arch = "arm"

    ncmds = _u32(data, offset + 16, endian)
    sizeofcmds = _u32(data, offset + 20, endian)
    cursor = offset + (32 if is64 else 28)
    end = cursor + sizeofcmds
    min_os = None
    sdk = None
    platform = None

    while cursor + 8 <= end:
        cmd = _u32(data, cursor, endian)
        cmdsize = _u32(data, cursor + 4, endian)
        if cmdsize < 8 or cursor + cmdsize > len(data):
            break
        if cmd == LC_VERSION_MIN_IPHONEOS and cmdsize >= 16:
            min_os = _packed_version(_u32(data, cursor + 8, endian))
            sdk = _packed_version(_u32(data, cursor + 12, endian))
        elif cmd == LC_BUILD_VERSION and cmdsize >= 24:
            platform = _u32(data, cursor + 8, endian)
            min_os = _packed_version(_u32(data, cursor + 12, endian))
            sdk = _packed_version(_u32(data, cursor + 16, endian))
        cursor += cmdsize

    return MachOSlice(arch=arch, min_os=min_os, sdk=sdk, platform=platform, offset=offset)


def read_macho(path: str | Path) -> MachOInfo:
    path = Path(path)
    data = path.read_bytes()
    if len(data) < 4:
        raise ValueError(f"file too small: {path}")
    magic_be = struct.unpack(">I", data[:4])[0]
    magic_le = struct.unpack("<I", data[:4])[0]
    if magic_be in (FAT_MAGIC, FAT_CIGAM) or magic_le in (FAT_MAGIC, FAT_CIGAM):
        endian = ">" if magic_be == FAT_MAGIC else "<"
        nfat = _u32(data, 4, endian)
        slices: List[MachOSlice] = []
        for i in range(nfat):
            entry = 8 + i * 20
            cputype = _u32(data, entry, endian)
            offset = _u32(data, entry + 8, endian)
            size = _u32(data, entry + 12, endian)
            arch = "arm64e" if cputype == CPU_TYPE_ARM64 and _u32(data, entry + 4, endian) & 0x80000000 else ("arm64" if cputype == CPU_TYPE_ARM64 else f"cpu-{cputype:x}")
            slice_info = _parse_thin(data, offset, arch)
            slice_info.size = size
            slices.append(slice_info)
        min_versions = [s.min_os for s in slices if s.min_os]
        return MachOInfo(
            path=str(path), is_fat=True, archs=[s.arch for s in slices],
            min_os=max(min_versions) if min_versions else None,
            sdk=next((s.sdk for s in slices if s.sdk), None),
            platform=next((s.platform for s in slices if s.platform is not None), None),
            slices=slices,
        )

    slice_info = _parse_thin(data)
    return MachOInfo(
        path=str(path), is_fat=False, archs=[slice_info.arch],
        min_os=slice_info.min_os, sdk=slice_info.sdk, platform=slice_info.platform,
        slices=[slice_info],
    )


def is_macho(path: str | Path) -> bool:
    try:
        read_macho(path)
        return True
    except Exception:
        return False


def version_tuple(value: Optional[str]) -> Tuple[int, ...]:
    if not value:
        return (0, 0, 0)
    parts = []
    for piece in value.split("."):
        digits = "".join(ch for ch in piece if ch.isdigit())
        parts.append(int(digits) if digits else 0)
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts[:3])


def assert_min_os(path: str | Path, maximum: str = "15.0") -> None:
    info = read_macho(path)
    if not info.min_os:
        raise RuntimeError(f"could not determine minOS for {path}")
    if version_tuple(info.min_os) > version_tuple(maximum):
        raise RuntimeError(
            f"{path}: minOS {info.min_os} is newer than required {maximum}; "
            f"archs={info.archs}, sdk={info.sdk}"
        )


if __name__ == "__main__":
    import argparse
    p = argparse.ArgumentParser(description="Print Mach-O deployment target")
    p.add_argument("paths", nargs="+")
    args = p.parse_args()
    for item in args.paths:
        print(read_macho(item))
