#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
WORK="$(mktemp -d /tmp/wc-c-decomp-tests.XXXXXX)"
trap 'rm -rf "${WORK}"' EXIT
cc -Wall -Wextra -Werror -O2 \
  -DWC_GZIP_MAX_OUTPUT_BYTES='(8ULL*1024*1024)' \
  -DWC_XZ_MAX_OUTPUT_BYTES='(8ULL*1024*1024)' \
  -I "${ROOT}/Sources/App/Services" \
  "${ROOT}/Sources/App/Services/WCZlibInflate.c" \
  "${ROOT}/Sources/App/Services/WCXZExtract.c" \
  "${SCRIPT_DIR}/test_c_decomp.c" \
  -lz -llzma -o "${WORK}/test_c_decomp"
"${WORK}/test_c_decomp"
