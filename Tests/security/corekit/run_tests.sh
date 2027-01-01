#!/usr/bin/env bash
# CoreKit local security hardening tests.
#
# Builds the security test binary against the real CoreKit sources, generates
# malicious ZIP/tar fixtures (path traversal, NUL names, symlink pivots,
# setuid modes, hardlinks, oversized size fields, a decompression bomb) and a
# cross-compiled arm64 Mach-O, then runs the C++ assertions.
#
# All build artifacts and temp extraction roots live under /tmp/wc-sec-corekit.
# The repository is never modified and no git/network operation is performed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Tests/security/corekit -> Tests/security -> Tests -> repo root
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
WORK="${WC_SEC_WORK_DIR:-$(mktemp -d /tmp/wc-sec-corekit.XXXXXX)}"
trap 'rm -rf "${WORK}"' EXIT
FIX="$WORK/fixtures"
mkdir -p "$FIX" "$WORK/run"

CXX="${CXX:-c++}"
if ! command -v "$CXX" >/dev/null 2>&1; then CXX=g++; fi
LLVM_BIN="${LLVM17_BIN:-/home/user/toolchains/llvm17/bin}"

echo "== toolchain =="
"$CXX" --version | head -1

# ---------------------------------------------------------------------------
# Cross-compile a minimal arm64 Mach-O (no libc calls; no SDK headers needed).
# ---------------------------------------------------------------------------
MACHO="$WORK/Example"
if [[ "$(uname -s)" == "Darwin" ]]; then
  printf 'int main(void){return 0;}\n' > "$WORK/hello.c"
  xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=15.0 -fPIC -c "$WORK/hello.c" -o "$WORK/hello.o"
  xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=15.0 "$WORK/hello.o" -o "$MACHO"
else
  printf 'int main(void){return 0;}\n' > "$WORK/hello.c"
  if [ -x "$LLVM_BIN/clang" ] && [ -x "$LLVM_BIN/ld.lld" ]; then
    "$LLVM_BIN/clang" -target arm64-apple-ios15.0 -fPIC -c "$WORK/hello.c" -o "$WORK/hello.o"
    "$LLVM_BIN/ld.lld" -flavor darwin -arch arm64 -platform_version ios 15.0 17.0 \
        -e _main "$WORK/hello.o" -o "$MACHO"
  else
    clang --target=arm64-apple-ios15.0 -fPIC -c "$WORK/hello.c" -o "$WORK/hello.o"
    ld.lld -flavor darwin -arch arm64 -platform_version ios 15.0 17.0 \
        -e _main "$WORK/hello.o" -o "$MACHO"
  fi
fi
if [ ! -s "$MACHO" ]; then
  echo "ERROR: failed to produce cross-compiled Mach-O fixture" >&2
  exit 1
fi
echo "Mach-O fixture: $MACHO"

# ---------------------------------------------------------------------------
# Generate raw malicious archives.  A hand-rolled STORE zip writer lets us
# embed exact byte names (NUL, backslashes, drive letters) that high-level
# libraries normalize or reject.
# ---------------------------------------------------------------------------
python3 - "$FIX" <<'PYGEN'
import os, struct, zlib, gzip, tarfile, io, sys
fix = sys.argv[1]
os.makedirs(fix, exist_ok=True)

def crc32(b): return zlib.crc32(b) & 0xffffffff

def write_zip(path, entries):
    # entries: list of (name_bytes, data_bytes, unix_mode, kind)
    # kind: 'file' | 'dir' | 'symlink'
    out = bytearray()
    central = bytearray()
    offset = 0
    for name, data, mode, kind in entries:
        if kind == 'symlink':
            ftype = 0o120000
        elif kind == 'dir':
            ftype = 0o040000
        else:
            ftype = 0o100000
        extattr = (ftype | (mode & 0o7777)) << 16
        crc = crc32(data)
        nlen = len(name)
        lh = struct.pack('\u003cIHHHHHIIIHH', 0x04034b50, 20, 0, 0, 0, 0,
                         crc, len(data), len(data), nlen, 0)
        out += lh + name + data
        ch = struct.pack('\u003cIHHHHHHIIIHHHHHII',
                         0x02014b50, 20, 20, 0, 0, 0, 0,
                         crc, len(data), len(data), nlen, 0, 0, 0, 0,
                         extattr, offset)
        central += ch + name
        offset += len(lh) + nlen + len(data)
    cd_off = len(out)
    cd_size = len(central)
    eocd = struct.pack('\u003cIHHHHIIH', 0x06054b50, 0, 0, len(entries),
                      len(entries), cd_size, cd_off, 0)
    out += central + eocd
    with open(path, 'wb') as f:
        f.write(out)

