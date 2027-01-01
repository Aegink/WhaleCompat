#!/usr/bin/env bash
# End-to-end Linux test runner for CoreKit.
#
# It builds the C++17 core, C API/CLI, pure-C WhaleSim parser, real arm64
# Mach-O fixtures with LLVM 17, generates IPA/deb/zip fixtures, and exercises
# injection, signing, validation, deb extraction, zip-slip rejection,
# hybrid helper execution, and cancellation.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BUILD="${WC_BUILD_DIR:-/tmp/wc-corekit-tests}"
FIX="$BUILD/fixtures"
mkdir -p "$FIX"

IS_DARWIN=0
if [[ "$(uname -s)" == "Darwin" ]]; then
  IS_DARWIN=1
fi

# Host C/C++ toolchain.  On macOS use the Xcode clang; on Linux keep the
# pinned LLVM 17 / g++ setup.
if [[ "$IS_DARWIN" == "1" ]]; then
  CXX="${CXX:-clang++}"
  CC="${CC:-clang}"
  HOST_LIBS=(-lz)
  HOST_FLAGS=(-isysroot "$(xcrun --sdk macosx --show-sdk-path)")
else
  CXX="${CXX:-g++}"
  CC="${CC:-gcc}"
  HOST_LIBS=(-lz -ldl)
  HOST_FLAGS=()
fi

LLVM_BIN="${LLVM17_BIN:-/home/user/toolchains/llvm17/bin}"
if [[ ! -x "$LLVM_BIN/clang" ]]; then
  LLVM_BIN=""
fi
if [[ "$IS_DARWIN" != "1" && -n "$LLVM_BIN" ]]; then
  CLANG="$LLVM_BIN/clang"
  LLD="$LLVM_BIN/ld.lld"
  OBJDUMP="$LLVM_BIN/llvm-objdump"
  READOBJ="$LLVM_BIN/llvm-readobj"
else
  CLANG="clang"
  LLD="ld.lld"
  OBJDUMP="llvm-objdump"
  READOBJ="llvm-readobj"
fi

# Cross iOS fixture helpers.  On Linux we use the pinned llvm-lld darwin
# flavor; on macOS we link with the iPhoneOS SDK clang driver, which invokes
# Apple's ld and accepts -miphoneos-version-min.
ios_obj() {
  # $1=src $2=out ; remaining args are extra compile flags
  local src="$1" out="$2"; shift 2
  if [[ "$IS_DARWIN" == "1" ]]; then
    xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=15.0 \
      -fPIC "$@" -c "$src" -o "$out"
  else
    "$CLANG" -target arm64-apple-ios15.0 -fPIC "$@" -c "$src" -o "$out"
  fi
}

ios_exe() {
  # $1=out ; remaining args are object files / extra link flags
  local out="$1"; shift
  if [[ "$IS_DARWIN" == "1" ]]; then
    xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=15.0 \
      "$@" -o "$out"
  else
    "$LLD" -flavor darwin -arch arm64 -platform_version ios 15.0 17.0 \
      -e _main "$@" -o "$out"
  fi
}

ios_dylib() {
  # $1=out ; remaining args are object files / extra link flags
  local out="$1"; shift
  if [[ "$IS_DARWIN" == "1" ]]; then
    xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=15.0 \
      -dynamiclib -undefined dynamic_lookup -Wl,-not_for_dyld_shared_cache "$@" -o "$out"
  else
    "$LLD" -flavor darwin -arch arm64 -platform_version ios 15.0 17.0 \
      -dylib -undefined dynamic_lookup "$@" -o "$out"
  fi
}

# Portable `timeout`: macOS stock images may lack GNU coreutils timeout.
run_with_timeout() {
  local secs="$1"; shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$secs" "$@"
  else
    "$@" &
    local pid=$!
    ( sleep "$secs"; kill -9 "$pid" 2>/dev/null || true ) &
    local watcher=$!
    wait "$pid"
    local rc=$?
    kill "$watcher" 2>/dev/null || true
    return $rc
  fi
}

