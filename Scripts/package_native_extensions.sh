#!/bin/bash
# Package WidgetKit and App Intents metadata without registering or launching them.
set -euo pipefail

if [ "$#" -ne 8 ]; then
    echo "Usage: $0 <app> <bin-dir> <swift-scratch> <source-root> <work-dir> <version> <build> <team-id>" >&2
    exit 64
fi
APP_BUNDLE="$1"
BIN_DIRECTORY="$2"
SWIFT_SCRATCH="$3"
SOURCE_ROOT="$4"
WORK_DIRECTORY="$5"
APP_VERSION="$6"
BUILD_NUMBER="$7"
TEAM_ID="$8"
WIDGET_BUNDLE="$APP_BUNDLE/Contents/PlugIns/VentiladorWidgets.appex"
SDK_PATH="$(xcrun --sdk "${SDKROOT:-macosx}" --show-sdk-path)"
TOOLCHAIN_DIRECTORY="${DEVELOPER_DIR:?}/Toolchains/XcodeDefault.xctoolchain"
XCODE_BUILD="$(xcrun xcodebuild -version | awk '/Build version/ { print $3; exit }')"

if [ ! -f "$BIN_DIRECTORY/VentiladorWidgets" ] || [ -z "$XCODE_BUILD" ]; then
    echo "❌ Widget executable or Xcode build identity is missing" >&2
    exit 1
fi
mkdir -p "$WORK_DIRECTORY" "$WIDGET_BUNDLE/Contents/MacOS" "$WIDGET_BUNDLE/Contents/Resources"
cp "$BIN_DIRECTORY/VentiladorWidgets" "$WIDGET_BUNDLE/Contents/MacOS/VentiladorWidgets"
chmod 755 "$WIDGET_BUNDLE/Contents/MacOS/VentiladorWidgets"
strip -S "$WIDGET_BUNDLE/Contents/MacOS/VentiladorWidgets"

python3 - "$APP_BUNDLE" "$WIDGET_BUNDLE" "$WORK_DIRECTORY" "$APP_VERSION" "$BUILD_NUMBER" "$TEAM_ID" <<'PY'
import pathlib, plistlib, re, sys
app, widget, work = map(pathlib.Path, sys.argv[1:4])
version, build, team = sys.argv[4:]
if team and not re.fullmatch(r"[A-Za-z0-9]{2,16}", team):
    raise SystemExit("Invalid Developer Team ID for the App Group")
app_plist = app / "Contents/Info.plist"
with app_plist.open("rb") as stream:
    info = plistlib.load(stream)
bundle_id = info["CFBundleIdentifier"]
info["CFBundleURLTypes"] = [{"CFBundleURLName": bundle_id + ".navigation", "CFBundleURLSchemes": ["ventilador"]}]
widget_info = {
    "CFBundleExecutable": "VentiladorWidgets",
    "CFBundleIdentifier": bundle_id + ".widgets",
    "CFBundleName": "VentiladorWidgets",
    "CFBundleDisplayName": "Ventilador",
    "CFBundlePackageType": "XPC!",
    "CFBundleShortVersionString": version,
    "CFBundleVersion": build,
    "LSMinimumSystemVersion": "27.0",
    "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"},
}
app_entitlements = {}
widget_entitlements = {"com.apple.security.app-sandbox": True}
if team:
    group = team + "." + bundle_id + ".shared"
    info["VentiladorAppGroupIdentifier"] = group
    widget_info["VentiladorAppGroupIdentifier"] = group
    app_entitlements["com.apple.security.application-groups"] = [group]
    widget_entitlements["com.apple.security.application-groups"] = [group]
else:
    info.pop("VentiladorAppGroupIdentifier", None)
for path, value in [
    (app_plist, info), (widget / "Contents/Info.plist", widget_info),
    (work / "app.entitlements", app_entitlements), (work / "widget.entitlements", widget_entitlements),
]:
    with path.open("wb") as stream:
        plistlib.dump(value, stream)
PY

extract_metadata() {
    local module="$1" resources="$2" source_directory="$3"
    local static_dependencies="${4:-}"
    local sources="$WORK_DIRECTORY/$module.sources" constants="$WORK_DIRECTORY/$module.constants"
    python3 - "$SOURCE_ROOT/$source_directory" "$SWIFT_SCRATCH" "$module" "$sources" "$constants" <<'PY'
import pathlib, sys
source, scratch = map(pathlib.Path, sys.argv[1:3])
module, sources, constants = sys.argv[3:]
paths = sorted(source.rglob("*.swift"))
values = sorted(path for path in scratch.rglob("*.swiftconstvalues")
                if any(part in {module + "-p.build", module + "-t.build"} for part in path.parts))
if not paths or not values:
    raise SystemExit("Missing Swift source or compiler constant metadata for " + module)
pathlib.Path(sources).write_text("".join(str(path) + "\n" for path in paths))
pathlib.Path(constants).write_text("".join(str(path) + "\n" for path in values))
PY
    local dependency_arguments=()
    if [ -n "$static_dependencies" ]; then
        dependency_arguments=(--static-metadata-file-list "$static_dependencies")
    fi
    xcrun appintentsmetadataprocessor \
        --output "$resources" --toolchain-dir "$TOOLCHAIN_DIRECTORY" \
        --module-name "$module" --sdk-root "$SDK_PATH" --xcode-version "$XCODE_BUILD" \
        --platform-family macOS --deployment-target 27.0 --target-triple arm64-apple-macos27.0 \
        --source-file-list "$sources" --swift-const-vals-list "$constants" \
        ${dependency_arguments[@]+"${dependency_arguments[@]}"}
    test -s "$resources/Metadata.appintents/extract.actionsdata"
    test -s "$resources/Metadata.appintents/version.json"
}

SHARED_METADATA="$WORK_DIRECTORY/shared-intents"
extract_metadata VentiladorAutomationCore "$SHARED_METADATA" Sources/VentiladorAutomationCore
printf '%s\n' "$SHARED_METADATA/Metadata.appintents/extract.actionsdata" > "$WORK_DIRECTORY/shared-intents.dependencies"
extract_metadata VentiladorMacOS "$APP_BUNDLE/Contents/Resources" Sources/VentiladorMacOS "$WORK_DIRECTORY/shared-intents.dependencies"
extract_metadata VentiladorWidgets "$WIDGET_BUNDLE/Contents/Resources" Sources/VentiladorWidgets "$WORK_DIRECTORY/shared-intents.dependencies"
echo "✅ Packaged WidgetKit extension and App Intents metadata"