F = fix
# Path traversal / special names.
write_zip(os.path.join(F,'z_dotdot.zip'),
          [(b'../evil.txt', b'x', 0o644, 'file')])
write_zip(os.path.join(F,'z_abs.zip'),
          [(b'/abs.txt', b'x', 0o644, 'file')])
write_zip(os.path.join(F,'z_payload_dotdot.zip'),
          [(b'Payload/../evil2.txt', b'x', 0o644, 'file')])
write_zip(os.path.join(F,'z_backslash.zip'),
          [(b'a\\..\\evil3', b'x', 0o644, 'file')])
write_zip(os.path.join(F,'z_drive.zip'),
          [(b'C:/evil', b'x', 0o644, 'file')])
write_zip(os.path.join(F,'z_nul.zip'),
          [(b'safe.txt\x00../evil_nul.txt', b'x', 0o644, 'file')])
write_zip(os.path.join(F,'z_dotdot_dot.zip'),
          [(b'././ok/../escape.txt', b'x', 0o644, 'file')])

# Symlink pivot: link points outside, then a file is written through it.
outside = os.path.join(os.path.dirname(F), 'attacker-outside')
os.makedirs(outside, exist_ok=True)
write_zip(os.path.join(F,'z_symlink_pivot.zip'), [
    (b'dir_link', outside.encode(), 0o777, 'symlink'),
    (b'dir_link/pwned.txt', b'pwned', 0o644, 'file'),
])

# Internal relative symlink that stays inside the root.
write_zip(os.path.join(F,'z_symlink_internal.zip'), [
    (b'B/lib.dylib', b'LIB', 0o755, 'file'),
    (b'A/Frameworks/L', b'B/lib.dylib', 0o777, 'symlink'),
])

# Escaping symlinks (absolute + relative traversal).
write_zip(os.path.join(F,'z_symlink_escape.zip'), [
    (b'evil_abs', b'/etc/passwd', 0o777, 'symlink'),
    (b'evil_rel', b'../../outside', 0o777, 'symlink'),
])

# setuid regular executable.
write_zip(os.path.join(F,'z_setuid.zip'), [
    (b'setuid_bin', b'#!/bin/sh\n', 0o4755, 'file'),
])

# Decompression bomb: 20 MiB of zeros compressed to a tiny gzip stream.
with open(os.path.join(F,'bomb.gz'), 'wb') as f:
    f.write(gzip.compress(b'\x00' * (20*1024*1024), compresslevel=9))

# Plugin package with a traversing pluginId.
plugin_json = b'{"pluginId":"../../escaped-plugin","entry":"x.dylib"}'
write_zip(os.path.join(F,'plugin_evil_id.zip'), [
    (b'plugin.json', plugin_json, 0o644, 'file'),
    (b'x.dylib', b'MACH', 0o755, 'file'),
])

# --- TAR fixtures (tarfile) ---
def tar_add(tf, name, data=b'', type=tarfile.REGTYPE, linkname='', mode=0o644):
    ti = tarfile.TarInfo(name)
    ti.size = len(data) if type == tarfile.REGTYPE else 0
    ti.type = type
    ti.linkname = linkname
    ti.mode = mode
    tf.addfile(ti, io.BytesIO(data) if data else None)

# Hardlink pointing outside.
with tarfile.open(os.path.join(F,'t_hardlink.tar'), 'w') as tf:
    tar_add(tf, 'hard', type=tarfile.LNKTYPE, linkname='../../etc/passwd')

# Symlink pivot then file through it.
tar_outside = os.path.join(os.path.dirname(F), 'attacker-tar')
os.makedirs(tar_outside, exist_ok=True)
with tarfile.open(os.path.join(F,'t_symlink_pivot.tar'), 'w') as tf:
    tar_add(tf, 'lnk', type=tarfile.SYMTYPE, linkname=tar_outside)
    tar_add(tf, 'lnk/pwned.txt', b'pwned')

# Normal entries with ./ prefix (deb data.tar style).
with tarfile.open(os.path.join(F,'t_normal.tar'), 'w') as tf:
    tar_add(tf, './usr/lib/libfoo.dylib', b'FOO', mode=0o755)
    tar_add(tf, './usr/share/data.txt', b'data')

# Truncated header claiming an enormous size (overflow / no data).
def raw_big_size(path):
    h = bytearray(512)
    name = b'big'
    h[0:len(name)] = name
    def octal(off, n, val):
        s = (b'%0*o\x00' % (n-1, val))
        h[off:off+n] = s
    octal(100, 8, 0o644)
    octal(124, 12, 0o777777777777)  # huge octal size
    h[156] = ord('0')
    h[257:263] = b'ustar\0'
    with open(path, 'wb') as f:
        f.write(bytes(h))

