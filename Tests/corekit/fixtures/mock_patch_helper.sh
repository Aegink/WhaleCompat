#!/bin/sh
# Test double for the optional Encore/patch-helper executable.
# Usage: convert <input.ipa> <output.ipa> --engine-dir <dir> --json
set -eu
input=""
output=""
while [ $# -gt 0 ]; do
    case "$1" in
        convert) shift ;;
        --engine-dir) shift 2 ;;
        --json) shift ;;
        *)
            if [ -z "$input" ]; then input="$1"; else output="$1"; fi
            shift
            ;;
    esac
done
cp "$input" "$output"
printf '%s\n' '{"event":"done","stage":"convert","message":"mock patch helper completed"}'
