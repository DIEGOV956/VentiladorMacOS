#!/bin/bash
# Exercises publication failures without building, signing, or mounting a DMG.
set -euo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/VentiladorReleasePublicationTest.XXXXXX")"
TEST_ROOT="$(cd "$TEST_ROOT" && pwd -P)"
trap 'rm -rf "$TEST_ROOT"' EXIT
TEST_PROJECT="$TEST_ROOT/project"
STUB_BIN="$TEST_ROOT/stubs"
PYTHON_EXECUTABLE="$(command -v python3)"
mkdir -p "$TEST_PROJECT/Scripts" "$TEST_PROJECT/Assets" "$STUB_BIN" "$TEST_ROOT/products" "$TEST_ROOT/tmp"
mkdir -p "$TEST_PROJECT/Assets/CoreAI/ThermalShadow.aimodel"
printf 'fixture\n' > "$TEST_PROJECT/Assets/CoreAI/ThermalShadow.aimodel/main.mlirb"
mkdir -p "$TEST_ROOT/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
mkdir -p "$TEST_ROOT/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
touch "$TEST_ROOT/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib"
printf '#!/bin/bash\nexec %q "$@"\n' "$PYTHON_EXECUTABLE" > "$STUB_BIN/python3"
cp "$REPOSITORY_ROOT/build_dmg.sh" "$TEST_PROJECT/build_dmg.sh"
cp "$REPOSITORY_ROOT/Scripts/verify_signing_team.sh" "$TEST_PROJECT/Scripts/verify_signing_team.sh"
cp "$REPOSITORY_ROOT/Scripts/verify_resource_privacy.sh" "$TEST_PROJECT/Scripts/verify_resource_privacy.sh"
cat > "$TEST_PROJECT/Scripts/package_native_extensions.sh" <<'STUB'
#!/bin/bash
set -euo pipefail
widget="$1/Contents/PlugIns/VentiladorWidgets.appex"
mkdir -p "$widget/Contents/MacOS" "$5"
printf 'Fixture widget executable\n' > "$widget/Contents/MacOS/VentiladorWidgets"
printf '<plist version="1.0"><dict/></plist>\n' > "$widget/Contents/Info.plist"
printf '<plist version="1.0"><dict/></plist>\n' > "$5/app.entitlements"
printf '<plist version="1.0"><dict/></plist>\n' > "$5/widget.entitlements"
STUB
printf 'Fixture installation guide\n' > "$TEST_PROJECT/INSTALL.md"
mkdir -p "$TEST_PROJECT/Perfiles de Aprendizaje"
printf '{"privateFixture":true}\n' > "$TEST_PROJECT/Perfiles de Aprendizaje/neural_weights.json"
printf '{"privateFixture":true}\n' > "$TEST_PROJECT/Perfiles de Aprendizaje/learning_profiles.json"
printf '[{"privateFixture":true,"isBuiltIn":false}]\n' > "$TEST_PROJECT/Perfiles de Aprendizaje/fan_profiles.json"
printf '{"privateFixture":true}\n' > "$TEST_PROJECT/Perfiles de Aprendizaje/fan_profiles.json.backup"
printf 'Fixture signing key\n' > "$TEST_ROOT/update.key"

cat > "$STUB_BIN/xcrun" <<'STUB'
#!/bin/bash
set -euo pipefail
case "$1" in
    --sdk)
        case "$3" in
            --show-sdk-path) printf '%s\n' "$SDKROOT" ;;
            --show-sdk-version) printf '27.3\n' ;;
            *) exit 64 ;;
        esac
        ;;
    swift)
        for argument in "$@"; do
            if [ "$argument" = "--show-bin-path" ]; then
                printf '%s\n' "$STUB_PRODUCTS"
                exit 0
            fi
        done
        [[ " $* " == *" --sdk $SDKROOT "* ]]
        [[ " $* " == *' -Xlinker -platform_version -Xlinker macos -Xlinker 27.0 -Xlinker 27.3 '* ]]
        printf 'Fixture main executable\n' > "$STUB_PRODUCTS/VentiladorMacOS"
        printf 'Fixture helper executable\n' > "$STUB_PRODUCTS/VentiladorSMCHelper"
        cat > "$STUB_PRODUCTS/VentiladorUpdateSigner" <<'SIGNER'
#!/bin/bash
set -euo pipefail
case "$1" in
    public) printf 'FixturePublicKey\n' ;;
    create)
        if [ "$STUB_FAIL_STAGE" = "manifest" ]; then
            printf 'manifest' > "$STUB_PROJECT/failure-stage"
            exit 71
        fi
        printf '{"signature":"new signed manifest"}\n' > "$3"
        ;;
    *) exit 64 ;;
