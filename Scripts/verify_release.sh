#!/bin/bash
# Read-only validation for a packaged Ventilador macOS release.

set -euo pipefail

DMG_PATH="${1:-}"
EXPECTED_VERSION="${2:-8.6.0}"
EXPECTED_BUILD="${3:-860}"
REQUIRE_NOTARIZATION="${REQUIRE_NOTARIZATION:-0}"
SCRIPTS_DIRECTORY="$(cd "$(dirname "$0")" && pwd -P)"

if [ -z "$DMG_PATH" ] || [ ! -f "$DMG_PATH" ]; then
    echo "Usage: $0 <VentiladorMacOS.dmg> [version] [build]"
    exit 64
fi

MOUNT_POINT="$(mktemp -d /tmp/VentiladorReleaseVerify.XXXXXX)"
cleanup_release_verification() {
    # `/tmp` is reported as `/private/tmp` by `mount`; attempting detach
    # unconditionally avoids leaking a read-only verification mount.
    hdiutil detach "$MOUNT_POINT" -quiet 2>/dev/null || true
    rmdir "$MOUNT_POINT" 2>/dev/null || true
}
trap cleanup_release_verification EXIT

hdiutil verify "$DMG_PATH" >/dev/null
if [ "$REQUIRE_NOTARIZATION" = "1" ]; then
    xcrun stapler validate "$DMG_PATH"
fi
hdiutil attach "$DMG_PATH" -readonly -nobrowse -mountpoint "$MOUNT_POINT" -quiet

APP_PATH="$MOUNT_POINT/VentiladorMacOS.app"
INFO_PLIST="$APP_PATH/Contents/Info.plist"
MAIN_BINARY="$APP_PATH/Contents/MacOS/VentiladorMacOS"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO_PLIST")"
HELPER_PATH="$APP_PATH/Contents/MacOS/${BUNDLE_ID}.helper"
DAEMON_PLIST="$APP_PATH/Contents/Library/LaunchDaemons/${BUNDLE_ID}.helper.plist"
WIDGET_BUNDLE="$APP_PATH/Contents/PlugIns/VentiladorWidgets.appex"
WIDGET_BINARY="$WIDGET_BUNDLE/Contents/MacOS/VentiladorWidgets"

for required_path in "$APP_PATH" "$INFO_PLIST" "$MAIN_BINARY" "$HELPER_PATH" "$DAEMON_PLIST" \
    "$APP_PATH/Contents/Resources/fan_halftone.png" \
    "$APP_PATH/Contents/Resources/AppIcon.png" \
    "$APP_PATH/Contents/Resources/AppIcon.icns" \
    "$APP_PATH/Contents/Resources/CoreAI/ThermalShadow.aimodel/main.hash" \
    "$APP_PATH/Contents/Resources/CoreAI/ThermalShadow.aimodel/main.mlirb" \
    "$APP_PATH/Contents/Resources/CoreAI/ThermalShadow.aimodel/metadata.json" \
    "$APP_PATH/Contents/Resources/Metadata.appintents/extract.actionsdata" \
    "$APP_PATH/Contents/Resources/Metadata.appintents/version.json" \
    "$WIDGET_BUNDLE/Contents/Info.plist" "$WIDGET_BINARY" \
    "$WIDGET_BUNDLE/Contents/Resources/Metadata.appintents/extract.actionsdata" \
    "$WIDGET_BUNDLE/Contents/Resources/Metadata.appintents/version.json"; do
    if [ ! -e "$required_path" ]; then
        echo "❌ Missing release component: $required_path"
        exit 1
    fi
done

bash "$SCRIPTS_DIRECTORY/verify_resource_privacy.sh" "$APP_PATH/Contents"

plutil -lint "$INFO_PLIST" "$DAEMON_PLIST" >/dev/null
DAEMON_LABEL="$(/usr/libexec/PlistBuddy -c 'Print :Label' "$DAEMON_PLIST")"
DAEMON_PROGRAM="$(/usr/libexec/PlistBuddy -c 'Print :BundleProgram' "$DAEMON_PLIST")"
DAEMON_MACH_SERVICE="$(/usr/libexec/PlistBuddy -c "Print :MachServices:${BUNDLE_ID}.helper" "$DAEMON_PLIST")"
if [ "$DAEMON_LABEL" != "${BUNDLE_ID}.helper" ] || \
   [ "$DAEMON_PROGRAM" != "Contents/MacOS/${BUNDLE_ID}.helper" ] || \
   [ "$DAEMON_MACH_SERVICE" != "true" ]; then
    echo "❌ LaunchDaemon manifest does not match the embedded helper layout"
    exit 1
