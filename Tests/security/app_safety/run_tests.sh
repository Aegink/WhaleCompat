#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
SWIFTC="${SWIFTC:-swiftc}"
if ! command -v "${SWIFTC}" >/dev/null 2>&1; then
  if [ -x /home/user/toolchains/swift/usr/bin/swiftc ]; then
    SWIFTC=/home/user/toolchains/swift/usr/bin/swiftc
  elif [ -x "$(xcrun --find swiftc 2>/dev/null || true)" ]; then
    SWIFTC="$(xcrun --find swiftc)"
  else
    echo "swiftc not found" >&2
    exit 1
  fi
fi
WORK="$(mktemp -d /tmp/wc-app-safety-tests.XXXXXX)"
trap 'rm -rf "${WORK}"' EXIT
"${SWIFTC}" -swift-version 5 \
  "${ROOT}/Sources/App/Services/SafetyPolicy.swift" \
  "${SCRIPT_DIR}/main.swift" \
  -o "${WORK}/app_safety_tests"
"${WORK}/app_safety_tests"