raw_big_size(os.path.join(F,'t_bigsizefield.tar'))

print("fixtures generated in", fix)
PYGEN

# ---------------------------------------------------------------------------
# Build the security test binary against the real CoreKit sources.
# ---------------------------------------------------------------------------
echo "== build test_security =="
COREKIT="$ROOT/Sources/CoreKit"
if [[ "$(uname -s)" == "Darwin" ]]; then
    HOST_LIBS=(-lz)
else
    HOST_LIBS=(-lz -ldl)
fi
"$CXX" -std=c++17 -O2 -DWC_HOST_TESTS_ENABLED=1 -Wall -Wextra -Wno-unused-parameter -Wno-unused-variable \
    -I"$COREKIT" \
    "$COREKIT"/wc_*.cpp \
    "$SCRIPT_DIR/test_security.cpp" \
    "${HOST_LIBS[@]}" -o "$WORK/test_security"

# ---------------------------------------------------------------------------
# Compile-time enforcement: on an iOS/Apple build the plan bypass fields are
# preprocessed out of wc_ipa.cpp.  Positive control for the host build.
# ---------------------------------------------------------------------------
echo "== compile-time bypass removal check =="
PP="$WORK/wc_ipa_ios.i"
# iOS production build removes the fields EVEN IF WC_HOST_TESTS_ENABLED leaked in
"$CXX" -std=c++17 -E -I"$COREKIT" -DWHALE_IOS_BUILD=1 -DWC_HOST_TESTS_ENABLED=1 \
    "$COREKIT/wc_ipa.cpp" > "$PP"
if grep -q "allowLowDiskReserveForTests" "$PP"; then
  echo "ERROR: disk test bypass survived in WHALE_IOS_BUILD preprocessing" >&2
  exit 1
fi
if grep -q "allowHighRiskExtensionTargets" "$PP"; then
  echo "ERROR: extension debug switch survived in WHALE_IOS_BUILD preprocessing" >&2
  exit 1
fi
echo "iOS preprocessing removes both test-only plan switches even with host flag present"

PPH="$WORK/wc_ipa_host.i"
"$CXX" -std=c++17 -E -I"$COREKIT" -DWC_HOST_TESTS_ENABLED=1 \
    "$COREKIT/wc_ipa.cpp" > "$PPH"
if ! grep -q "allowLowDiskReserveForTests" "$PPH"; then
  echo "ERROR: host test build with WC_HOST_TESTS_ENABLED=1 should retain disk test switch" >&2
  exit 1
fi
if ! grep -q "allowHighRiskExtensionTargets" "$PPH"; then
  echo "ERROR: host test build with WC_HOST_TESTS_ENABLED=1 should retain extension debug switch" >&2
  exit 1
fi

PPNO="$WORK/wc_ipa_no_test_flag.i"
"$CXX" -std=c++17 -E -I"$COREKIT" \
    "$COREKIT/wc_ipa.cpp" > "$PPNO"
if grep -q "allowLowDiskReserveForTests" "$PPNO" || grep -q "allowHighRiskExtensionTargets" "$PPNO"; then
  echo "ERROR: binary without WC_HOST_TESTS_ENABLED must NOT contain plan switch strings" >&2
  exit 1
fi
echo "non-test builds compile both plan switches out completely"

# Guard against test macro ever entering production Xcode target definitions
if grep -q "WC_HOST_TESTS_ENABLED" "$ROOT/WhaleCompat.xcodeproj/project.pbxproj" "$ROOT/project.yml"; then
  echo "ERROR: WC_HOST_TESTS_ENABLED must NEVER appear in production Xcode project settings" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# Run.
# ---------------------------------------------------------------------------
echo "== run security tests =="
"$WORK/test_security" "$MACHO" "$FIX" "$WORK/run"
RC=$?
echo "test_security exit=$RC"
# ---------------------------------------------------------------------------
# Plist XML DOCTYPE / binary bplist00 / application-identifier / non-dict gate
# regression tests (uses Python plistlib to emit genuine Apple formats).
# ---------------------------------------------------------------------------
echo "== build & run test_plist_bundleid =="
python3 "$SCRIPT_DIR/make_plist_fixtures.py" "$WORK/plist-fixtures"
"$CXX" -std=c++17 -O2 -DWC_HOST_TESTS_ENABLED=1 -Wall -Wextra -Wno-unused-parameter -Wno-unused-variable \
    -I"$COREKIT" \
    "$COREKIT"/wc_*.cpp \
    "$SCRIPT_DIR/test_plist_bundleid.cpp" \
    "${HOST_LIBS[@]}" -o "$WORK/test_plist_bundleid"
"$WORK/test_plist_bundleid" "$MACHO" "$WORK/plist-run" "$WORK/plist-fixtures"

exit $RC
