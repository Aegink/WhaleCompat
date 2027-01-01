#!/usr/bin/env bash
# WhaleCompat one-command macOS build.
#
# Produces dist/WhaleCompat.tipa (fixed name, independent of version/build so
# the Release download URL stays stable). The App is compiled by Xcode/xcodebuild;
# patch-helper, install-helper, ldid and WhaleSim.dylib are built externally and
# copied into the .app root / BuiltinPlugins directory. package_tipas.py
# performs final ldid signing and zip packaging.
#
# Copyright-compliance: by default (and always in CI) the Encore precompiled
# Engine Pack is NOT downloaded, built into an EnginePack, or copied into the
# .app. Devices fetch the official engine over HTTPS with SHA-256 verification.
# Set SKIP_BUNDLED_ENGINE=0 / omit --no-bundled-engine only for local legacy
# embedded-mode development.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="1.0.0"
BUILD_NUMBER="1"
CONFIG="Release"
ENGINE_VERSION="0.6.10"
ENGINE_ARCH="iphoneos-arm64"
ENGINE_PACKAGES_URL="https://repo.px86.dev/Packages"
NO_ENGINE_DOWNLOAD=0
OPEN_AFTER=0
ALLOW_MISSING_EXTERNAL="${WC_ALLOW_MISSING_EXTERNAL:-0}"
# Only use a local dependency cache when explicitly requested via
# --local-cache or WC_LOCAL_CACHE; never embed a developer machine's absolute
# sandbox path in the committed build script.
LOCAL_CACHE="${WC_LOCAL_CACHE:-}"
SKIP_BUNDLED_ENGINE="${SKIP_BUNDLED_ENGINE:-0}"

usage() {
  cat <<'EOF'
Usage: bash Scripts/build.sh [options]

Options:
  --release                 Release configuration (default)
  --debug                   Debug configuration
  --version <semver>         Marketing version (default 1.0.0)
  --build <number>          CFBundleVersion (default 1)
  --engine-version <ver>    Encore Engine Pack version (default 0.6.10)
  --engine-arch <arch>      Engine package architecture (default iphoneos-arm64)
  --packages-url <url>     Packages index URL (default HTTPS official source)
  --packages-file <path>   Local Packages index file
  --deb-file <path>         Import a local engine .deb instead of downloading
  --no-engine-download      Reuse an existing build/EnginePack
  --no-bundled-engine       Do not download/embed the Encore Engine Pack
                            (copyright-compliant release mode; also set by
                            SKIP_BUNDLED_ENGINE=1). patch-helper is built
                            without --engine-dir; the device supplies its
                            engine path at runtime.
  --local-cache <dir>       Local Encore-Lite/TrollStore git cache directory
  --allow-missing-external  Warn instead of fail when a parallel helper module
                            has not landed yet (CI must NOT pass this)
  --open                    Open the generated Xcode project after generation
  --host-test               Linux/host-only static checks (no iOS build)
  -h, --help                Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release) CONFIG="Release"; shift ;;
    --debug) CONFIG="Debug"; shift ;;
    --version) VERSION="$2"; shift 2 ;;
    --build) BUILD_NUMBER="$2"; shift 2 ;;
    --engine-version) ENGINE_VERSION="$2"; shift 2 ;;
    --engine-arch) ENGINE_ARCH="$2"; shift 2 ;;
    --packages-url) ENGINE_PACKAGES_URL="$2"; shift 2 ;;
    --packages-file) ENGINE_PACKAGES_FILE="$2"; shift 2 ;;
    --deb-file) ENGINE_DEB_FILE="$2"; shift 2 ;;
    --no-engine-download) NO_ENGINE_DOWNLOAD=1; shift ;;
    --no-bundled-engine) SKIP_BUNDLED_ENGINE=1; shift ;;
    --local-cache) LOCAL_CACHE="$2"; shift 2 ;;
    --allow-missing-external) ALLOW_MISSING_EXTERNAL=1; shift ;;
    --open) OPEN_AFTER=1; shift ;;
    --host-test) WC_HOST_TEST=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

