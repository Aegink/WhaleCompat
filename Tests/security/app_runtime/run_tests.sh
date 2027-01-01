#!/usr/bin/env bash
# 安全收尾 app_runtime 纯 Foundation 测试。
# 仅编译 SafetyPolicy.swift + SafetyPolicyExtra.swift + 本目录 main.swift，
# 不依赖 UIKit / AppPaths / 工程内其它类型，可在 Linux Swift 6 真实编译运行。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"

SWIFTC="${SWIFTC:-}"
if [ -z "${SWIFTC}" ]; then
  if [ -x /home/user/toolchains/swift/usr/bin/swiftc ]; then
    SWIFTC=/home/user/toolchains/swift/usr/bin/swiftc
  elif command -v swiftc >/dev/null 2>&1; then
    SWIFTC="$(command -v swiftc)"
  else
    echo "ERROR: 找不到 swiftc（期望 /home/user/toolchains/swift/usr/bin/swiftc）" >&2
    exit 1
  fi
fi

# 临时构建/运行目录放在测试目录下，避免 /tmp 被定期清理；退出时清理。
BUILD_DIR="$(mktemp -d "${SCRIPT_DIR}/.run.XXXXXX")"
trap 'rm -rf "${BUILD_DIR}"' EXIT
export TMPDIR="${BUILD_DIR}"

echo "==> swiftc: ${SWIFTC}"
if [ "$(uname -s)" = "Darwin" ]; then SWIFT_SDK_FLAGS=(-sdk "$(xcrun --sdk macosx --show-sdk-path)"); else SWIFT_SDK_FLAGS=(); fi
"${SWIFTC}" "${SWIFT_SDK_FLAGS[@]}" -swift-version 5 \
  "${ROOT}/Sources/App/Services/SafetyPolicy.swift" \
  "${ROOT}/Sources/App/Services/SafetyPolicyExtra.swift" \
  "${SCRIPT_DIR}/main.swift" \
  -o "${BUILD_DIR}/app_runtime_tests"

echo "==> 运行安全解包/决策测试"
"${BUILD_DIR}/app_runtime_tests"

echo "==> 静态核查（ConversionCoordinator / EnginePackRuntime / 视图文案）"
python3 "${SCRIPT_DIR}/static_checks.py"

echo "==> app_runtime 全部通过"
