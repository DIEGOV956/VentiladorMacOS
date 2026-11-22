#!/bin/bash
# A reproducible, offline lint gate; install tools explicitly with bootstrap_tools.sh.
set -euo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
SWIFTLINT_VERSION="0.65.1"
TOOLS_DIRECTORY="${VENTILADOR_TOOLS_DIR:-${HOME}/Library/Caches/VentiladorMacOS/tools}"

if [ "${1:-}" = "--help" ] && [ "$#" -eq 1 ]; then
    echo "Usage: bash Scripts/check_lint.sh"
    echo "Checks all Swift sources, tests and scripts with SwiftLint ${SWIFTLINT_VERSION}."
    echo "Set SWIFTLINT_BIN to an executable or VENTILADOR_TOOLS_DIR to an absolute tools directory."
    exit 0
elif [ "$#" -ne 0 ]; then
    echo "Usage: bash Scripts/check_lint.sh" >&2
    exit 64
fi

case "$TOOLS_DIRECTORY" in
    /*) ;;
    *) echo "VENTILADOR_TOOLS_DIR must be an absolute directory path." >&2; exit 64 ;;
esac

if [ -n "${SWIFTLINT_BIN:-}" ]; then
    SWIFTLINT_EXECUTABLE="$(command -v "$SWIFTLINT_BIN" || true)"
elif [ -x "${TOOLS_DIRECTORY}/swiftlint/${SWIFTLINT_VERSION}/swiftlint" ]; then
    SWIFTLINT_EXECUTABLE="${TOOLS_DIRECTORY}/swiftlint/${SWIFTLINT_VERSION}/swiftlint"
else
    SWIFTLINT_EXECUTABLE="$(command -v swiftlint || true)"
fi

if [ -z "$SWIFTLINT_EXECUTABLE" ] || [ ! -x "$SWIFTLINT_EXECUTABLE" ]; then
    echo "SwiftLint ${SWIFTLINT_VERSION} is missing. Run: bash Scripts/bootstrap_tools.sh" >&2
    echo "Alternatively set SWIFTLINT_BIN to an installed SwiftLint ${SWIFTLINT_VERSION} executable." >&2
    exit 69
fi
SWIFTLINT_EXECUTABLE="$(cd "$(dirname "$SWIFTLINT_EXECUTABLE")" && pwd -P)/$(basename "$SWIFTLINT_EXECUTABLE")"

if ! ACTUAL_VERSION="$("$SWIFTLINT_EXECUTABLE" version)"; then
    echo "Could not run SwiftLint at: ${SWIFTLINT_EXECUTABLE}" >&2
    exit 69
fi
if [ "$ACTUAL_VERSION" != "$SWIFTLINT_VERSION" ]; then
    echo "SwiftLint ${SWIFTLINT_VERSION} is required; found ${ACTUAL_VERSION}." >&2
    echo "Run bash Scripts/bootstrap_tools.sh or update SWIFTLINT_BIN." >&2
    exit 69
fi

# SourceKitten must resolve the same full Xcode toolchain used by the app's
# SwiftUI checks. A Command Line Tools-only selection can otherwise trap
# inside SwiftLint before it can report a useful diagnostic.
if [ -z "${DEVELOPER_DIR:-}" ]; then
    if [ -d "/Applications/Xcode-beta.app/Contents/Developer" ]; then
        DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"
    elif [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
        DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    else
        DEVELOPER_DIR="$(xcode-select -p 2>/dev/null || true)"
    fi
fi
export DEVELOPER_DIR
if [ -z "$DEVELOPER_DIR" ] || ! SWIFT_EXECUTABLE="$(xcrun --find swift)" || \
   [ ! -f "$(dirname "$SWIFT_EXECUTABLE")/../lib/sourcekitdInProc.framework/Versions/A/sourcekitdInProc" ]; then
    echo "SwiftLint requires Xcode with the SourceKit runtime. Set DEVELOPER_DIR to your Xcode Contents/Developer directory." >&2
    exit 69
fi

cd "$REPOSITORY_ROOT"
echo "SwiftLint ${SWIFTLINT_VERSION}: correctness and lifecycle checks"
"$SWIFTLINT_EXECUTABLE" lint --config .swiftlint.yml --strict --quiet --no-cache