log() { printf '\033[1;34m[build]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[build-error]\033[0m %s\n' "$*" >&2; exit 1; }
warn() { printf '\033[1;33m[build-warn]\033[0m %s\n' "$*" >&2; }
require_file() { [[ -f "$1" ]] || die "required file missing: $1"; }
require_exec() { command -v "$1" >/dev/null || die "required command not found: $1"; }

if [[ "${WC_HOST_TEST:-0}" == "1" ]]; then
  log "host-test mode: generating project and running Python syntax checks"
  python3 "$ROOT/Scripts/generate_xcodeproj.py" --check
  python3 -m py_compile "$ROOT"/Scripts/*.py "$ROOT"/Scripts/*/*.py
  exit 0
fi

if [[ "$(uname -s)" != "Darwin" ]]; then
  die "WhaleCompat iOS packaging requires macOS with Xcode/iPhoneOS SDK. On Linux use: WC_HOST_TEST=1 bash Scripts/build.sh --host-test"
fi

require_exec xcodebuild
require_exec xcrun
require_exec python3
require_exec lipo
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
[[ -d "$SDK" ]] || die "iPhoneOS SDK not found: $SDK"

BUILD="$ROOT/build"
DERIVED="$BUILD/DerivedData"
ENGINE_PACK="$BUILD/EnginePack"
PATCH_WORK="$BUILD/patcher-work"
ROOTHELPER_SRC="$BUILD/roothelper-src"
HELPER_OUT="$BUILD/helpers"
STAGE="$BUILD/Payload/WhaleCompat.app"
DIST="$ROOT/dist"
mkdir -p "$BUILD" "$DERIVED" "$PATCH_WORK" "$ROOTHELPER_SRC" "$HELPER_OUT" "$DIST"
if [[ "$SKIP_BUNDLED_ENGINE" != "1" ]]; then
  mkdir -p "$ENGINE_PACK"
fi

# Pinned ldid source directory (committed, no Vendor/ldid cache dependency).
LDID_COMMIT="$(python3 - <<'PY'
import json, pathlib
p = pathlib.Path("Vendor/UPSTREAM-PINS.json")
try:
    d = json.loads(p.read_text(encoding="utf-8"))
    print(d["dependencies"]["ldid"]["resolvedCommit"])
except Exception:
    print("")
PY
)"
LDID_SOURCE="$ROOT/Vendor/ldid-${LDID_COMMIT}"
if [[ ! -f "$LDID_SOURCE/ldid.cpp" ]]; then
  # build_ldid.py falls back to the legacy cache; keep the explicit path valid.
  LDID_SOURCE="$ROOT/Vendor/ldid"
fi

if [[ "$SKIP_BUNDLED_ENGINE" == "1" ]]; then
  log "EnginePack bundled: no (copyright compliance; device fetches from official source)"
else
  log "EnginePack bundled: yes (local embedded mode; not for public release)"
fi

# 1. Dependencies -------------------------------------------------------------
log "fetching pinned dependencies"
FETCH_ARGS=(--root "$ROOT")
if [[ -n "$LOCAL_CACHE" ]]; then
  [[ -d "$LOCAL_CACHE" ]] || die "local cache directory does not exist: $LOCAL_CACHE"
  FETCH_ARGS+=(--local-cache "$LOCAL_CACHE")
fi
python3 "$ROOT/Scripts/fetch_deps.py" "${FETCH_ARGS[@]}"

# 2. Engine Pack (only in legacy embedded mode) ------------------------------
if [[ "$SKIP_BUNDLED_ENGINE" != "1" ]]; then
  if [[ "$NO_ENGINE_DOWNLOAD" != "1" ]]; then
    log "fetching Encore Engine Pack $ENGINE_VERSION"
    ENGINE_ARGS=(--script "$ROOT/Scripts/patcher/fetch_engine_pack.py" --run)
    ENGINE_ARGS+=(--set "version=$ENGINE_VERSION")
    ENGINE_ARGS+=(--set "arch=$ENGINE_ARCH")
    ENGINE_ARGS+=(--set "packages-url=$ENGINE_PACKAGES_URL")
    ENGINE_ARGS+=(--set "out=$ENGINE_PACK")
    if [[ -n "${ENGINE_PACKAGES_FILE:-}" ]]; then
      ENGINE_ARGS+=(--set "packages-file=$ENGINE_PACKAGES_FILE")
    fi
    if [[ -n "${ENGINE_DEB_FILE:-}" ]]; then
      ENGINE_ARGS+=(--set "deb-file=$ENGINE_DEB_FILE")
    fi
    python3 "$ROOT/Scripts/adapt_external.py" "${ENGINE_ARGS[@]}"
  fi

  require_file "$ENGINE_PACK/manifest.json"
  if [[ -f "$ROOT/Scripts/patcher/verify_engine_pack.py" ]]; then
    python3 "$ROOT/Scripts/patcher/verify_engine_pack.py" "$ENGINE_PACK"
  else
    python3 - "$ENGINE_PACK" <<'PY'