echo "== toolchain =="
if [[ "$IS_DARWIN" == "1" ]]; then
  xcrun clang++ --version | head -1
else
  "$CLANG" --version | head -1
fi
$CXX --version | head -1

echo "== build real arm64 Mach-O fixtures =="
ios_obj "$SCRIPT_DIR/fixtures/hello.c" "$FIX/hello.o"
ios_exe "$FIX/Example" "$FIX/hello.o"
ios_obj "$SCRIPT_DIR/fixtures/injected.c" "$FIX/injected.o"
ios_dylib "$FIX/libInjected.dylib" "$FIX/injected.o"

# Optional ObjC selector fixture.  The C string fixture is sufficient for the
# behavior-tag assertions; this additionally verifies the ObjC frontend path.
if ios_obj "$SCRIPT_DIR/fixtures/hover.m" "$FIX/hover.o" \
        -fobjc-arc -I"$SCRIPT_DIR/fixtures/objc/include" 2>"$FIX/hover.log"; then
    ios_dylib "$FIX/libHover.dylib" "$FIX/hover.o"
    echo "ObjC fixture: $FIX/libHover.dylib"
else
    echo "WARNING: ObjC fixture compilation skipped; see $FIX/hover.log"
fi

# Fat arm64 + arm64e executable for probe aggregation tests.  The cross
# linker available on Linux labels both slices CPU_SUBTYPE_ARM64_ALL, so
# build a real FAT_MAGIC_64 container and mark the second slice's header
# subtype as arm64e.  The parser only needs valid fat offsets and Mach-O
# headers.
ios_obj "$SCRIPT_DIR/fixtures/hello.c" "$FIX/hello.arm64.o"
ios_exe "$FIX/Example.arm64" "$FIX/hello.arm64.o"
if [[ "$IS_DARWIN" == "1" ]]; then
    xcrun --sdk iphoneos clang -arch arm64e -miphoneos-version-min=15.0 \
      -fPIC -c "$SCRIPT_DIR/fixtures/hello.c" -o "$FIX/hello.arm64e.o"
    xcrun --sdk iphoneos clang -arch arm64e -miphoneos-version-min=15.0 \
      "$FIX/hello.arm64e.o" -o "$FIX/Example.arm64e"
else
    "$CLANG" -target arm64e-apple-ios15.0 -fPIC -c "$SCRIPT_DIR/fixtures/hello.c" \
      -o "$FIX/hello.arm64e.o"
    "$LLD" -flavor darwin -arch arm64e -platform_version ios 15.0 17.0 \
      -e _main "$FIX/hello.arm64e.o" -o "$FIX/Example.arm64e"
fi
python3 - "$FIX/Example.arm64" "$FIX/Example.arm64e" "$FIX/Example.fat" <<'PY'
import pathlib, struct, sys
first, second, out = map(pathlib.Path, sys.argv[1:4])
b1 = bytearray(first.read_bytes())
b2 = bytearray(second.read_bytes())
# CPU_SUBTYPE_ARM64E = 2; the linker fixture otherwise uses ARM64_ALL.
struct.pack_into("<I", b2, 8, 2)
align = 4096
off1 = 4096
off2 = (off1 + len(b1) + align - 1) // align * align
header = struct.pack(">II", 0xcafebabf, 2)
header += struct.pack(">IIQQI", 0x0100000c, 0, off1, len(b1), 12) + b"\0" * 4
header += struct.pack(">IIQQI", 0x0100000c, 2, off2, len(b2), 12) + b"\0" * 4
data = bytearray(header)
data += b"\0" * (off1 - len(data))
data += b1
data += b"\0" * (off2 - len(data))
data += b2
out.write_bytes(data)
PY
echo "Fat fixture: $FIX/Example.fat"

# Substrate classification fixtures: a selector-name-only dylib and a real
# linked libsubstrate.dylib dylib.
ios_obj "$SCRIPT_DIR/fixtures/substrate_helper.c" "$FIX/substrate_helper.o"
ios_dylib "$FIX/libSubstrateNameOnly.dylib" "$FIX/substrate_helper.o"

