#!/bin/bash
# Runs all tests outside iCloud so File Provider metadata cannot break codesign.

set -euo pipefail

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

SDK_VERSION="$(xcrun --sdk "${SDKROOT:-macosx}" --show-sdk-version)"
if ! [[ "$SDK_VERSION" =~ ^([0-9]+)\.([0-9]+)(\.[0-9]+)?$ ]] || \
   [ "${BASH_REMATCH[1]:-0}" -lt 27 ] || \
   { [ "${BASH_REMATCH[1]:-0}" -eq 27 ] && [ "${BASH_REMATCH[2]:-0}" -lt 3 ]; }; then
    echo "❌ macOS SDK 27.3 or later required; active SDK is $SDK_VERSION"
    exit 1
fi

# SwiftUI property-wrapper macros are provided by Xcode's host toolchain. A
# Command Line Tools-only environment cannot compile the app test target; fail
# before SwiftPM emits one misleading error for every @State declaration.
SWIFT_UI_MACRO_PLUGIN=""
for candidate in \
    "${DEVELOPER_DIR}/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" \
    "${DEVELOPER_DIR}/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" \
    "${DEVELOPER_DIR}/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" \
    "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib"; do
    if [ -f "$candidate" ]; then
        SWIFT_UI_MACRO_PLUGIN="$candidate"
        break
    fi
done
if [ -z "$SWIFT_UI_MACRO_PLUGIN" ]; then
    echo "❌ SwiftUI macro plugin is unavailable. Install Xcode 27 and select it with xcode-select before running stability tests."
    exit 1
fi

MODE="${1:-standard}"
SWIFT_BUILD_JOBS="${VENTILADOR_BUILD_JOBS:-$(sysctl -n hw.logicalcpu 2>/dev/null || printf '1')}"
if ! [[ "$SWIFT_BUILD_JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo "VENTILADOR_BUILD_JOBS must be a positive integer"
    exit 64
fi
SCRATCH="$(mktemp -d "/tmp/VentiladorMacOSTests-${MODE}.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

arguments=(
    test
    --jobs "$SWIFT_BUILD_JOBS"
    --disable-sandbox
    --scratch-path "$SCRATCH"
    -Xswiftc -load-plugin-library -Xswiftc "$SWIFT_UI_MACRO_PLUGIN"
    -Xswiftc -strict-concurrency=complete
    -Xswiftc -warn-concurrency
    -Xswiftc -warnings-as-errors
)

if [ "$MODE" = "tsan" ]; then
    arguments+=(--sanitize=thread)
elif [ "$MODE" != "standard" ] && [ "$MODE" != "performance" ]; then
    echo "Usage: $0 [standard|tsan|performance]"
    exit 64
fi

xcrun swift "${arguments[@]}"
rm -rf "$SCRATCH"

if [ "$MODE" = "performance" ]; then
    PERFORMANCE_ROOT="$(mktemp -d "/tmp/VentiladorMacOSPerformance.XXXXXX")"
    PERFORMANCE_SCRATCH="$PERFORMANCE_ROOT/swift"
    PERFORMANCE_LOG="$PERFORMANCE_ROOT/preview.log"
    PERFORMANCE_SAMPLES="$PERFORMANCE_ROOT/preview.cpu"
    PERFORMANCE_PID=""

    cleanup_performance_process() {
        if [ -n "$PERFORMANCE_PID" ] && kill -0 "$PERFORMANCE_PID" 2>/dev/null; then
            kill -TERM "$PERFORMANCE_PID" 2>/dev/null || true
            for _ in $(seq 1 20); do
                if ! kill -0 "$PERFORMANCE_PID" 2>/dev/null; then
                    break
                fi
                sleep 0.1
            done
            if kill -0 "$PERFORMANCE_PID" 2>/dev/null; then
                kill -KILL "$PERFORMANCE_PID" 2>/dev/null || true
            fi
            wait "$PERFORMANCE_PID" 2>/dev/null || true
        fi
        rm -rf "$PERFORMANCE_ROOT"
    }
    trap cleanup_performance_process EXIT

    # Exercise actual forecasting/inference in Release before checking the
    # idle preview budget. Synthetic inputs keep this independent of the SMC
    # and the user's learning profiles.
    VENTILADOR_BENCHMARKS=1 xcrun swift test -c release --jobs "$SWIFT_BUILD_JOBS" \
        --disable-sandbox --scratch-path "$PERFORMANCE_SCRATCH" \
        --filter 'LocalPerformanceBenchmarks|RuntimeAggregationBenchmarks|NeuralInferenceEfficiencyTests' \
        -Xswiftc -load-plugin-library -Xswiftc "$SWIFT_UI_MACRO_PLUGIN" \
        -Xswiftc -strict-concurrency=complete \
        -Xswiftc -warn-concurrency \
        -Xswiftc -warnings-as-errors
    PERFORMANCE_BIN_DIR="$(xcrun swift build -c release --scratch-path "$PERFORMANCE_SCRATCH" --show-bin-path)"
    PERFORMANCE_BINARY="$PERFORMANCE_BIN_DIR/VentiladorMacOS"
    "$PERFORMANCE_BINARY" --ui-preview >"$PERFORMANCE_LOG" 2>&1 &
    PERFORMANCE_PID=$!

    sleep 4
    for _ in $(seq 1 12); do
        if ! kill -0 "$PERFORMANCE_PID" 2>/dev/null; then
            echo "❌ UI preview exited before performance sampling completed"
            exit 1
        fi
        ps -p "$PERFORMANCE_PID" -o %cpu= | tr -d ' ' >> "$PERFORMANCE_SAMPLES"
        sleep 1
    done

    PERFORMANCE_MEAN="$(awk '{ total += $1; count += 1 } END { if (count == 0) print 999; else printf "%.3f", total / count }' "$PERFORMANCE_SAMPLES")"
    PERFORMANCE_PEAK="$(awk 'BEGIN { peak = 0 } { if ($1 > peak) peak = $1 } END { printf "%.3f", peak }' "$PERFORMANCE_SAMPLES")"
    awk -v mean="$PERFORMANCE_MEAN" -v peak="$PERFORMANCE_PEAK" 'BEGIN { exit !(mean <= 1.0 && peak <= 3.0) }' || {
        echo "❌ Hidden preview CPU regression: mean ${PERFORMANCE_MEAN}% · peak ${PERFORMANCE_PEAK}%"
        exit 1
    }
    echo "✅ Hidden preview CPU budget: mean ${PERFORMANCE_MEAN}% · peak ${PERFORMANCE_PEAK}%"

    cleanup_performance_process
    trap - EXIT
fi