esac
SIGNER
        chmod +x "$STUB_PRODUCTS/VentiladorUpdateSigner"
        ;;
    notarytool)
        if [ "$STUB_FAIL_STAGE" = "notary" ]; then
            printf 'notary' > "$STUB_PROJECT/failure-stage"
            exit 71
        fi
        ;;
    stapler) : ;;
    vtool)
        [ "$2" = "-show-build" ]
        command=LC_BUILD_VERSION platform=MACOS minimum=27.0 sdk=27.3
        case "${STUB_MACHO_CASE:-}:$3" in
            old-app:*/VentiladorMacOS) sdk=27.0 ;;
            old-helper:*.helper) sdk=27.2 ;;
            sdk-mismatch:*/VentiladorWidgets) sdk=27.4 ;;
            minimum:*/VentiladorWidgets) minimum=27.3 ;;
            missing-version:*) command=LC_VERSION_MIN_MACOSX ;;
            inspect-failure:*.helper) exit 1 ;;
            future:*) sdk=27.10 ;;
        esac
        printf '%s:\nLoad command 11\n      cmd %s\n  cmdsize 32\n platform %s\n    minos %s\n      sdk %s\n' \
            "$3" "$command" "$platform" "$minimum" "$sdk"
        ;;
    *) exit 64 ;;
esac
STUB

cat > "$STUB_BIN/hdiutil" <<'STUB'
#!/bin/bash
set -euo pipefail
operation="$1"
shift
case "$operation" in
    create)
        image_path=""
        for argument in "$@"; do
            if [[ "$argument" == */VentiladorMacOS_RW.dmg ]]; then image_path="$argument"; fi
        done
        [[ "$image_path" == "$STUB_TMP_ROOT"/VentiladorMacOSBuild.*/VentiladorMacOS_RW.dmg ]]
        printf 'Fixture writable image\n' > "$image_path"
        printf 'create\n' >> "$STUB_OPERATIONS_LOG"
        ;;
    attach)
        image_path="$1"
        shift
        mount_path=""
        no_browse=0
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -mountpoint) mount_path="$2"; shift ;;
                -nobrowse) no_browse=1 ;;
            esac
            shift
        done
        [[ "$mount_path" == "$STUB_TMP_ROOT"/VentiladorMacOSBuild.*/mount ]]
        [ "$(dirname "$image_path")" = "${mount_path%/mount}" ]
        [ "$no_browse" = "1" ]
        [ ! -e "$STUB_PROJECT/mounted-path" ]
        [ -d "$mount_path" ]
        printf '%s' "$mount_path" > "$STUB_PROJECT/mounted-path"
        printf 'attach\n' >> "$STUB_OPERATIONS_LOG"
        if [ "$STUB_FAIL_STAGE" = "image" ]; then
            # Simulate failure after attach has already established a mount.
            # The EXIT trap must detach this private volume before deletion.
            printf 'image' > "$STUB_PROJECT/failure-stage"
            exit 71
        fi
        ;;
    detach)
        mount_path="$1"
        [[ "$mount_path" == "$STUB_TMP_ROOT"/VentiladorMacOSBuild.*/mount ]]
        [ "$(cat "$STUB_PROJECT/mounted-path")" = "$mount_path" ]
        rm "$STUB_PROJECT/mounted-path"
        printf 'detach\n' >> "$STUB_OPERATIONS_LOG"
        ;;
    convert)
        [ ! -e "$STUB_PROJECT/mounted-path" ]
        output_path=""
        while [ "$#" -gt 0 ]; do
            if [ "$1" = "-o" ]; then output_path="$2"; shift; fi
            shift
        done
        [[ "$output_path" == "$STUB_TMP_ROOT"/VentiladorMacOSBuild.*/VentiladorMacOS-*.dmg ]]
        printf 'New verified disk image\n' > "$output_path"
        printf 'convert\n' >> "$STUB_OPERATIONS_LOG"
        ;;
    *) exit 64 ;;
esac
STUB

cat > "$STUB_BIN/swift" <<'STUB'
#!/bin/bash
set -euo pipefail
[ "$1" = "Scripts/generate_dmg_background.swift" ]
[ "$2" = "Assets/dmg_background.png" ]
printf 'Fixture Retina DMG background\n' > "$2"
printf 'background\n' >> "$STUB_OPERATIONS_LOG"
STUB

cat > "$STUB_BIN/osascript" <<'STUB'
#!/bin/bash
set -euo pipefail
[ "$1" = "-" ]
mount_path="$2"
[[ "$mount_path" == "$STUB_TMP_ROOT"/VentiladorMacOSBuild.*/mount ]]
[ "$(cat "$STUB_PROJECT/mounted-path")" = "$mount_path" ]
script="$(cat)"
[[ "$script" == *'POSIX file (item 1 of argv)'* ]]
[[ "$script" != *'tell disk '* ]]
[ -f "$mount_path/.background/background.png" ]
[ -d "$mount_path/VentiladorMacOS.app" ]
[ "$(readlink "$mount_path/Applications")" = "/Applications" ]
cmp "$STUB_PROJECT/INSTALL.md" "$mount_path/LEEME - Instalación sin certificado.md"
printf 'finder\n' >> "$STUB_OPERATIONS_LOG"
STUB