ios_obj "$SCRIPT_DIR/fixtures/fake_substrate.c" "$FIX/fake_substrate.o"
ios_dylib "$FIX/libsubstrate.dylib" "$FIX/fake_substrate.o" \
  -install_name /usr/lib/libsubstrate.dylib

ios_obj "$SCRIPT_DIR/fixtures/hook_substrate.c" "$FIX/hook_substrate.o"
ios_dylib "$FIX/libHookSymbolOnly.dylib" "$FIX/hook_substrate.o"

ios_dylib "$FIX/libHookedSubstrate.dylib" "$FIX/hook_substrate.o" \
  -L"$FIX" -lsubstrate

echo "== C++ unit tests =="
"$CXX" "${HOST_FLAGS[@]}" -std=c++17 -O2 -DWC_HOST_TESTS_ENABLED=1 -Wall -Wextra -Wno-unused-parameter -Wno-unused-variable \
    -I"$ROOT/Sources/CoreKit" \
    "$ROOT/Sources/CoreKit"/wc_*.cpp \
    "$SCRIPT_DIR/test_core.cpp" \
    "${HOST_LIBS[@]}" -o "$BUILD/test_core"
"$BUILD/test_core" "$FIX/Example" "$FIX/libInjected.dylib"

echo "== WhaleSim pure-C parser tests =="
"$CC" "${HOST_FLAGS[@]}" -std=c11 -Wall -Wextra \
    -I"$ROOT/Sources/Plugins/WhaleSim" \
    "$ROOT/Sources/Plugins/WhaleSim/WhaleSimConfig.c" \
    "$SCRIPT_DIR/test_whalesim_config.c" \
    -o "$BUILD/test_whalesim_config"
"$BUILD/test_whalesim_config" "$ROOT/Sources/Plugins/WhaleSim/WhaleSimConfig.plist"

echo "== CLI and cancellation test binaries =="
"$CXX" "${HOST_FLAGS[@]}" -std=c++17 -O2 -DWC_HOST_TESTS_ENABLED=1 -Wall -Wextra -Wno-unused-parameter -Wno-unused-variable \
    -I"$ROOT/Sources/CoreKit" \
    "$ROOT/Sources/CoreKit"/wc_*.cpp \
    "$ROOT/Sources/CoreKit/cli/whale_core_cli.cpp" \
    "${HOST_LIBS[@]}" -o "$BUILD/whale_core_cli"

"$CXX" "${HOST_FLAGS[@]}" -std=c++17 -O2 -DWC_HOST_TESTS_ENABLED=1 -Wall -Wextra -Wno-unused-parameter -Wno-unused-variable \
    -I"$ROOT/Sources/CoreKit" \
    "$ROOT/Sources/CoreKit"/wc_*.cpp \
    "$SCRIPT_DIR/test_cancel.cpp" \
    "${HOST_LIBS[@]}" -o "$BUILD/test_cancel"

echo "== generate IPA/deb/zip fixtures =="
rm -rf "$BUILD/src" "$BUILD/packages"
python3 "$SCRIPT_DIR/make_fixtures.py" ipa \
    --main "$FIX/Example" --plugin "$FIX/libInjected.dylib" \
    --out "$BUILD/src"
python3 "$SCRIPT_DIR/make_fixtures.py" deb \
    --plugin "$FIX/libInjected.dylib" \
    --out "$BUILD/packages/plugin.deb"
python3 "$SCRIPT_DIR/make_fixtures.py" bad-zip \
    --out "$BUILD/packages/evil.zip"
chmod +x "$SCRIPT_DIR/fixtures/mock_patch_helper.sh" "$SCRIPT_DIR/fixtures/sleep_helper.sh"

