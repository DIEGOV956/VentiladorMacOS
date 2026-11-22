#!/bin/bash
# Exercise native extension assembly using compiler/tool fixtures, without registration.
set -euo pipefail
REPOSITORY_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d /tmp/VentiladorNativePackagingTest.XXXXXX)"
trap 'rm -rf "$TEST_ROOT"' EXIT
PYTHON_EXECUTABLE="$(command -v python3)"
mkdir -p "$TEST_ROOT/stubs" "$TEST_ROOT/bin" "$TEST_ROOT/source/Sources/VentiladorMacOS" \
    "$TEST_ROOT/source/Sources/VentiladorWidgets" "$TEST_ROOT/source/Sources/VentiladorAutomationCore"
printf '#!/bin/bash\nexec %q "$@"\n' "$PYTHON_EXECUTABLE" > "$TEST_ROOT/stubs/python3"
printf '#!/bin/bash\nexit 0\n' > "$TEST_ROOT/stubs/strip"
cat > "$TEST_ROOT/stubs/xcrun" <<'STUB'
#!/bin/bash
set -euo pipefail
case "$1" in
    --sdk) printf '/fixture-sdk\n' ;;
    xcodebuild) printf 'Xcode 27.3\nBuild version 27CFixture\n' ;;
    appintentsmetadataprocessor)
        if [ "${STUB_METADATA_FAIL:-0}" = 1 ]; then exit 71; fi
        module="" dependencies=""
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --output) output="$2"; shift 2 ;;
                --module-name) module="$2"; shift 2 ;;
                --static-metadata-file-list) dependencies="$2"; shift 2 ;;
                *) shift ;;
            esac
        done
        if [ "$module" != VentiladorAutomationCore ]; then
            test -s "$dependencies"
            test -s "$(cat "$dependencies")"
        fi
        mkdir -p "$output/Metadata.appintents"
        printf '{"actions":{"FixtureIntent":{},"SetNativeFanModeIntent":{}}}\n' > "$output/Metadata.appintents/extract.actionsdata"
        printf '{"version":1}\n' > "$output/Metadata.appintents/version.json"
        ;;
    *) exit 64 ;;
esac
STUB
chmod +x "$TEST_ROOT/stubs/"*
for module in VentiladorMacOS VentiladorWidgets VentiladorAutomationCore; do
    printf 'struct Fixture {}\n' > "$TEST_ROOT/source/Sources/$module/Fixture.swift"
    module_kind=p
    if [ "$module" = VentiladorAutomationCore ]; then module_kind=t; fi
    mkdir -p "$TEST_ROOT/scratch/$module-$module_kind.build/arm64"
    printf '[]\n' > "$TEST_ROOT/scratch/$module-$module_kind.build/arm64/Fixture.swiftconstvalues"
done
printf 'widget binary fixture\n' > "$TEST_ROOT/bin/VentiladorWidgets"

run_case() {
    local name="$1" team="$2" expected="$3" status=0
    local app="$TEST_ROOT/$name/VentiladorMacOS.app" work="$TEST_ROOT/$name/work"
    mkdir -p "$app/Contents/Resources"
    "$PYTHON_EXECUTABLE" - "$app/Contents/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "wb") as stream:
    plistlib.dump({"CFBundleIdentifier": "com.teamstat.VentiladorMacOS"}, stream)
PY
    env PATH="$TEST_ROOT/stubs:/usr/bin:/bin" DEVELOPER_DIR=/fixture-developer \
        STUB_METADATA_FAIL="${STUB_METADATA_FAIL:-0}" \
        bash "$REPOSITORY_ROOT/Scripts/package_native_extensions.sh" \
        "$app" "$TEST_ROOT/bin" "$TEST_ROOT/scratch" "$TEST_ROOT/source" "$work" 8.5.0 850 "$team" \
        > "$TEST_ROOT/$name.log" 2>&1 || status=$?
    if [ "$expected" = failure ]; then
        if [ "$status" -eq 0 ]; then cat "$TEST_ROOT/$name.log"; exit 1; fi
    else
        if [ "$status" -ne 0 ]; then cat "$TEST_ROOT/$name.log"; exit "$status"; fi
        "$PYTHON_EXECUTABLE" - "$app" "$work" "$team" <<'PY'
import json, pathlib, plistlib, sys
app, work = map(pathlib.Path, sys.argv[1:3])
team = sys.argv[3]
widget = app / "Contents/PlugIns/VentiladorWidgets.appex"
def read(path):
    with path.open("rb") as stream:
        return plistlib.load(stream)
info, extension = [read(bundle / "Contents/Info.plist") for bundle in (app, widget)]
assert extension["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension"
assert extension["CFBundleShortVersionString"] == "8.5.0"
assert extension["CFBundleVersion"] == "850"
group = team + ".com.teamstat.VentiladorMacOS.shared" if team else None
assert info.get("VentiladorAppGroupIdentifier") == group == extension.get("VentiladorAppGroupIdentifier")
assert info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] == ["ventilador"]
assert read(work / "widget.entitlements")["com.apple.security.app-sandbox"] is True
for name in ("app.entitlements", "widget.entitlements"):
    assert read(work / name).get("com.apple.security.application-groups", []) == ([group] if group else [])
for bundle in (app, widget):
    metadata = bundle / "Contents/Resources/Metadata.appintents"
    assert json.loads((metadata / "extract.actionsdata").read_text())["actions"]
    assert "SetNativeFanModeIntent" in json.loads((metadata / "extract.actionsdata").read_text())["actions"]
    assert (metadata / "version.json").is_file()
assert (widget / "Contents/MacOS/VentiladorWidgets").stat().st_mode & 0o111
PY
    fi
    printf 'Native packaging fixture passed: %s\n' "$name"
}
run_case community "" success
run_case developer TEAMID success
run_case invalid-team 'bad-team' failure
STUB_METADATA_FAIL=1 run_case metadata-failure "" failure
mv "$TEST_ROOT/bin/VentiladorWidgets" "$TEST_ROOT/bin/saved-widget"
run_case missing-widget "" failure
mv "$TEST_ROOT/bin/saved-widget" "$TEST_ROOT/bin/VentiladorWidgets"
mv "$TEST_ROOT/scratch/VentiladorAutomationCore-t.build/arm64/Fixture.swiftconstvalues" "$TEST_ROOT/saved-shared-constants"
run_case missing-shared-metadata "" failure
mv "$TEST_ROOT/saved-shared-constants" "$TEST_ROOT/scratch/VentiladorAutomationCore-t.build/arm64/Fixture.swiftconstvalues"
rm "$TEST_ROOT/scratch/VentiladorMacOS-p.build/arm64/Fixture.swiftconstvalues"
run_case missing-compiler-metadata "" failure