cat > "$STUB_BIN/mv" <<'STUB'
#!/bin/bash
set -euo pipefail
source_path="$2"
destination_path="${!#}"
if [[ "$source_path" == *.new.* ]]; then
    if [ "$STUB_FAIL_STAGE" = "checksum-rename" ] && [ "$destination_path" = "$STUB_PROJECT/SHA256SUMS.txt" ]; then
        printf 'checksum-rename' > "$STUB_PROJECT/failure-stage"
        exit 71
    fi
    if [ "$STUB_FAIL_STAGE" = "manifest-rename" ] && [ "$destination_path" = "$STUB_PROJECT/published-update.json" ]; then
        printf 'manifest-rename' > "$STUB_PROJECT/failure-stage"
        exit 71
    fi
    if [ "$STUB_FAIL_STAGE" = "manifest-signal" ] && [ "$destination_path" = "$STUB_PROJECT/published-update.json" ]; then
        /bin/mv "$@"
        printf 'manifest-signal' > "$STUB_PROJECT/failure-stage"
        kill -TERM "$PPID"
        exit 0
    fi
fi
exec /bin/mv "$@"
STUB

cat > "$TEST_PROJECT/Scripts/verify_release.sh" <<'STUB'
#!/bin/bash
set -euo pipefail
# Verification must precede replacement of any of the old output files.
PACKAGE_ROOT="$(dirname "$1")/package/VentiladorMacOS.app/Contents/Resources"
[ ! -e "$PACKAGE_ROOT/neural_weights.json" ]
[ ! -e "$PACKAGE_ROOT/learning_profiles.json" ]
[ ! -e "$PACKAGE_ROOT/fan_profiles.json" ]
[ ! -e "$PACKAGE_ROOT/fan_profiles.json.backup" ]
cmp "$STUB_PROJECT/published.dmg" "$STUB_PROJECT/old-dmg"
cmp "$STUB_PROJECT/SHA256SUMS.txt" "$STUB_PROJECT/old-checksum"
cmp "$STUB_PROJECT/published-update.json" "$STUB_PROJECT/old-manifest"
[[ "$1" != "$STUB_PROJECT/published.dmg" ]]
[ "$EXPECTED_MACOS_SDK_VERSION" = "27.3" ]
printf 'New verified disk image\n' > "$STUB_PROJECT/expected-new-dmg"
cmp "$1" "$STUB_PROJECT/expected-new-dmg"
if [ "$STUB_FAIL_STAGE" = "verify" ]; then
    printf 'verify' > "$STUB_PROJECT/failure-stage"
    exit 71
fi
STUB

cat > "$STUB_BIN/codesign" <<'STUB'
#!/bin/bash
set -euo pipefail
signed_path="${!#}"
stage="${STUB_FAIL_STAGE:-}"
if [[ "$*" == *'--entitlements'* ]]; then
    python3 - "$signed_path" <<'PY'
import os, pathlib, plistlib, sys
path = pathlib.Path(sys.argv[1])
with (path / "Contents/Info.plist").open("rb") as stream:
    info = plistlib.load(stream)
entitlements = {"com.apple.security.app-sandbox": True} if path.suffix == ".appex" else {}
if path.suffix == ".appex" and os.environ.get("STUB_SANDBOX_INVALID") == "1":
    entitlements["com.apple.security.app-sandbox"] = False
if group := info.get("VentiladorAppGroupIdentifier"):
    entitlements["com.apple.security.application-groups"] = [group]
sys.stdout.buffer.write(plistlib.dumps(entitlements))
PY
    exit 0
fi
if [ "$1" = "--display" ]; then
    if [ -n "${STUB_SIGNING_LOG:-}" ]; then
        printf '%s\n' "$(basename "$signed_path")" >> "$STUB_SIGNING_LOG"
    fi
    team_id="TEAMID"
    case "$stage:$signed_path" in
        team-app:*.app|team-helper:*.helper|team-dmg:*.dmg)
            team_id="OTHERTEAM"
            printf '%s' "$stage" > "$STUB_PROJECT/failure-stage"
            ;;
        team-missing:*.app)
            team_id="not set"
            printf '%s' "$stage" > "$STUB_PROJECT/failure-stage"
            ;;
        team-inspection:*.app)
            printf '%s' "$stage" > "$STUB_PROJECT/failure-stage"
            exit 71
            ;;
    esac
    printf 'Executable=%s\nTeamIdentifier=%s\n' "$signed_path" "$team_id" >&2