echo "== direct injection pipeline =="
python3 - "$BUILD" "$FIX" <<'PY'
import json, sys, pathlib
build=pathlib.Path(sys.argv[1]); fix=pathlib.Path(sys.argv[2])
plan={
    "allowLowDiskReserveForTests": True,
  "schemaVersion":1,
  "mode":"directInject",
  "targetMinOS":"15.0",
  "modifyMachOMinOS":True,
  "allowExperimentalHighMinOS":False,
  "bundleIdStrategy":{"mode":"sibling","newBundleId":"com.whale.test"},
  "extensionPolicy":{"unknownExtension":"keep"},
  "entitlements":{
    "stripGetTaskAllow":True,
    "stripPlatformApplication":True,
    "stripRunUnsignedCode":True,
    "stripRestrictedIOS15":True
  },
  "rpathAdds":[],
  "injections":[{
    "pluginId":"whalesim",
    "sourcePath":str(fix/"libInjected.dylib"),
    "kind":"dylib",
    "weak":False,
    "order":1,
    "targets":[
      "main",
      "appex:PlugIns/Note.appex",
      "framework:Frameworks/Foo.framework/Foo"
    ],
    "simConfig":{"Enabled":True,"Version":"17.4","Model":"iPhone15,2"}
  }]
}
(build/"plan.json").write_text(json.dumps(plan,indent=2))
PY

rm -rf "$BUILD/work" "$BUILD/out.ipa"
# Ensure host test binaries (compiled with WC_HOST_TESTS_ENABLED=1) do not fail on
# ambient free-space fluctuations; disk safety math itself is unit-tested separately.
python3 - "$BUILD" <<'PYBYPASS'
import json, pathlib, sys
b = pathlib.Path(sys.argv[1])
for f in b.rglob("*.json"):
    try:
        j = json.loads(f.read_text())
    except Exception:
        continue
    if isinstance(j, dict) and ("injections" in j or "targets" in j or "engineMode" in j or "schemaVersion" in j):
        if isinstance(j, dict) and "injections" in j:
            j["allowLowDiskReserveForTests"] = True
            f.write_text(json.dumps(j, indent=2))
PYBYPASS

"$BUILD/whale_core_cli" run-plan \
    "$BUILD/src/Example.ipa" "$BUILD/work" "$BUILD/out.ipa" "$BUILD/plan.json" \
    > "$BUILD/result.json" 2> "$BUILD/progress.log"

python3 - "$BUILD" <<'PY'
import json, sys, zipfile, pathlib
b=pathlib.Path(sys.argv[1])
j=json.loads((b/"result.json").read_text())
assert j.get("ok") is True and j.get("passed") is True, j
v=j["validation"]
assert v["machOCount"] == 5, v
assert v["signedMachOCount"] == 5, v
assert not v["errors"], v["errors"]
assert len(j["injections"]) == 3, j["injections"]
z=zipfile.ZipFile(b/"out.ipa")
assert z.testzip() is None
names=set(z.namelist())
for required in [
  "Payload/Example.app/Frameworks/libInjected.dylib",
  "Payload/Example.app/PlugIns/Note.appex/Frameworks/libInjected.dylib",
  "Payload/Example.app/Frameworks/libInjected.dylib",
  "Payload/Example.app/Frameworks/WhaleSimConfig.plist",
  "Payload/Example.app/_CodeSignature/CodeResources",
]:
    assert required in names, required
assert "Payload/Example.app/Frameworks/Frameworks/libInjected.dylib" not in names, \
    "framework target created an extra Frameworks/Frameworks container"
assert j["validation"]["passed"] is True, j["validation"]
print("direct pipeline and ZIP round-trip passed")
PY

"$BUILD/whale_core_cli" validate "$BUILD/out.ipa" > "$BUILD/validate.json"
python3 - "$BUILD/validate.json" <<'PY'
import json,sys
j=json.load(open(sys.argv[1]))
assert j["passed"] is True, j
assert j["machOCount"] == 5 and j["signedMachOCount"] == 5
print("CLI validate passed")
PY

"$BUILD/whale_core_cli" probe-ipa "$BUILD/out.ipa" > "$BUILD/probe.json"
python3 - "$BUILD/probe.json" <<'PY'
import json,sys
j=json.load(open(sys.argv[1]))
assert j["ok"] is True, j
assert j["bundleId"] == "com.whale.test", j
assert j["minOSPlist"] == "15.0", j
assert "arm64" in j["archs"], j
print("probe-ipa passed:", j["bundleId"], j["minOSPlist"], j["archs"])
PY