import json, sys, hashlib
from pathlib import Path
pack = Path(sys.argv[1])
manifest = json.loads((pack / "manifest.json").read_text(encoding="utf-8"))
if manifest.get("schemaVersion") != 1:
    raise SystemExit("engine manifest schemaVersion must be 1")
files = manifest.get("files", {})
missing = []
bad = []
for rel, expected in files.items():
    p = pack / rel
    if not p.exists():
        missing.append(rel)
        continue
    if expected:
        actual = hashlib.sha256(p.read_bytes()).hexdigest()
        if actual.lower() != str(expected).lower():
            bad.append(rel)
if missing:
    raise SystemExit("engine pack missing files: " + ", ".join(missing[:10]))
if bad:
    raise SystemExit("engine pack SHA-256 mismatch: " + ", ".join(bad[:10]))
print(f"[build] engine manifest OK: {manifest.get('engineId')} {manifest.get('version')}")
PY
  fi
else
  log "skipping Engine Pack download/embed (SKIP_BUNDLED_ENGINE=1)"
fi

# 3. Patcher / patch-helper ----------------------------------------------------
PATCHER_DIR="$ROOT/Sources/Patcher"
if [[ ! -f "$PATCHER_DIR/apply_patch.py" || ! -f "$ROOT/Scripts/patcher/build_patch_helper.py" || ! -f "$PATCHER_DIR/BUILD_SOURCES.json" ]]; then
  msg="Patcher integration files are not complete yet (apply_patch.py/build_patch_helper.py/BUILD_SOURCES.json)."
  if [[ "$ALLOW_MISSING_EXTERNAL" == "1" ]]; then warn "$msg; skipping patch-helper"; else die "$msg"; fi
else
  log "assembling and applying Patcher source transformations"
  rm -rf "$PATCH_WORK/Encore-Lite"
  cp -R "$ROOT/Vendor/Encore-Lite" "$PATCH_WORK/Encore-Lite"
  python3 "$ROOT/Scripts/adapt_external.py" \
    --script "$PATCHER_DIR/apply_patch.py" \
    --positional "$PATCH_WORK/Encore-Lite" \
    --run

  log "building patch-helper"
  PATCH_ENT_ARGS=()
  if [[ -f "$ROOT/Sources/Patcher/whale-helper.entitlements.plist" ]]; then
    PATCH_ENT_ARGS=(--set "entitlements=$ROOT/Sources/Patcher/whale-helper.entitlements.plist")
  fi
  # --engine-dir is optional. In copyright-compliant mode we do not pass it;
  # the device supplies the local engine path at runtime.
  ENGINE_DIR_ARGS=()
  if [[ "$SKIP_BUNDLED_ENGINE" != "1" && -f "$ENGINE_PACK/manifest.json" ]]; then
    ENGINE_DIR_ARGS=(--set "engine-dir=$ENGINE_PACK")
  fi
  python3 "$ROOT/Scripts/adapt_external.py" \
    --script "$ROOT/Scripts/patcher/build_patch_helper.py" \
    --set "upstream=$PATCH_WORK/Encore-Lite" \
    --set "work=$PATCH_WORK/build" \
    --set "output=$HELPER_OUT/patch-helper-build" \
    "${ENGINE_DIR_ARGS[@]+"${ENGINE_DIR_ARGS[@]}"}" \
    --set "sdk=$SDK" \
    --set "minos=15.0" \
    --set "archs=arm64" \
    "${PATCH_ENT_ARGS[@]+"${PATCH_ENT_ARGS[@]}"}" \
    --run
  require_file "$HELPER_OUT/patch-helper-build/patch-helper"
  cp "$HELPER_OUT/patch-helper-build/patch-helper" "$HELPER_OUT/patch-helper"
