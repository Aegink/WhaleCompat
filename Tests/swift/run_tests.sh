#!/usr/bin/env bash
# Swift Engine host tests (runs on both Linux and macOS).
#
# The script compiles the pure-Foundation Sources/Engine/*.swift together
# with Tests/swift/main.swift using `-swift-version 5` (the Swift 6 compiler
# otherwise rejects top-level code that uses the new concurrency rules).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ln -sfn ../../Sources/Engine "$ROOT/Tests/swift/Engine"
ENGINE_DIR="$ROOT/Sources/Engine"
TEST_FILE="$ROOT/Tests/swift/main.swift"
OUTPUT="${OUTPUT:-/tmp/wc_engine_tests}"

# SwiftPM's Package.swift references Tests/swift/Engine; create the relative
# symlink on demand.  The link is git-ignored and is not tracked, so a clean
# git clone / source archive starts without it.
LINK_DIR="$ROOT/Tests/swift/Engine"
if [[ ! -d "$LINK_DIR" ]]; then
  if [[ -e "$LINK_DIR" || -L "$LINK_DIR" ]]; then
    # Remove a stale non-directory entry (e.g. a broken symlink or file).
    rm -f "$LINK_DIR"
  fi
  ln -s ../../Sources/Engine "$LINK_DIR"
fi

resolve_swiftc() {
  if [[ -n "${SWIFT:-}" && -x "$SWIFT" ]]; then
    echo "$SWIFT"
    return 0
  fi
  if [[ "$(uname -s)" == "Darwin" ]]; then
    if xcrun --find swiftc >/dev/null 2>&1; then
      xcrun --find swiftc
      return 0
    fi
  fi
  if command -v swiftc >/dev/null 2>&1; then
    command -v swiftc
    return 0
  fi
  if [[ -x /home/user/toolchains/swift/usr/bin/swiftc ]]; then
    echo /home/user/toolchains/swift/usr/bin/swiftc
    return 0
  fi
  return 1
}

if ! SWIFTC="$(resolve_swiftc)"; then
  echo "Swift compiler not found. Set SWIFT=/path/to/swiftc" >&2
  exit 1
fi
echo "== swiftc: $SWIFTC =="
"$SWIFTC" --version 2>/dev/null | head -1 || true

# SwiftPM target path cannot escape the package root in a portable way, so the
# supported host test path is direct swiftc compilation of all Engine files.
if [ "$(uname -s)" = "Darwin" ]; then SWIFT_SDK_FLAGS=(-sdk "$(xcrun --sdk macosx --show-sdk-path)"); else SWIFT_SDK_FLAGS=(); fi
"${SWIFTC}" "${SWIFT_SDK_FLAGS[@]}" -swift-version 5 -O \
  "$ENGINE_DIR"/*.swift \
  "$TEST_FILE" \
  -o "$OUTPUT"

"$OUTPUT"
