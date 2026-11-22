#!/bin/bash
# Black-box fixtures for xctrace completion handling; never starts an app.
set -euo pipefail
REPOSITORY_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
FIXTURE_ROOT="$(mktemp -d /tmp/VentiladorProfileCaptureTests.XXXXXX)"
trap 'rm -rf "$FIXTURE_ROOT"' EXIT
mkdir "$FIXTURE_ROOT/bin"
cat > "$FIXTURE_ROOT/bin/xcrun" <<'FIXTURE'
#!/bin/bash
set -euo pipefail
if [ "${1:-}" = '--find' ]; then echo /usr/bin/true; exit 0; fi
shift
operation="$1"
shift
output=""
input=""
simulation=false
while [ "$#" -gt 0 ]; do
    case "$1" in
        --output) output="$2"; shift 2 ;;
        --input) input="$2"; shift 2 ;;
        --ui-preview) simulation=true; shift ;;
        *) shift ;;
    esac
done
if [ "$operation" = record ]; then
    [ "$simulation" = true ] || exit 91
    if [ "$PROFILE_FIXTURE_MODE" != missing ]; then mkdir "$output"; fi
    exit "$PROFILE_FIXTURE_STATUS"
fi
if [ "$operation" = export ]; then
    [ -d "$input" ] || exit 92
    if [ "$PROFILE_FIXTURE_MODE" = interrupted ]; then reason='User stopped'; else reason='Time limit reached'; fi
    cat > "$output" <<XML
<trace-toc><run number="1"><info><summary><end-reason>$reason</end-reason></summary></info></run></trace-toc>
XML
    exit 0
fi
exit 93
FIXTURE
chmod 755 "$FIXTURE_ROOT/bin/xcrun"

run_case() {
    local name="$1" status="$2" mode="$3" expected="$4" actual=0
    PATH="$FIXTURE_ROOT/bin:$PATH" DEVELOPER_DIR=/fixture/Xcode \
        PROFILE_FIXTURE_STATUS="$status" PROFILE_FIXTURE_MODE="$mode" \
        bash "$REPOSITORY_ROOT/Scripts/profile_preview.sh" --binary /bin/sh \
        --seconds 1 --output "$FIXTURE_ROOT/capture $name" > "$FIXTURE_ROOT/$name.log" 2>&1 || actual=$?
    if [ "$actual" -ne "$expected" ]; then
        cat "$FIXTURE_ROOT/$name.log" >&2
        echo "$name: expected status $expected, got $actual" >&2
        exit 1
    fi
    if [ "$expected" -eq 0 ]; then
        test -f "$FIXTURE_ROOT/capture $name/hangs.xml"
    fi
    echo "Profile fixture passed: $name"
}
run_case normal 0 complete 0
run_case completed-stop-signal 54 complete 0
run_case interrupted 54 interrupted 54
run_case early-exit 0 interrupted 65
run_case missing-trace 54 missing 92
run_case actual-failure 1 complete 1