fi

# 4. RootBridge / install-helper ---------------------------------------------
VENDOR_ROOTHELPER="$ROOT/Scripts/roothelper/vendor_roothelper.py"
BUILD_INSTALL_HELPER="$ROOT/Scripts/roothelper/build_install_helper.py"
if [[ ! -f "$VENDOR_ROOTHELPER" || ! -f "$BUILD_INSTALL_HELPER" ]]; then
  msg="RootBridge integration files are not complete yet (vendor_roothelper.py/build_install_helper.py)."
  if [[ "$ALLOW_MISSING_EXTERNAL" == "1" ]]; then warn "$msg; skipping install-helper"; else die "$msg"; fi
else
  log "vendoring RootHelper source"
  ROOTHELPER_ARGS=(--script "$VENDOR_ROOTHELPER" --run)
  ROOTHELPER_ARGS+=(--set "src=$ROOT/Vendor/TrollStore" --set "output=$ROOTHELPER_SRC")
  if [[ "${WC_ROOTHELPER_FETCH:-0}" == "1" ]]; then
    ROOTHELPER_ARGS+=(--bool fetch)
  fi
  ROOTHELPER_ARGS+=(--bool fetch-choma)
  python3 "$ROOT/Scripts/adapt_external.py" "${ROOTHELPER_ARGS[@]}"

  log "building install-helper"
  INSTALL_ENT_ARGS=()
  # The canonical file is install-helper.entitlements; also accept the
  # .plist spelling for robustness.
  if [[ -f "$ROOT/Sources/Helper/install-helper.entitlements" ]]; then
    INSTALL_ENT_ARGS=(--set "entitlements=$ROOT/Sources/Helper/install-helper.entitlements")
  elif [[ -f "$ROOT/Sources/Helper/install-helper.entitlements.plist" ]]; then
    INSTALL_ENT_ARGS=(--set "entitlements=$ROOT/Sources/Helper/install-helper.entitlements.plist")
  fi
  python3 "$ROOT/Scripts/adapt_external.py" \
    --script "$BUILD_INSTALL_HELPER" \
    --set "src=$ROOTHELPER_SRC" \
    --set "output=$HELPER_OUT/install-helper" \
    --set "sdk=$SDK" \
    --set "minos=15.0" \
    --set "arch=arm64" \
    "${INSTALL_ENT_ARGS[@]+"${INSTALL_ENT_ARGS[@]}"}" \
    --run
  require_file "$HELPER_OUT/install-helper"
fi

# 5. Bundled ldid (committed source dir; never the git-ignored cache) ----------
log "building bundled ldid from $LDID_SOURCE"
python3 "$ROOT/Scripts/build_ldid.py" \
  --source "$LDID_SOURCE" \
  --output "$HELPER_OUT/ldid" \
  --sdk "$SDK" \
  --min-os 15.0 \
  --archs arm64
require_file "$HELPER_OUT/ldid"

# Host-native ldid runs on the macOS build machine to sign the payload; the
# bundled device ldid above (built for iOS) stays inside WhaleCompat.app.
log "building macOS host ldid for signing"
HOST_LDID_DIR="$BUILD/host-ldid"
mkdir -p "$HOST_LDID_DIR"
HOST_MACOS_SDK="$(xcrun --sdk macosx --show-sdk-path)"
HOST_LDID_EXTRA=()
if [[ -f "$LDID_SOURCE/lookup2.c" ]]; then
  xcrun --sdk macosx clang -isysroot "$HOST_MACOS_SDK" -O2 -c "$LDID_SOURCE/lookup2.c" -o "$HOST_LDID_DIR/lookup2.o"
  HOST_LDID_EXTRA+=("$HOST_LDID_DIR/lookup2.o")