if [ -f "$FIX/Example.fat" ]; then
    rm -rf "$BUILD/fat-src"
    python3 "$SCRIPT_DIR/make_fixtures.py" ipa \
        --main "$FIX/Example.fat" --plugin "$FIX/libInjected.dylib" \
        --out "$BUILD/fat-src" >/dev/null
    "$BUILD/whale_core_cli" probe-ipa "$BUILD/fat-src/Example.ipa" > "$BUILD/fat-probe.json"
    python3 - "$BUILD/fat-probe.json" <<'PY'
import json,sys
j=json.load(open(sys.argv[1]))
assert j["ok"] is True, j
assert "arm64" in j["archs"] and "arm64e" in j["archs"], j["archs"]
assert j["minOSMachOMax"] == "15.0.0", j
assert j["cryptidCount"] == 0, j
main=next(x for x in j["machOMinOSList"] if x["path"] == "Example")
assert {s["arch"] for s in main["slices"]} == {"arm64", "arm64e"}, main
assert main["minOS"] == "15.0.0", main
print("fat probe aggregation passed:", j["archs"], j["minOSMachOMax"])
PY
fi

echo "== independent Mach-O header cross-check =="
rm -rf "$BUILD/verify"
python3 - "$BUILD/out.ipa" "$BUILD/verify" <<'PY'
import sys,zipfile,pathlib
zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])
PY

# Header dump abstraction.  Linux uses the pinned LLVM objdump/readobj;
# macOS uses Apple's otool/lipo (the Xcode toolchain does not ship llvm-objdump).
macho_headers() {
  local bin="$1"
  if [[ "$IS_DARWIN" == "1" ]]; then
    xcrun otool -l "$bin"
  else
    "$OBJDUMP" --macho --private-headers "$bin"
  fi
}

check_loads() {
    local bin="$1" expected_rpaths="$2"
    local headers
    headers="$(macho_headers "$bin")"
    grep -q "LC_BUILD_VERSION" <<<"$headers"
    grep -q "minos 15.0" <<<"$headers"
    grep -q "LC_LOAD_DYLIB" <<<"$headers"
    grep -q "LC_CODE_SIGNATURE" <<<"$headers"
    local count
    count="$(grep -c "cmd LC_RPATH" <<<"$headers" || true)"
    [ "$count" -ge "$expected_rpaths" ] || {
        echo "expected >=$expected_rpaths rpaths in $bin, got $count" >&2
        exit 1
    }
}
check_loads "$BUILD/verify/Payload/Example.app/Example" 1
check_loads "$BUILD/verify/Payload/Example.app/PlugIns/Note.appex/Note" 2
check_loads "$BUILD/verify/Payload/Example.app/Frameworks/Foo.framework/Foo" 1

if [[ "$IS_DARWIN" == "1" ]]; then
  archs="$(xcrun lipo -archs "$BUILD/verify/Payload/Example.app/Example")"
  grep -q "arm64" <<<"$archs"
  echo "otool/lipo Mach-O cross-check passed ($archs)"
else
  "$READOBJ" --file-headers "$BUILD/verify/Payload/Example.app/Example" | grep -q "arm64"
  echo "LLVM objdump/readobj cross-check passed"
fi

echo "== plugin inspection and deb extraction =="
"$BUILD/whale_core_cli" inspect-plugin "$FIX/libInjected.dylib" > "$BUILD/inspect.json"
python3 - "$BUILD/inspect.json" <<'PY'
import json,sys
j=json.load(open(sys.argv[1]))
assert j["ok"] is True, j
assert j["usesSubstrate"] is True, j
assert "setHoverStyle:" in j["methodTargets"], j
assert "operatingSystemVersion" in j["methodTargets"], j
assert "versionSimulation" in j["behaviorTags"], j
print("inspect-plugin passed")
PY

"$BUILD/whale_core_cli" inspect-plugin "$FIX/libSubstrateNameOnly.dylib" \
    > "$BUILD/inspect-name-only.json"