elif [ "$1" = "--verify" ] && [ "$2" = "--strict" ] && \
     [ "$stage" = "team-signature" ]; then
    printf '%s' "$stage" > "$STUB_PROJECT/failure-stage"
    exit 71
fi
STUB
for command_name in strip plutil xattr SetFile sync; do
    printf '#!/bin/bash\nexit 0\n' > "$STUB_BIN/$command_name"
done
# An unexpected legacy image path must fail without reaching a real disk tool.
printf '#!/bin/bash\nexit 64\n' > "$STUB_BIN/diskutil"
printf '#!/bin/bash\nprintf "arm64\\n"\n' > "$STUB_BIN/lipo"
chmod +x "$STUB_BIN/"*

run_publication_case() {
    local stage="$1" expected_status="$2" status=0
    local public_release=1 signing_identity='Developer ID Application: Fixture (TEAMID)'
    local developer_team=TEAMID notary_profile=fixture-profile update_private_key="$TEST_ROOT/update.key"
    if [ "$stage" = "community" ]; then
        public_release=0
        signing_identity=""
        developer_team=""
        notary_profile=""
        update_private_key=""
    fi
    printf 'Previous valid disk image\n' > "$TEST_PROJECT/published.dmg"
    printf 'Previous checksum\n' > "$TEST_PROJECT/SHA256SUMS.txt"
    printf 'Previous signed manifest\n' > "$TEST_PROJECT/published-update.json"
    cp "$TEST_PROJECT/published.dmg" "$TEST_PROJECT/old-dmg"
    cp "$TEST_PROJECT/SHA256SUMS.txt" "$TEST_PROJECT/old-checksum"
    cp "$TEST_PROJECT/published-update.json" "$TEST_PROJECT/old-manifest"
    rm -f "$TEST_PROJECT/failure-stage" "$TEST_PROJECT/Assets/dmg_background.png"
    : > "$TEST_ROOT/$stage.operations"
    (
        cd "$TEST_PROJECT"
        env PATH="$STUB_BIN:/usr/bin:/bin:/usr/sbin:/sbin" \
            DEVELOPER_DIR="$TEST_ROOT/Developer" \
            SDKROOT="$TEST_ROOT/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" \
            TMPDIR="$TEST_ROOT/tmp" \
            STUB_PRODUCTS="$TEST_ROOT/products" STUB_PROJECT="$TEST_PROJECT" \
            STUB_TMP_ROOT="$TEST_ROOT/tmp" STUB_OPERATIONS_LOG="$TEST_ROOT/$stage.operations" \
            STUB_FAIL_STAGE="$stage" \
            APP_VERSION=6.5.1 BUILD_NUMBER=651 BUNDLE_ID=com.teamstat.VentiladorMacOS \
            PUBLIC_RELEASE="$public_release" CODESIGN_IDENTITY="$signing_identity" \
            DEVELOPER_TEAM_ID="$developer_team" NOTARY_PROFILE="$notary_profile" \
            UPDATE_MANIFEST_URL=https://example.invalid/update.json \
            UPDATE_PUBLIC_KEY_BASE64=FixturePublicKey UPDATE_PRIVATE_KEY_PATH="$update_private_key" \
            UPDATE_DOWNLOAD_URL=https://example.invalid/published.dmg \
            UPDATE_MANIFEST_OUTPUT="$TEST_PROJECT/published-update.json" \
            FINAL_DMG="$TEST_PROJECT/published.dmg" \
            /bin/bash ./build_dmg.sh
    ) > "$TEST_ROOT/$stage.log" 2>&1 || status=$?

    if [ "$expected_status" = "failure" ]; then
        if [ "$status" -eq 0 ]; then
            echo "❌ Expected publication failure at $stage" >&2
            cat "$TEST_ROOT/$stage.log" >&2
            exit 1
        fi
        if [ ! -f "$TEST_PROJECT/failure-stage" ] || \
           [ "$(cat "$TEST_PROJECT/failure-stage")" != "$stage" ]; then
            echo "❌ Publication failed before reaching $stage" >&2
            cat "$TEST_ROOT/$stage.log" >&2
            exit 1
        fi
        cmp "$TEST_PROJECT/published.dmg" "$TEST_PROJECT/old-dmg"
        cmp "$TEST_PROJECT/SHA256SUMS.txt" "$TEST_PROJECT/old-checksum"
        cmp "$TEST_PROJECT/published-update.json" "$TEST_PROJECT/old-manifest"
    else
        if [ "$status" -ne 0 ]; then
            cat "$TEST_ROOT/$stage.log" >&2
            exit "$status"
        fi
        cmp "$TEST_PROJECT/published.dmg" "$TEST_PROJECT/expected-new-dmg"
        printf '%s  published.dmg\n' "$(shasum -a 256 "$TEST_PROJECT/published.dmg" | awk '{print $1}')" > "$TEST_ROOT/expected-checksum"
        cmp "$TEST_PROJECT/SHA256SUMS.txt" "$TEST_ROOT/expected-checksum"
        if [ "$stage" = "community" ]; then
            cp "$TEST_PROJECT/old-manifest" "$TEST_ROOT/expected-manifest"
        else
            printf '{"signature":"new signed manifest"}\n' > "$TEST_ROOT/expected-manifest"
        fi
        cmp "$TEST_PROJECT/published-update.json" "$TEST_ROOT/expected-manifest"
    fi
    if [[ "$stage" == team-* ]]; then
        : > "$TEST_ROOT/expected-operations"
    elif [ "$stage" = "image" ]; then
        printf 'background\ncreate\nattach\ndetach\n' > "$TEST_ROOT/expected-operations"
    else
        printf 'background\ncreate\nattach\nfinder\ndetach\nconvert\n' > "$TEST_ROOT/expected-operations"
    fi
    cmp "$TEST_ROOT/$stage.operations" "$TEST_ROOT/expected-operations"
    [ ! -e "$TEST_PROJECT/mounted-path" ]
    if [ -n "$(find "$TEST_PROJECT" -maxdepth 1 \( -name '.*.new.*' -o -name '.*.backup.*' \) -print)" ] || \
       [ -n "$(find "$TEST_ROOT/tmp" -mindepth 1 -print)" ]; then
        echo "❌ Publication left staging files after $stage" >&2
        exit 1
    fi
    printf '✅ Publication case: %s\n' "$stage"
}

