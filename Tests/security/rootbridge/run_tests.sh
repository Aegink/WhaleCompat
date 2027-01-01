#!/usr/bin/env bash
#
# Security tests for the install-helper argv allowlist and RootBridge
# privilege minimization.  Run with:
#
#   bash Tests/security/rootbridge/run_tests.sh
#
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PROJECT_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/../../.." && pwd)
WORK_DIR=$(mktemp -d /tmp/wc-sec-rb-tests.XXXXXX)
trap 'rm -rf "$WORK_DIR"' EXIT
mkdir -p "$WORK_DIR"

CC_BIN="${CC:-cc}"
if ! command -v "$CC_BIN" >/dev/null 2>&1; then
  if command -v clang >/dev/null 2>&1; then
    CC_BIN=clang
  else
    echo "error: no C compiler found (cc/clang)" >&2
    exit 1
  fi
fi

SWIFTC_BIN="${SWIFTC:-}"
if [[ -z "$SWIFTC_BIN" ]]; then
  if [[ -x /home/user/toolchains/swift/usr/bin/swiftc ]]; then
    SWIFTC_BIN=/home/user/toolchains/swift/usr/bin/swiftc
  elif command -v swiftc >/dev/null 2>&1; then
    SWIFTC_BIN=$(command -v swiftc)
  else
    echo "error: swiftc not found; set SWIFTC=/path/to/swiftc" >&2
    exit 1
  fi
fi

echo "== C allowlist unit tests =="
"$CC_BIN" -std=c11 -Wall -Wextra -Werror \
  "$SCRIPT_DIR/wc_filter_test.c" \
  -o "$WORK_DIR/wc_filter_test"
"$WORK_DIR/wc_filter_test" --self-test

echo
echo "== Swift constructor/C filter cross-validation =="
if [ "$(uname -s)" = "Darwin" ]; then SWIFT_SDK_FLAGS=(-sdk "$(xcrun --sdk macosx --show-sdk-path)"); else SWIFT_SDK_FLAGS=(); fi
  "${SWIFTC_BIN}" "${SWIFT_SDK_FLAGS[@]}" -swift-version 5 -O \
  "$PROJECT_ROOT/Sources/RootBridge/InstallCommandLogic.swift" \
  "$SCRIPT_DIR/main.swift" \
  -o "$WORK_DIR/cross_validation"
"$WORK_DIR/cross_validation" "$WORK_DIR/wc_filter_test"

echo
echo "ALL SECURITY TESTS PASSED"