"$BUILD/whale_core_cli" inspect-plugin "$FIX/libHookedSubstrate.dylib" \
    > "$BUILD/inspect-linked-substrate.json"
"$BUILD/whale_core_cli" inspect-plugin "$FIX/libHookSymbolOnly.dylib" \
    > "$BUILD/inspect-hook-symbol.json"
python3 - "$BUILD/inspect-name-only.json" "$BUILD/inspect-linked-substrate.json" "$BUILD/inspect-hook-symbol.json" <<'PY'
import json,sys
name_only=json.load(open(sys.argv[1]))
linked=json.load(open(sys.argv[2]))
symbol_only=json.load(open(sys.argv[3]))
assert name_only["ok"] is True, name_only
assert name_only["usesSubstrate"] is False, name_only
assert name_only["requiresJailbreak"] is False, name_only
assert name_only["usesElleKit"] is False, name_only
assert linked["ok"] is True, linked
assert linked["usesSubstrate"] is True, linked
assert linked["requiresJailbreak"] is True, linked
assert any("libsubstrate.dylib" in x for x in linked["linkedLibs"]), linked
assert symbol_only["ok"] is True, symbol_only
assert symbol_only["usesSubstrate"] is True, symbol_only
assert symbol_only["requiresJailbreak"] is True, symbol_only
print("substrate classification regression passed")
PY

rm -f /tmp/wc-deb-preinst-ran
"$BUILD/whale_core_cli" extract-deb "$BUILD/packages/plugin.deb" "$BUILD/deb-out" \
    > "$BUILD/deb.json"
python3 - "$BUILD/deb.json" <<'PY'
import json,sys,pathlib
j=json.load(open(sys.argv[1]))
assert j["ok"] is True, j
item=j["items"][0]
assert item["usesSubstrate"] is True, item
assert pathlib.Path(item["path"]).is_file()
assert "MobileSubstrate/DynamicLibraries" in item["path"]
print("deb extraction passed:", item["path"])
PY
if [ -e /tmp/wc-deb-preinst-ran ]; then
    echo "ERROR: maintainer script was executed" >&2
    exit 1
fi
echo "deb maintainer scripts were not executed"

echo "== zip-slip rejection =="
rm -f /tmp/wc-zip-slip-evil
rm -rf "$BUILD/imported"
if "$BUILD/whale_core_cli" import-plugin "$BUILD/packages/evil.zip" "$BUILD/imported" \
        > "$BUILD/zip-slip.json" 2>"$BUILD/zip-slip.err"; then
    echo "ERROR: malicious zip was accepted" >&2
    exit 1
fi
grep -q "zip-slip" "$BUILD/zip-slip.json"
[ ! -e /tmp/wc-zip-slip-evil ]
[ ! -d "$BUILD/imported/evil" ]
echo "zip-slip rejection passed"

echo "== hybrid mock helper =="
mkdir -p "$BUILD/engine"
echo "mock engine pack" > "$BUILD/engine/engine.pack"
python3 - "$BUILD" <<'PY'
import json,sys,pathlib
b=pathlib.Path(sys.argv[1])
j=json.loads((b/"plan.json").read_text())
j["mode"]="hybrid"
j["patchHelperPath"]=str(pathlib.Path(__file__).parent) if False else "/usr/bin/true"
# Replace below by shell substitution in the generated file.
(b/"plan-hybrid-template.json").write_text(json.dumps(j,indent=2))
PY
python3 - "$BUILD/plan-hybrid-template.json" "$SCRIPT_DIR/fixtures/mock_patch_helper.sh" "$BUILD/engine" <<'PY'
import json,sys,pathlib
plan=pathlib.Path(sys.argv[1]); helper=pathlib.Path(sys.argv[2]); engine=pathlib.Path(sys.argv[3])
j=json.loads(plan.read_text())
j["patchHelperPath"]=str(helper)
j["enginePackPath"]=str(engine)
j["allowLowDiskReserveForTests"]=True
plan.write_text(json.dumps(j,indent=2))
PY
rm -rf "$BUILD/hybrid-work" "$BUILD/hybrid.ipa"