run_publication_case team-app failure
run_publication_case team-helper failure
run_publication_case team-missing failure
run_publication_case team-inspection failure
run_publication_case team-signature failure
run_publication_case image failure
run_publication_case notary failure
run_publication_case manifest failure
run_publication_case verify failure
run_publication_case checksum-rename failure
run_publication_case manifest-rename failure
run_publication_case manifest-signal failure
run_publication_case success success
run_publication_case community success

verify_personal_resource_rejection() {
    local fixture="$TEST_ROOT/verification-fixture"
    local verifier_stubs="$TEST_ROOT/verification-stubs"
    local app="$fixture/VentiladorMacOS.app"
    local resources="$app/Contents/Resources"
    local helper="com.teamstat.VentiladorMacOS.helper"
    local resource_name suffix status
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Library/LaunchDaemons" "$resources/cache" "$verifier_stubs"
    printf 'Fixture binary\n' > "$app/Contents/MacOS/VentiladorMacOS"
    printf 'Fixture binary\n' > "$app/Contents/MacOS/$helper"
    chmod 755 "$app/Contents/MacOS/"*
    touch "$resources/fan_halftone.png" "$resources/AppIcon.png" "$resources/AppIcon.icns"
    # An unrelated JSON resource must remain allowed by the bounded denylist.
    printf '{}\n' > "$resources/release-notes.json"
    cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.teamstat.VentiladorMacOS</string>
<key>CFBundleShortVersionString</key><string>8.6.0</string>
<key>CFBundleVersion</key><string>860</string>
<key>LSMinimumSystemVersion</key><string>27.0</string>
</dict></plist>
PLIST
    python3 - "$app" <<'PY'
import json, pathlib, plistlib, sys
app = pathlib.Path(sys.argv[1])
widget = app / "Contents/PlugIns/VentiladorWidgets.appex"
(widget / "Contents/MacOS").mkdir(parents=True)
binary = widget / "Contents/MacOS/VentiladorWidgets"
binary.write_text("Fixture widget binary\n")
binary.chmod(0o755)
widget_info = {
    "CFBundleIdentifier": "com.teamstat.VentiladorMacOS.widgets",
    "CFBundleExecutable": "VentiladorWidgets", "CFBundlePackageType": "XPC!",
    "CFBundleShortVersionString": "8.6.0", "CFBundleVersion": "860", "LSMinimumSystemVersion": "27.0",
    "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"},
}
with (widget / "Contents/Info.plist").open("wb") as stream:
    plistlib.dump(widget_info, stream)
with (app / "Contents/Info.plist").open("rb") as stream:
    info = plistlib.load(stream)
info["CFBundleURLTypes"] = [{"CFBundleURLSchemes": ["ventilador"]}]
with (app / "Contents/Info.plist").open("wb") as stream:
    plistlib.dump(info, stream)
for bundle in [app, widget]:
    metadata = bundle / "Contents/Resources/Metadata.appintents"
    metadata.mkdir(parents=True)
    (metadata / "extract.actionsdata").write_text(json.dumps({"actions": {"SetNativeFanModeIntent": {"fullyQualifiedTypeName": "VentiladorAutomationCore.SetNativeFanModeIntent", "supportedModes": 1, "openAppWhenRun": False, "allowedTargets": [{"type": 1}]}}}))
    (metadata / "version.json").write_text("{}")