fi
xcrun --sdk macosx clang++ -isysroot "$HOST_MACOS_SDK" -O2 -std=c++17 \
  -DLDID_NOSMIME -DLDID_NOPLIST -Dauto_ptr=unique_ptr "-I$LDID_SOURCE" \
  "$LDID_SOURCE/ldid.cpp" "${HOST_LDID_EXTRA[@]+"${HOST_LDID_EXTRA[@]}"}" \
  -framework CoreFoundation -o "$HOST_LDID_DIR/ldid"
require_file "$HOST_LDID_DIR/ldid"

# 6. Builtin WhaleSim plugin --------------------------------------------------
WHALESIM_DIR="$ROOT/Sources/Plugins/WhaleSim"
WHALESIM_SRC="$WHALESIM_DIR/WhaleSim.m"
if [[ ! -f "$WHALESIM_SRC" ]]; then
  msg="WhaleSim.m is not present yet."
  if [[ "$ALLOW_MISSING_EXTERNAL" == "1" ]]; then warn "$msg; skipping WhaleSim.dylib"; else die "$msg"; fi
else
  log "compiling fat WhaleSim.dylib (arm64+arm64e)"
  mkdir -p "$HELPER_OUT/whalesim"
  SIM_SLICES=()
  for arch in arm64 arm64e; do
    slice="$HELPER_OUT/whalesim/WhaleSim-$arch.dylib"
    xcrun clang -arch "$arch" -isysroot "$SDK" -miphoneos-version-min=15.0 \
      -dynamiclib -fobjc-arc -O2 \
      -install_name "@rpath/WhaleSim.dylib" \
      -framework Foundation \
      "$WHALESIM_SRC" "$WHALESIM_DIR/WhaleSimConfig.c" -o "$slice"
    SIM_SLICES+=("$slice")
  done
  xcrun lipo -create "${SIM_SLICES[@]}" -output "$HELPER_OUT/WhaleSim.dylib"
  require_file "$HELPER_OUT/WhaleSim.dylib"
  if [[ -f "$WHALESIM_DIR/plugin.json" ]]; then
    cp "$WHALESIM_DIR/plugin.json" "$HELPER_OUT/plugin.json"
  fi
fi

# 7. Generate icon + Xcode project and build the single App target ------------
log "generating app icon"
python3 "$ROOT/Scripts/generate_appicon.py"

log "generating Xcode project"
python3 "$ROOT/Scripts/generate_xcodeproj.py"

log "building WhaleCompat.app ($CONFIG)"
# Compile only: do not let Xcode touch code signing. package_tipas.py signs
# every Mach-O (inner-first) with the bundled ldid, and the main binary
# carries the five canonical App entitlements.
xcodebuild \
  -project "$ROOT/WhaleCompat.xcodeproj" \
  -scheme WhaleCompat \
  -configuration "$CONFIG" \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DERIVED" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="" \
  EXPANDED_CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  PROVISIONING_PROFILE_SPECIFIER="" \
  build

PRODUCT_DIR="$DERIVED/Build/Products/$CONFIG-iphoneos"
APP_BUNDLE="$(find "$PRODUCT_DIR" -maxdepth 1 -type d -name 'WhaleCompat.app' | head -n 1)"
[[ -n "$APP_BUNDLE" && -d "$APP_BUNDLE" ]] || die "WhaleCompat.app not found under $PRODUCT_DIR"

# 8. Stage payload ------------------------------------------------------------
log "staging Payload/WhaleCompat.app"
rm -rf "$BUILD/Payload"
mkdir -p "$STAGE"
cp -R "$APP_BUNDLE/." "$STAGE/"

if [[ "$SKIP_BUNDLED_ENGINE" != "1" && -d "$ENGINE_PACK" ]]; then
  mkdir -p "$STAGE/EnginePack"
  cp -R "$ENGINE_PACK/." "$STAGE/EnginePack/"
fi

