#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
WORK="$(mktemp -d /tmp/wc-c-decomp-tests.XXXXXX)"
trap 'rm -rf "${WORK}"' EXIT
XZ_INC=(-I/usr/include)
XZ_LIB=(-L/usr/lib)
if [ "$(uname -s)" = "Darwin" ] && command -v brew >/dev/null 2>&1; then
  XZ_PREFIX="$(brew --prefix xz)"
  XZ_INC=("-I${XZ_PREFIX}/include")
  XZ_LIB=("-L${XZ_PREFIX}/lib")
fi
cc -Wall -Wextra -Werror -O2 \
  "${XZ_INC[@]}" \
  -DWC_GZIP_MAX_OUTPUT_BYTES='(8ULL*1024*1024)' \
  -DWC_XZ_MAX_OUTPUT_BYTES='(8ULL*1024*1024)' \
  -I "${ROOT}/Sources/App/Services" \
  "${ROOT}/Sources/App/Services/WCZlibInflate.c" \
  "${ROOT}/Sources/App/Services/WCXZExtract.c" \
  "${SCRIPT_DIR}/test_c_decomp.c" \
  "${XZ_LIB[@]}" -lz -llzma -o "${WORK}/test_c_decomp"
"${WORK}/test_c_decomp"
