#!/usr/bin/env bash
# Run RootBridge host checks on Linux and macOS:
#   1. pure Foundation Swift logic tests
#   2. Python script/static/vendor dry-run tests
#
# Objective-C / iOS cross-compilation is NOT done here.  The real
# install-helper is built by Scripts/build.sh (which needs the iPhoneOS SDK,
# the vendored ChOma libcrypto.a and private frameworks).  On macOS CI the
# full build.sh --no-bundled-engine step covers that link; this script only
# runs host-side logic and Python unit tests.

set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)
WORK_DIR=$(mktemp -d -t wc-rootbridge-tests.XXXXXX)
trap 'rm -rf "$WORK_DIR"' EXIT

resolve_swiftc() {
  if [[ -n "${SWIFTC:-}" && -x "$SWIFTC" ]]; then
    echo "$SWIFTC"
    return 0
  fi
  if [[ "$(uname -s)" == "Darwin" ]] && xcrun --find swiftc >/dev/null 2>&1; then
    xcrun --find swiftc
    return 0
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

echo "== Swift logic tests =="
if SWIFTC="$(resolve_swiftc)"; then
  echo "swiftc: $SWIFTC"
  if [ "$(uname -s)" = "Darwin" ]; then SWIFT_SDK_FLAGS=(-sdk "$(xcrun --sdk macosx --show-sdk-path)"); else SWIFT_SDK_FLAGS=(); fi
"${SWIFTC}" "${SWIFT_SDK_FLAGS[@]}" -swift-version 5 -O \
      "$PROJECT_ROOT/Sources/RootBridge/InstallCommandLogic.swift" \
      "$SCRIPT_DIR/main.swift" \
      -o "$WORK_DIR/rootbridge-logic-tests"
  "$WORK_DIR/rootbridge-logic-tests"
else
  echo "[rootbridge] note: no Swift compiler available; skipping Swift logic tests"
fi

echo
echo "== Python/static/vendor tests =="
python3 -m unittest discover -s "$SCRIPT_DIR" -p 'test_*.py' -v

if [[ "$(uname -s)" == "Darwin" ]]; then
  echo
  echo "[rootbridge] note: install-helper iOS cross-link is covered by"
  echo "             'bash Scripts/build.sh --release --no-bundled-engine'."
fi

echo
echo "ALL ROOTBRIDGE HOST CHECKS PASSED"