model = app / "Contents/Resources/CoreAI/ThermalShadow.aimodel"
model.mkdir(parents=True)
for name in ["main.hash", "main.mlirb", "metadata.json"]:
    (model / name).write_text("fixture")
PY
    cat > "$app/Contents/Library/LaunchDaemons/$helper.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>com.teamstat.VentiladorMacOS.helper</string>
<key>BundleProgram</key><string>Contents/MacOS/com.teamstat.VentiladorMacOS.helper</string>
<key>MachServices</key><dict><key>com.teamstat.VentiladorMacOS.helper</key><true/></dict>
</dict></plist>
PLIST
    cp "$STUB_BIN/codesign" "$STUB_BIN/lipo" "$STUB_BIN/plutil" "$STUB_BIN/python3" "$STUB_BIN/xcrun" "$verifier_stubs/"
    cat > "$verifier_stubs/hdiutil" <<'STUB'
#!/bin/bash
set -euo pipefail
operation="$1"
shift
case "$operation" in
    verify) [ -f "$1" ] ;;
    attach)
        mount_path=""
        readonly=0
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -mountpoint) mount_path="$2"; shift ;;
                -readonly) readonly=1 ;;
            esac
            shift
        done
        [[ "$mount_path" == /tmp/VentiladorReleaseVerify.* ]]
        [ "$readonly" = "1" ]
        cp -R "$STUB_VERIFICATION_FIXTURE/." "$mount_path/"
        ;;
    detach)
        [[ "$1" == /tmp/VentiladorReleaseVerify.* ]]
        rm -rf "$1/VentiladorMacOS.app"
        ;;
    *) exit 64 ;;
esac
STUB
    chmod +x "$verifier_stubs/hdiutil"
    env PATH="$verifier_stubs:/usr/bin:/bin:/usr/sbin:/sbin" REQUIRE_NOTARIZATION=0 \
        STUB_VERIFICATION_FIXTURE="$fixture" \
        bash "$REPOSITORY_ROOT/Scripts/verify_release.sh" "$TEST_PROJECT/published.dmg" \
        > "$TEST_ROOT/privacy-verification.log" 2>&1

    for resource_name in neural_weights.json learning_profiles.json thermal_history.csv \
        VentiladorMacOS_Profiles.json fan_profiles.json forecast_evaluation.store thermal-widget-state.json; do
        for suffix in "" .backup .bak.previous -wal -shm; do
            printf '{"privateFixture":true}\n' > "$resources/cache/$resource_name$suffix"
            status=0
            env PATH="$verifier_stubs:/usr/bin:/bin:/usr/sbin:/sbin" REQUIRE_NOTARIZATION=0 \
                STUB_VERIFICATION_FIXTURE="$fixture" \
                bash "$REPOSITORY_ROOT/Scripts/verify_release.sh" "$TEST_PROJECT/published.dmg" \
                > "$TEST_ROOT/privacy-verification.log" 2>&1 || status=$?
            if [ "$status" -ne 1 ] || \
               ! /usr/bin/grep -q 'Release contains local learned data:' "$TEST_ROOT/privacy-verification.log"; then
                cat "$TEST_ROOT/privacy-verification.log" >&2
                echo "❌ Release verifier did not reject $resource_name$suffix" >&2
                exit 1
            fi
            rm "$resources/cache/$resource_name$suffix"
        done
    done
    printf '✅ Release privacy: personal resources and backups rejected; unrelated JSON allowed\n'
}

verify_personal_resource_rejection

verify_native_component_rejection() {
    local stage message status fixture
    local verifier_stubs="$TEST_ROOT/verification-stubs"
    for stage in missing-widget widget-identity app-minimum widget-minimum empty-metadata missing-model missing-url group-mismatch widget-private-state sandbox \
        app-intent-missing widget-intent-missing app-intent-foreground widget-intent-foreground \
        app-intent-opens-window widget-intent-opens-window app-intent-extension-target widget-intent-extension-target; do
        fixture="$TEST_ROOT/native-$stage"
        cp -R "$TEST_ROOT/verification-fixture" "$fixture"
        message="Missing release component:"
        case "$stage" in
            widget-identity) message="Widget extension identity or registration mismatch" ;;
            app-minimum|widget-minimum) message="App and widget plists must declare macOS 27.0 as the minimum" ;;
            empty-metadata) message="Invalid or empty App Intents metadata" ;;
            missing-url) message="Native widget navigation URL scheme is missing" ;;
            group-mismatch) message="Widget and app do not share the same configured App Group" ;;
            widget-private-state) message="Release contains local learned data:" ;;
            sandbox) message="Widget extension is not sandboxed" ;;
            *-intent-*) message="Native fan intent is missing or may open windows outside the main app" ;;
        esac
        "$PYTHON_EXECUTABLE" - "$fixture/VentiladorMacOS.app" "$stage" <<'PY'