fi

ACTUAL_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")"
ACTUAL_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO_PLIST")"
if [ "$ACTUAL_VERSION" != "$EXPECTED_VERSION" ] || [ "$ACTUAL_BUILD" != "$EXPECTED_BUILD" ]; then
    echo "❌ Bundle identity mismatch: ${ACTUAL_VERSION} (${ACTUAL_BUILD})"
    exit 1
fi

python3 - "$APP_PATH" "$EXPECTED_VERSION" "$EXPECTED_BUILD" <<'PY'
import json, pathlib, plistlib, sys
app = pathlib.Path(sys.argv[1])
version, build = sys.argv[2:]
with (app / "Contents/Info.plist").open("rb") as stream:
    info = plistlib.load(stream)
widget = app / "Contents/PlugIns/VentiladorWidgets.appex"
with (widget / "Contents/Info.plist").open("rb") as stream:
    extension = plistlib.load(stream)
if any(bundle.get("LSMinimumSystemVersion") != "27.0" for bundle in (info, extension)):
    raise SystemExit("App and widget plists must declare macOS 27.0 as the minimum")
expected = {
    "CFBundleIdentifier": info["CFBundleIdentifier"] + ".widgets",
    "CFBundleExecutable": "VentiladorWidgets",
    "CFBundlePackageType": "XPC!",
    "CFBundleShortVersionString": version,
    "CFBundleVersion": build,
    "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"},
}
if any(extension.get(key) != value for key, value in expected.items()):
    raise SystemExit("Widget extension identity or registration mismatch")
for bundle in (app, widget):
    resources = bundle / "Contents/Resources/Metadata.appintents"
    with (resources / "extract.actionsdata").open() as stream:
        metadata = json.load(stream)
    with (resources / "version.json").open() as stream:
        metadata_version = json.load(stream)
    if not isinstance(metadata.get("actions"), dict) or not metadata["actions"] or not isinstance(metadata_version, dict):
        raise SystemExit("Invalid or empty App Intents metadata")
    if int(version.split(".")[0]) >= 8:
        intent = metadata["actions"].get("SetNativeFanModeIntent", {})
        if (intent.get("fullyQualifiedTypeName") != "VentiladorAutomationCore.SetNativeFanModeIntent"
                or intent.get("supportedModes") != 1
                or intent.get("openAppWhenRun") is not False
                or intent.get("allowedTargets") != [{"type": 1}]):
            raise SystemExit("Native fan intent is missing or may open windows outside the main app")
if not any("ventilador" in item.get("CFBundleURLSchemes", []) for item in info.get("CFBundleURLTypes", [])):
    raise SystemExit("Native widget navigation URL scheme is missing")
group = info.get("VentiladorAppGroupIdentifier")
if extension.get("VentiladorAppGroupIdentifier") != group:
    raise SystemExit("Widget and app do not share the same configured App Group")
PY

codesign --verify --deep --strict --verbose=2 "$APP_PATH"
CONFIGURED_TEAM_ID="$(/usr/libexec/PlistBuddy -c 'Print :DeveloperTeamIdentifier' "$INFO_PLIST" 2>/dev/null || true)"
if [ -n "${EXPECTED_DEVELOPER_TEAM_ID:-}" ] && [ "$CONFIGURED_TEAM_ID" != "$EXPECTED_DEVELOPER_TEAM_ID" ]; then
    echo "❌ Embedded release Team ID does not match the configured Team ID"
    exit 1
fi
if [ "$REQUIRE_NOTARIZATION" = "1" ] && [ -z "$CONFIGURED_TEAM_ID" ]; then
    echo "❌ Public release does not declare a signing Team ID"
    exit 1
fi
if [ -n "$CONFIGURED_TEAM_ID" ]; then
    bash "$SCRIPTS_DIRECTORY/verify_signing_team.sh" "$CONFIGURED_TEAM_ID" \
        "$APP_PATH" "$HELPER_PATH" "$WIDGET_BUNDLE" "$DMG_PATH"
