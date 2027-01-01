#!/bin/bash
# Convenience wrapper for the RootHelper vendor + build Python scripts.
#
# Usage:
#   ./build_install_helper.sh --src /path/to/TrollStore
#   ./build_install_helper.sh --fetch
#   ./build_install_helper.sh --src /path/to/TrollStore --dry-run
#
# Arguments are forwarded to vendor_roothelper.py and/or build_install_helper.py.
# The script does not modify the upstream source tree.

set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/../../.." && pwd)
VENDOR_DIR="$PROJECT_ROOT/Vendor/TrollStore"
BUILD_SCRIPT="$PROJECT_ROOT/Scripts/roothelper/build_install_helper.py"
VENDOR_SCRIPT="$PROJECT_ROOT/Scripts/roothelper/vendor_roothelper.py"
OUTPUT="$PROJECT_ROOT/build/install-helper"

PYTHON="${PYTHON:-python3}"

VENDOR_ARGS=()
BUILD_ARGS=()
HAS_VENDOR_SRC=0
HAS_FETCH=0
HAS_DRY_RUN=0

while [ $# -gt 0 ]; do
    case "$1" in
        --src|--sha256|--choma-src|--choma-commit)
            option="$1"
            VENDOR_ARGS+=("$option")
            shift
            VENDOR_ARGS+=("$1")
            if [ "$option" = "--src" ]; then HAS_VENDOR_SRC=1; fi
            ;;
        --fetch|--fetch-choma)
            VENDOR_ARGS+=("$1")
            if [ "$1" = "--fetch" ]; then HAS_FETCH=1; fi
            ;;
        --dry-run)
            BUILD_ARGS+=("$1")
            HAS_DRY_RUN=1
            ;;
        *)
            BUILD_ARGS+=("$1")
            ;;
    esac
    shift
done

if [ ! -f "$VENDOR_DIR/RootHelper/main.m" ]; then
    if [ "$HAS_VENDOR_SRC" -eq 0 ] && [ "$HAS_FETCH" -eq 0 ]; then
        echo "Vendor directory missing: $VENDOR_DIR" >&2
        echo "Pass --src /path/to/TrollStore or --fetch, or run vendor_roothelper.py first." >&2
        exit 2
    fi
    "$PYTHON" "$VENDOR_SCRIPT" --output "$VENDOR_DIR" "${VENDOR_ARGS[@]}"
fi

exec "$PYTHON" "$BUILD_SCRIPT" \
    --vendor "$VENDOR_DIR" \
    --output "$OUTPUT" \
    "${BUILD_ARGS[@]}"
