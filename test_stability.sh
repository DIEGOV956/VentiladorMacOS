#!/bin/bash
# Runs all tests outside iCloud so File Provider metadata cannot break codesign.

set -euo pipefail

if [ -z "${DEVELOPER_DIR:-}" ]; then
    if [ -d "/Applications/Xcode-beta.app/Contents/Developer" ]; then
        DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"
    else
        DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    fi
fi
export DEVELOPER_DIR

MODE="${1:-standard}"
SCRATCH="/tmp/VentiladorMacOSTests-${MODE}"
rm -rf "$SCRATCH"

arguments=(
    test
    --scratch-path "$SCRATCH"
    -Xswiftc -strict-concurrency=complete
    -Xswiftc -warn-concurrency
)

if [ "$MODE" = "tsan" ]; then
    arguments+=(--sanitize=thread)
elif [ "$MODE" != "standard" ]; then
    echo "Usage: $0 [standard|tsan]"
    exit 64
fi

xcrun swift "${arguments[@]}"
rm -rf "$SCRATCH"