fi
WIDGET_ENTITLEMENTS="$(codesign --display --entitlements :- "$WIDGET_BUNDLE" 2>/dev/null)"
APP_ENTITLEMENTS="$(codesign --display --entitlements :- "$APP_PATH" 2>/dev/null)"
python3 - "$APP_PATH/Contents/Info.plist" "$WIDGET_ENTITLEMENTS" "$APP_ENTITLEMENTS" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as stream:
    info = plistlib.load(stream)
entitlements = plistlib.loads(sys.argv[2].encode())
if entitlements.get("com.apple.security.app-sandbox") is not True:
    raise SystemExit("Widget extension is not sandboxed")
group = info.get("VentiladorAppGroupIdentifier")
configured = entitlements.get("com.apple.security.application-groups", [])
if configured != ([group] if group else []):
    raise SystemExit("Widget App Group entitlements mismatch")
app_entitlements = plistlib.loads(sys.argv[3].encode()) if sys.argv[3] else {}
if app_entitlements.get("com.apple.security.application-groups", []) != ([group] if group else []):
    raise SystemExit("App Group entitlement is missing from the containing app")
team = info.get("DeveloperTeamIdentifier")
expected_group = team + "." + info["CFBundleIdentifier"] + ".shared" if team else None
if group != expected_group:
    raise SystemExit("App Group identifier does not match the signing team")
PY
for executable in "$MAIN_BINARY" "$HELPER_PATH" "$WIDGET_BINARY"; do
    if [ "$(lipo -archs "$executable")" != "arm64" ]; then
        echo "❌ Release executable is not arm64-only: $executable"
        exit 1
    fi
    EXECUTABLE_MODE="$(stat -f '%Lp' "$executable")"
    if [ $((8#$EXECUTABLE_MODE & 0022)) -ne 0 ]; then
        echo "❌ Release executable is writable by group or others: $executable"
        exit 1
    fi
done

python3 - "${EXPECTED_MACOS_SDK_VERSION:-}" "$MAIN_BINARY" "$HELPER_PATH" "$WIDGET_BINARY" <<'PY'
import pathlib, re, subprocess, sys


def version_number(value):
    if not re.fullmatch(r"[0-9]+\.[0-9]+(?:\.[0-9]+)?", value):
        return None
    major, minor, *patch = map(int, value.split("."))
    return major, minor, patch[0] if patch else 0


expected_sdk = sys.argv[1]
if expected_sdk and version_number(expected_sdk) is None:
    raise SystemExit(f"Invalid expected macOS SDK version: {expected_sdk}")

for binary in map(pathlib.Path, sys.argv[2:]):
    result = subprocess.run(["xcrun", "vtool", "-show-build", str(binary)], capture_output=True, text=True)
    if result.returncode:
        raise SystemExit(f"Could not inspect Mach-O build version: {binary.name}: {result.stderr.strip()}")
    fields = dict(re.findall(r"(?m)^[ \t]*(cmd|platform|minos|sdk)[ \t]+(\S+)[ \t]*$", result.stdout))
    if fields.get("cmd") != "LC_BUILD_VERSION" or fields.get("platform") != "MACOS":
        raise SystemExit(f"Missing macOS LC_BUILD_VERSION: {binary.name}")

    minimum = fields.get("minos", "")
    if version_number(minimum) != (27, 0, 0):
        raise SystemExit(f"macOS deployment target mismatch: {binary.name} reports {minimum or 'unknown'}; expected 27.0")

    sdk = fields.get("sdk", "")
    sdk_number = version_number(sdk)
    if sdk_number is None or sdk_number < (27, 3, 0):
        raise SystemExit(f"macOS SDK too old or unavailable: {binary.name} reports {sdk or 'unknown'}; expected 27.3 or newer")
    if not expected_sdk:
        expected_sdk = sdk
    if sdk_number != version_number(expected_sdk):
        raise SystemExit(f"macOS SDK mismatch: {binary.name} reports {sdk}; expected {expected_sdk}")

print(f"✅ Mach-O macOS SDK {expected_sdk}; minimum macOS 27.0 (app, helper, widget)")
PY

if [ "$REQUIRE_NOTARIZATION" = "1" ]; then
    spctl --assess --type execute --verbose=2 "$APP_PATH"
fi

echo "✅ Verified Ventilador macOS ${ACTUAL_VERSION} (${ACTUAL_BUILD})"
