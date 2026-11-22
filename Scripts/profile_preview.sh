#!/bin/bash
# Reproducible Instruments capture using only synthetic, hardware-isolated data.
set -euo pipefail
umask 077

REPOSITORY_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
PROFILE_BINARY=""
PROFILE_TEMPLATE="Time Profiler"
PROFILE_SECONDS=12
PROFILE_OUTPUT=""
PROFILE_VIEW="Sensores"
PROFILE_BUILD_ROOT=""

usage() {
    cat <<'USAGE'
Usage: bash Scripts/profile_preview.sh [options]
  --binary PATH       Profile an existing Release executable; otherwise build it.
  --template NAME     Time Profiler (default), SwiftUI or Swift Concurrency.
  --seconds N         Recording duration, from 1 to 60 seconds (default: 12).
  --view NAME         sensors (default), history or physical.
  --output DIRECTORY  New output directory; defaults to a private /tmp directory.

Always launches with --ui-preview. No SMC/helper or personal learning data is used.
The trace and exported tables stay local; this command does not upload anything.
USAGE
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --binary|--template|--seconds|--view|--output)
            if [ "$#" -lt 2 ]; then usage >&2; exit 64; fi
            case "$1" in
                --binary) PROFILE_BINARY="$2" ;;
                --template) PROFILE_TEMPLATE="$2" ;;
                --seconds) PROFILE_SECONDS="$2" ;;
                --output) PROFILE_OUTPUT="$2" ;;
                --view)
                    case "$2" in
                        sensors) PROFILE_VIEW="Sensores" ;;
                        history) PROFILE_VIEW="Historial" ;;
                        physical) PROFILE_VIEW="Mapa físico" ;;
                        *) usage >&2; exit 64 ;;
                    esac ;;
            esac
            shift 2 ;;
        *) usage >&2; exit 64 ;;
    esac
done

case "$PROFILE_TEMPLATE" in
    'Time Profiler'|'SwiftUI'|'Swift Concurrency') ;;
    *) echo "Unsupported Instruments template: $PROFILE_TEMPLATE" >&2; exit 64 ;;
esac
if ! [[ "$PROFILE_SECONDS" =~ ^[1-9][0-9]?$ ]] || [ "$PROFILE_SECONDS" -gt 60 ]; then
    echo "--seconds must be an integer from 1 to 60." >&2
    exit 64
fi
if [ -n "$PROFILE_BINARY" ] && [ ! -x "$PROFILE_BINARY" ]; then
    echo "--binary must point to an executable Release build." >&2
    exit 64
fi
if [ -n "$PROFILE_OUTPUT" ] && [ -e "$PROFILE_OUTPUT" ]; then
    echo "--output must be a new directory; existing captures are never replaced." >&2
    exit 64
fi

if [ -z "${DEVELOPER_DIR:-}" ]; then
    if [ -d "/Applications/Xcode-beta.app/Contents/Developer" ]; then
        DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"
    elif [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
        DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    else
        DEVELOPER_DIR="$(xcode-select -p)"
    fi
fi
export DEVELOPER_DIR
xcrun --find xctrace >/dev/null

cleanup() {
    if [ -n "$PROFILE_BUILD_ROOT" ]; then rm -rf "$PROFILE_BUILD_ROOT"; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [ -z "$PROFILE_BINARY" ]; then
    PROFILE_JOBS="${VENTILADOR_BUILD_JOBS:-$(sysctl -n hw.logicalcpu)}"
    if ! [[ "$PROFILE_JOBS" =~ ^[1-9][0-9]*$ ]]; then
        echo "VENTILADOR_BUILD_JOBS must be a positive integer." >&2
        exit 64
    fi
    PROFILE_MACRO_PLUGIN=""
    for candidate in \
        "$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" \
        "$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib"; do
        if [ -f "$candidate" ]; then PROFILE_MACRO_PLUGIN="$candidate"; break; fi
    done
    if [ -z "$PROFILE_MACRO_PLUGIN" ]; then
        echo "Xcode 27 with the SwiftUI macro plugin is required." >&2
        exit 69
    fi
    PROFILE_BUILD_ROOT="$(mktemp -d /tmp/VentiladorProfileBuild.XXXXXX)"
    (
        cd "$REPOSITORY_ROOT"
        xcrun swift build -c release --product VentiladorMacOS --jobs "$PROFILE_JOBS" \
            --disable-sandbox --scratch-path "$PROFILE_BUILD_ROOT" \
            -Xswiftc -load-plugin-library -Xswiftc "$PROFILE_MACRO_PLUGIN" \
            -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
    )
    PROFILE_BINARY="$(cd "$REPOSITORY_ROOT" && xcrun swift build -c release \
        --scratch-path "$PROFILE_BUILD_ROOT" --show-bin-path)/VentiladorMacOS"
else
    PROFILE_BINARY="$(cd "$(dirname "$PROFILE_BINARY")" && pwd -P)/$(basename "$PROFILE_BINARY")"
fi

if [ -z "$PROFILE_OUTPUT" ]; then
    PROFILE_OUTPUT="$(mktemp -d /tmp/VentiladorProfile.XXXXXX)"
else
    mkdir -p "$(dirname "$PROFILE_OUTPUT")"
    mkdir "$PROFILE_OUTPUT"
fi
PROFILE_OUTPUT="$(cd "$PROFILE_OUTPUT" && pwd -P)"

PROFILE_RECORD_STATUS=0
xcrun xctrace record --template "$PROFILE_TEMPLATE" --time-limit "${PROFILE_SECONDS}s" \
    --output "$PROFILE_OUTPUT/preview.trace" --target-stdout "$PROFILE_OUTPUT/preview.log" \
    --launch -- "$PROFILE_BINARY" --ui-preview --open-dashboard \
    -hasSeenWelcome YES -dashboardSelectedTab "$PROFILE_VIEW" -appLanguage en || PROFILE_RECORD_STATUS=$?
if [ "$PROFILE_RECORD_STATUS" -ne 0 ] && [ "$PROFILE_RECORD_STATUS" -ne 54 ]; then
    echo "Instruments recording failed with status $PROFILE_RECORD_STATUS." >&2
    exit "$PROFILE_RECORD_STATUS"
fi
xcrun xctrace export --input "$PROFILE_OUTPUT/preview.trace" --toc \
    --output "$PROFILE_OUTPUT/tables.xml"
# Some xctrace versions report their stop signal as status 54 even after
# saving a complete time-limited run. Validate completion for both statuses;
# early app exits and interrupts must not look like full captures.
PROFILE_END_REASON="$(/usr/bin/xmllint --xpath \
    'string(/trace-toc/run[@number="1"]/info/summary/end-reason)' "$PROFILE_OUTPUT/tables.xml")"
if [ "$PROFILE_END_REASON" != 'Time limit reached' ]; then
    echo "Instruments stopped before the requested recording completed: $PROFILE_END_REASON" >&2
    if [ "$PROFILE_RECORD_STATUS" -ne 0 ]; then exit "$PROFILE_RECORD_STATUS"; fi
    exit 65
fi
if [ "$PROFILE_RECORD_STATUS" -eq 54 ]; then
    echo "Verified completed time-limited recording after xctrace status 54."
fi
if [ "$PROFILE_TEMPLATE" = 'Time Profiler' ]; then
    xcrun xctrace export --input "$PROFILE_OUTPUT/preview.trace" \
        --xpath '/trace-toc/run[@number="1"]/data/table[@schema="potential-hangs"]' \
        --output "$PROFILE_OUTPUT/hangs.xml"
fi
echo "Instruments capture: $PROFILE_OUTPUT/preview.trace"