import json, pathlib, plistlib, sys
app = pathlib.Path(sys.argv[1])
stage = sys.argv[2]
widget = app / "Contents/PlugIns/VentiladorWidgets.appex"
if stage == "missing-widget":
    (widget / "Contents/MacOS/VentiladorWidgets").unlink()
elif stage == "missing-model":
    (app / "Contents/Resources/CoreAI/ThermalShadow.aimodel/main.hash").unlink()
elif stage == "empty-metadata":
    (app / "Contents/Resources/Metadata.appintents/extract.actionsdata").write_text('{"actions":{}}')
elif stage == "widget-private-state":
    (widget / "Contents/Resources/forecast_evaluation.store-wal").write_text("private fixture")
elif "-intent-" in stage:
    bundle = widget if stage.startswith("widget-") else app
    path = bundle / "Contents/Resources/Metadata.appintents/extract.actionsdata"
    metadata = json.loads(path.read_text())
    action = metadata["actions"]["SetNativeFanModeIntent"]
    if stage.endswith("-missing"):
        # Keep unrelated metadata valid, so only the native intent gate rejects it.
        metadata["actions"] = {"UnrelatedIntent": {}}
    elif stage.endswith("-foreground"):
        action["supportedModes"] = 2
    elif stage.endswith("-opens-window"):
        action["openAppWhenRun"] = True
    elif stage.endswith("-extension-target"):
        action["allowedTargets"] = [{"type": 2}]
    path.write_text(json.dumps(metadata))
elif stage in ("widget-identity", "app-minimum", "widget-minimum", "missing-url", "group-mismatch"):
    path = (app if stage in ("missing-url", "app-minimum") else widget) / "Contents/Info.plist"
    with path.open("rb") as stream:
        info = plistlib.load(stream)
    if stage == "widget-identity": info["CFBundleExecutable"] = "WrongExecutable"
    if stage.endswith("-minimum"): info["LSMinimumSystemVersion"] = "27.3"
    if stage == "missing-url": info.pop("CFBundleURLTypes")
    if stage == "group-mismatch": info["VentiladorAppGroupIdentifier"] = "OTHER.group"
    with path.open("wb") as stream:
        plistlib.dump(info, stream)
PY
        status=0
        env PATH="$verifier_stubs:/usr/bin:/bin:/usr/sbin:/sbin" REQUIRE_NOTARIZATION=0 \
            STUB_VERIFICATION_FIXTURE="$fixture" STUB_SANDBOX_INVALID="$([ "$stage" = sandbox ] && printf 1 || printf 0)" \
            bash "$REPOSITORY_ROOT/Scripts/verify_release.sh" "$TEST_PROJECT/published.dmg" \
            > "$TEST_ROOT/native-$stage.log" 2>&1 || status=$?
        if [ "$status" -eq 0 ] || ! /usr/bin/grep -q "$message" "$TEST_ROOT/native-$stage.log"; then
            cat "$TEST_ROOT/native-$stage.log" >&2
            echo "❌ Release verifier did not reject native component: $stage" >&2
            exit 1
        fi
        printf '✅ Native release component: %s\n' "$stage"
    done
}

verify_native_component_rejection

verify_macho_sdk_policy() {
    local fixture="$TEST_ROOT/verification-fixture" verifier_stubs="$TEST_ROOT/verification-stubs"
    local stage status expected_status expected_sdk message
    for stage in old-app old-helper sdk-mismatch minimum missing-version inspect-failure expected-mismatch future patch; do
        expected_status=1
        expected_sdk=""
        case "$stage" in
            old-app) message='macOS SDK too old or unavailable: VentiladorMacOS reports 27.0' ;;
            old-helper) message='macOS SDK too old or unavailable: com.teamstat.VentiladorMacOS.helper reports 27.2' ;;
            sdk-mismatch) message='macOS SDK mismatch: VentiladorWidgets reports 27.4; expected 27.3' ;;
            minimum) message='macOS deployment target mismatch: VentiladorWidgets reports 27.3; expected 27.0' ;;
            missing-version) message='Missing macOS LC_BUILD_VERSION: VentiladorMacOS' ;;
            inspect-failure) message='Could not inspect Mach-O build version: com.teamstat.VentiladorMacOS.helper' ;;
            expected-mismatch) expected_sdk=27.4; message='macOS SDK mismatch: VentiladorMacOS reports 27.3; expected 27.4' ;;
            future) expected_status=0; message='Mach-O macOS SDK 27.10; minimum macOS 27.0' ;;
            patch) expected_status=0; expected_sdk=27.3.0; message='Mach-O macOS SDK 27.3.0; minimum macOS 27.0' ;;
        esac
        status=0
        env PATH="$verifier_stubs:/usr/bin:/bin:/usr/sbin:/sbin" REQUIRE_NOTARIZATION=0 \
            STUB_VERIFICATION_FIXTURE="$fixture" STUB_MACHO_CASE="$stage" EXPECTED_MACOS_SDK_VERSION="$expected_sdk" \
            bash "$REPOSITORY_ROOT/Scripts/verify_release.sh" "$TEST_PROJECT/published.dmg" \
            > "$TEST_ROOT/macho-$stage.log" 2>&1 || status=$?
        if [ "$status" -ne "$expected_status" ] || ! /usr/bin/grep -Fq "$message" "$TEST_ROOT/macho-$stage.log"; then
            cat "$TEST_ROOT/macho-$stage.log" >&2
            echo "❌ Unexpected Mach-O SDK result: $stage (status $status)" >&2
            exit 1
        fi
        printf '✅ Release Mach-O SDK: %s\n' "$stage"
    done
}