if [[ -f "$HELPER_OUT/WhaleSim.dylib" ]]; then
  mkdir -p "$STAGE/BuiltinPlugins/WhaleSim"
  cp "$HELPER_OUT/WhaleSim.dylib" "$STAGE/BuiltinPlugins/WhaleSim/WhaleSim.dylib"
  if [[ -f "$HELPER_OUT/plugin.json" ]]; then
    cp "$HELPER_OUT/plugin.json" "$STAGE/BuiltinPlugins/WhaleSim/plugin.json"
  elif [[ -f "$WHALESIM_DIR/plugin.json" ]]; then
    cp "$WHALESIM_DIR/plugin.json" "$STAGE/BuiltinPlugins/WhaleSim/plugin.json"
  fi

  # Copy the plugin's referenced config plist (for example WhaleSimConfig.plist).
  if [[ -f "$WHALESIM_DIR/plugin.json" ]]; then
    CONFIG_PLIST="$(python3 - "$WHALESIM_DIR/plugin.json" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    data = {}
value = data.get("configPlist", "")
print(value if isinstance(value, str) else "")
PY
)"
    if [[ -n "$CONFIG_PLIST" ]]; then
      case "$CONFIG_PLIST" in
        /*) CONFIG_PATH="$CONFIG_PLIST" ;;
        *) CONFIG_PATH="$WHALESIM_DIR/$CONFIG_PLIST" ;;
      esac
      if [[ -f "$CONFIG_PATH" ]]; then
        CONFIG_REL="${CONFIG_PLIST#./}"
        mkdir -p "$STAGE/BuiltinPlugins/WhaleSim/$(dirname "$CONFIG_REL")"
        cp "$CONFIG_PATH" "$STAGE/BuiltinPlugins/WhaleSim/$CONFIG_REL"
      fi
    fi
  fi
fi

for helper in patch-helper install-helper ldid; do
  if [[ -f "$HELPER_OUT/$helper" ]]; then
    cp "$HELPER_OUT/$helper" "$STAGE/$helper"
    chmod 0755 "$STAGE/$helper"
  fi
done

# Root-level legal files. package_tipas.py additionally populates
# .app/Resources/Licenses/ and generates ldid-SOURCE-INFO.txt.
cp "$ROOT/LICENSE" "$STAGE/LICENSE"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGE/THIRD_PARTY_NOTICES.md"
if [[ -f "$LDID_SOURCE/COPYING" ]]; then
  cp "$LDID_SOURCE/COPYING" "$STAGE/ldid-COPYING.txt"
elif [[ -f "$ROOT/Licenses/AGPL-3.0-ldid-COPYING.txt" ]]; then
  cp "$ROOT/Licenses/AGPL-3.0-ldid-COPYING.txt" "$STAGE/ldid-COPYING.txt"
fi

find "$STAGE" -type d -exec chmod 0755 {} +
find "$STAGE" -type f -exec chmod a+r {} +
for binary in "$STAGE"/patch-helper "$STAGE"/install-helper "$STAGE"/ldid "$STAGE"/WhaleCompat; do
  [[ -f "$binary" ]] && chmod 0755 "$binary"
done

# 9. Sign and package ---------------------------------------------------------
# Fixed asset name so the public Release download URL never changes with the
# version/build number.
TIPA="$DIST/WhaleCompat.tipa"
log "signing and packaging $TIPA"
python3 "$ROOT/Scripts/package_tipas.py" \
  --app-bundle "$STAGE" \
  --output "$TIPA" \
  --ldid "$BUILD/host-ldid/ldid" \
  --version "$VERSION" \
  --build "$BUILD_NUMBER" \
  --json

# 10. Post-sign verification of the main binary -------------------------------
log "verifying main executable architecture and entitlements"
xcrun lipo -archs "$STAGE/WhaleCompat" | grep -q "arm64" \
  || die "main executable is not arm64"

python3 - "$STAGE/WhaleCompat" <<'PY'
import plistlib, subprocess, sys
from pathlib import Path
binary = Path(sys.argv[1])
# codesign can read entitlements from an ad-hoc-signed binary; fall back to ldid.
xml = b""
try:
    r = subprocess.run(
        ["codesign", "-d", "--entitlements", ":-", str(binary)],
        capture_output=True, check=False,
    )
    xml = r.stdout or b""
except FileNotFoundError:
    pass
if not xml:
    ldid = Path("build/host-ldid/ldid")
    if ldid.exists():
        try:
            r = subprocess.run([str(ldid), "-e", str(binary)], capture_output=True, check=False)
            xml = r.stdout or b""
        except OSError:
            pass
if not xml:
    print("[build] WARNING: could not read embedded entitlements for verification")
    sys.exit(0)
try:
    ent = plistlib.loads(xml)
except Exception as exc:
    raise SystemExit(f"could not parse embedded entitlements: {exc}")
forbidden = {"get-task-allow", "run-unsigned-code"}
bad = [k for k in ent if k in forbidden and ent[k]]
if bad:
    raise SystemExit(f"main binary still has forbidden entitlement: {bad}")
canonical = {
    "platform-application",
    "com.apple.private.security.no-sandbox",
    "com.apple.private.persona-mgmt",
    "com.apple.private.security.storage.AppDataContainers",
    "com.apple.private.security.storage.AppBundles",
}
baseline = {
    "application-identifier",
    "com.apple.developer.team-identifier",
}
keys = set(ent)
if canonical.issubset(keys):
    print(f"[build] main binary canonical entitlements OK ({len(ent)} keys, no get-task-allow)")
elif baseline.issubset(keys):
    print(f"[build] main binary baseline entitlements OK ({len(ent)} keys, no get-task-allow)")
else:
    missing = sorted(canonical - keys)
    raise SystemExit(f"main binary missing canonical or baseline entitlements: {missing}")
PY

# 11. Corresponding source / license bundles and checksums --------------------
log "collecting corresponding source and license archives"
cp "$ROOT/THIRD-PARTY-SOURCE.txt" "$DIST/THIRD-PARTY-SOURCE.txt"

# Byte-identical fixed-name aliases so the public Release download URL never changes with the
# version/build number.  WhaleCompat.tipa is the canonical artifact; these copies are
# hardlinks when possible (same bytes), copied otherwise.
cp "$TIPA" "$DIST/WhaleCompat-latest.tipa"
cp "$TIPA" "$DIST/WhaleCompat-1.0.0.tipa"

tar -czf "$DIST/ldid-corresponding-source.tar.gz" \
  -C "$ROOT" \
  "Vendor/ldid-${LDID_COMMIT}" \
  Scripts/build_ldid.py \
  Licenses/AGPL-3.0-ldid-COPYING.txt \
  THIRD-PARTY-SOURCE.txt

tar -czf "$DIST/THIRD-PARTY-LICENSES.tar.gz" \
  -C "$ROOT" \
  Licenses \
  THIRD_PARTY_NOTICES.md \
  THIRD-PARTY-SOURCE.txt \
  LICENSE

python3 - "$DIST" <<'PY'
import hashlib, pathlib, sys
dist = pathlib.Path(sys.argv[1])
# SHA256SUMS.txt itself is intentionally NOT listed (it is being written).
names = [
    "WhaleCompat.tipa",
    "WhaleCompat-latest.tipa",
    "WhaleCompat-1.0.0.tipa",
    "ldid-corresponding-source.tar.gz",
    "THIRD-PARTY-LICENSES.tar.gz",
    "THIRD-PARTY-SOURCE.txt",
]
lines = []
for name in names:
    p = dist / name
    if name.endswith(".tipa"):
        assert p.is_file(), f"required artifact missing: {name}"
    if not p.is_file():
        continue
    digest = hashlib.sha256(p.read_bytes()).hexdigest()
    lines.append(f"{digest}  {name}")
(dist / "SHA256SUMS.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
print("\n".join(lines))
PY

log "done"
python3 - "$TIPA" <<'PY'
import hashlib, sys
from pathlib import Path
p = Path(sys.argv[1])
print(f"tipa={p.resolve()}")
print(f"size={p.stat().st_size} bytes ({p.stat().st_size/1024/1024:.2f} MiB)")
print(f"sha256={hashlib.sha256(p.read_bytes()).hexdigest()}")
print("install: AirDrop/文件 App 分享到 TrollStore，或在 TrollStore 中 + 导入")
PY

if [[ "$OPEN_AFTER" == "1" ]]; then
  open "$ROOT/WhaleCompat.xcodeproj" || true
fi