verify_macho_sdk_policy

verify_release_team_policy() {
    local fixture="$TEST_ROOT/verification-fixture"
    local verifier_stubs="$TEST_ROOT/verification-stubs"
    local info_plist="$fixture/VentiladorMacOS.app/Contents/Info.plist"
    local stage expected_status expected_message status configured_team expected_team
    printf '#!/bin/bash\nexit 0\n' > "$verifier_stubs/spctl"
    chmod +x "$verifier_stubs/spctl"
    /usr/libexec/PlistBuddy -c 'Add :DeveloperTeamIdentifier string TEAMID' "$info_plist"
    /usr/libexec/PlistBuddy -c 'Add :VentiladorAppGroupIdentifier string TEAMID.com.teamstat.VentiladorMacOS.shared' "$info_plist"
    /usr/libexec/PlistBuddy -c 'Add :VentiladorAppGroupIdentifier string TEAMID.com.teamstat.VentiladorMacOS.shared' \
        "$fixture/VentiladorMacOS.app/Contents/PlugIns/VentiladorWidgets.appex/Contents/Info.plist"

    for stage in correct team-app team-helper team-dmg team-missing team-inspection team-signature missing-config embedded-mismatch; do
        expected_status=1
        expected_message='Release signing team mismatch:'
        configured_team=TEAMID
        expected_team=TEAMID
        case "$stage" in
            correct) expected_status=0; expected_message='Verified Ventilador macOS' ;;
            team-inspection) expected_message='Could not inspect release signing team:' ;;
            team-signature) expected_message='Could not verify release signature:' ;;
            missing-config)
                configured_team=""
                expected_team=""
                expected_message='Public release does not declare a signing Team ID'
                ;;
            embedded-mismatch)
                expected_team=OTHERTEAM
                expected_message='Embedded release Team ID does not match the configured Team ID'
                ;;
        esac
        /usr/libexec/PlistBuddy -c "Set :DeveloperTeamIdentifier $configured_team" "$info_plist"
        : > "$TEST_ROOT/signing-inspection.log"
        status=0
        env PATH="$verifier_stubs:/usr/bin:/bin:/usr/sbin:/sbin" REQUIRE_NOTARIZATION=1 \
            EXPECTED_DEVELOPER_TEAM_ID="$expected_team" STUB_FAIL_STAGE="$stage" \
            STUB_PROJECT="$TEST_PROJECT" STUB_SIGNING_LOG="$TEST_ROOT/signing-inspection.log" \
            STUB_VERIFICATION_FIXTURE="$fixture" \
            bash "$REPOSITORY_ROOT/Scripts/verify_release.sh" "$TEST_PROJECT/published.dmg" \
            > "$TEST_ROOT/team-verification.log" 2>&1 || status=$?
        if [ "$status" -ne "$expected_status" ] || \
           ! /usr/bin/grep -q "$expected_message" "$TEST_ROOT/team-verification.log"; then
            cat "$TEST_ROOT/team-verification.log" >&2
            echo "❌ Unexpected release signing team result: $stage (status $status)" >&2
            exit 1
        fi
        if [ "$stage" = "correct" ]; then
            printf 'VentiladorMacOS.app\ncom.teamstat.VentiladorMacOS.helper\nVentiladorWidgets.appex\npublished.dmg\n' \
                > "$TEST_ROOT/expected-signing-inspection.log"
            cmp "$TEST_ROOT/signing-inspection.log" "$TEST_ROOT/expected-signing-inspection.log"
        fi
        printf '✅ Release signing team: %s\n' "$stage"
    done
}

verify_release_team_policy
