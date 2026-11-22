#!/bin/bash
# macOS 27 Apple Silicon package. Developer ID builds fail closed unless every
# signing, notarization, and signed-update input is present.

set -euo pipefail

APP_VERSION="${APP_VERSION:-8.6.0}"
BUILD_NUMBER="${BUILD_NUMBER:-860}"
BUILD_DATE_ISO="${BUILD_DATE_ISO:-$(date +%F)}"
PUBLIC_RELEASE="${PUBLIC_RELEASE:-0}"
BUNDLE_ID="${BUNDLE_ID:-com.teamstat.VentiladorMacOS}"
HELPER_NAME="${BUNDLE_ID}.helper"
LEGACY_HELPER_NAME="com.diogo.VentiladorMacOS.helper"
LEGACY_HELPER_NAME_2="com.diegoverdezoto.VentiladorMacOS.helper"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
DEVELOPER_TEAM_ID="${DEVELOPER_TEAM_ID:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
UPDATE_MANIFEST_URL="${UPDATE_MANIFEST_URL:-}"
UPDATE_PUBLIC_KEY_BASE64="${UPDATE_PUBLIC_KEY_BASE64:-}"
UPDATE_PRIVATE_KEY_PATH="${UPDATE_PRIVATE_KEY_PATH:-}"
UPDATE_DOWNLOAD_URL="${UPDATE_DOWNLOAD_URL:-}"
UPDATE_MANIFEST_OUTPUT="${UPDATE_MANIFEST_OUTPUT:-VentiladorMacOS-update.json}"
UPDATE_RELEASE_NOTES="${UPDATE_RELEASE_NOTES:-Ventilador macOS ${APP_VERSION}: pronósticos térmicos coherentes con la lectura actual, evaluación de subidas rápidas, aprendizaje de cinco minutos y mejoras de accesibilidad en la barra de menús.}"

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
export MACOSX_DEPLOYMENT_TARGET=27.0
BUILD_SOURCE_ROOT="$(pwd -P)"
SWIFT_BUILD_JOBS="${VENTILADOR_BUILD_JOBS:-$(sysctl -n hw.logicalcpu 2>/dev/null || printf '1')}"
if ! [[ "$SWIFT_BUILD_JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo "VENTILADOR_BUILD_JOBS must be a positive integer"
    exit 64
fi

# SwiftUI's property-wrapper macros are supplied by Xcode's host toolchain,
# not by the macOS SDK alone. Fail early with an actionable message instead of
# letting SwiftPM emit one error for every @State declaration.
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
    echo "❌ SwiftUI macro plugin is unavailable. Install Xcode 27 and select it with xcode-select before building Ventilador macOS."
    exit 1
fi

SWIFT_PRIVACY_FLAGS=(
    -Xswiftc -debug-prefix-map
    -Xswiftc "${BUILD_SOURCE_ROOT}=VentiladorMacOS"
    -Xswiftc -file-prefix-map
    -Xswiftc "${BUILD_SOURCE_ROOT}=VentiladorMacOS"
    -Xcc "-fdebug-prefix-map=${BUILD_SOURCE_ROOT}=VentiladorMacOS"
    -Xcc "-ffile-prefix-map=${BUILD_SOURCE_ROOT}=VentiladorMacOS"
)

if [ -z "${SDKROOT:-}" ]; then
    if [ -d "${DEVELOPER_DIR}/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" ]; then
        export SDKROOT="${DEVELOPER_DIR}/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    elif [ ! -f "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
        export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    fi
fi

SDKROOT="$(xcrun --sdk "${SDKROOT:-macosx}" --show-sdk-path)"
export SDKROOT
SDK_VERSION="$(xcrun --sdk "$SDKROOT" --show-sdk-version)"
if ! [[ "$SDK_VERSION" =~ ^([0-9]+)\.([0-9]+)(\.[0-9]+)?$ ]] || \
   [ "${BASH_REMATCH[1]}" -lt 27 ] || \
   { [ "${BASH_REMATCH[1]}" -eq 27 ] && [ "${BASH_REMATCH[2]}" -lt 3 ]; }; then
    echo "❌ macOS SDK 27.3 or newer required; active SDK is $SDK_VERSION"
    exit 1
fi

if [ "$PUBLIC_RELEASE" = "1" ]; then
    for variable in CODESIGN_IDENTITY DEVELOPER_TEAM_ID NOTARY_PROFILE UPDATE_MANIFEST_URL UPDATE_PUBLIC_KEY_BASE64 UPDATE_PRIVATE_KEY_PATH UPDATE_DOWNLOAD_URL; do
        if [ -z "${!variable}" ]; then
            echo "❌ PUBLIC_RELEASE=1 requires $variable"
            exit 1
        fi
    done
    if [[ "$CODESIGN_IDENTITY" != Developer\ ID\ Application:* ]]; then
        echo "❌ Public releases require a Developer ID Application identity"
        exit 1
    fi
    if [ ! -f "$UPDATE_PRIVATE_KEY_PATH" ]; then
        echo "❌ Update signing key not found: $UPDATE_PRIVATE_KEY_PATH"
        exit 1
    fi
fi

echo "📦 Building Ventilador macOS ${APP_VERSION} (${BUILD_NUMBER})..."
BUILD_TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/VentiladorMacOSBuild.XXXXXX")"
MOUNT_DIR="$BUILD_TMP_ROOT/mount"
DMG_MOUNT_PENDING=0
RELEASE_OUTPUT_PATHS=()
RELEASE_STAGED_PATHS=()
RELEASE_BACKUP_PATHS=()
RELEASE_REPLACED_COUNT=0
RELEASE_PUBLICATION_COMPLETE=0
cleanup_build_artifacts() {
    local exit_status=$?
    local index staged_path backup_path rollback_failed=0
    set +e
    # A failed rename must leave the previously published package intact.
    # Each backup lives beside its output so restoration uses a rename too.
    if [ "$RELEASE_PUBLICATION_COMPLETE" = "0" ]; then
        for ((index = RELEASE_REPLACED_COUNT - 1; index >= 0; index--)); do
            if [ -n "${RELEASE_BACKUP_PATHS[$index]}" ]; then
                if ! mv -f "${RELEASE_BACKUP_PATHS[$index]}" "${RELEASE_OUTPUT_PATHS[$index]}"; then
                    echo "❌ Could not restore release output; backup retained: ${RELEASE_BACKUP_PATHS[$index]}" >&2
                    rollback_failed=1
                fi
            else
                rm -f "${RELEASE_OUTPUT_PATHS[$index]}" || rollback_failed=1
            fi
        done
    fi
    for staged_path in ${RELEASE_STAGED_PATHS[@]+"${RELEASE_STAGED_PATHS[@]}"}; do
        rm -f "$staged_path"
    done
    if [ "$rollback_failed" = "0" ]; then
        for backup_path in ${RELEASE_BACKUP_PATHS[@]+"${RELEASE_BACKUP_PATHS[@]}"}; do
            [ -z "$backup_path" ] || rm -f "$backup_path"
        done
    fi
    if [ "$DMG_MOUNT_PENDING" = "1" ]; then
        if ! hdiutil detach "$MOUNT_DIR" -quiet 2>/dev/null && \
           ! hdiutil detach "$MOUNT_DIR" -force -quiet 2>/dev/null; then
            echo "❌ Could not detach staging volume; temporary files retained: $BUILD_TMP_ROOT" >&2
            return "$exit_status"
        fi
    fi
    rm -rf "$BUILD_TMP_ROOT"
    return "$exit_status"
}
trap cleanup_build_artifacts EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

stage_release_output() {
    local source_path="$1" output_path="$2"
    local output_directory output_name staged_path backup_path index existing_output
    output_directory="$(dirname "$output_path")"
    output_name="$(basename "$output_path")"
    if [ ! -d "$output_directory" ] || { [ -e "$output_path" ] && [ ! -f "$output_path" ]; }; then
        echo "❌ Invalid release output path: $output_path" >&2
        exit 1
    fi
    if [ -L "$output_path" ]; then
        echo "❌ Release output must not be a symbolic link: $output_path" >&2
        exit 1
    fi
    output_directory="$(cd "$output_directory" && pwd -P)"
    output_path="$output_directory/$output_name"
    for existing_output in ${RELEASE_OUTPUT_PATHS[@]+"${RELEASE_OUTPUT_PATHS[@]}"}; do
        if [ "$existing_output" = "$output_path" ]; then
            echo "❌ Release outputs must use distinct paths: $output_path" >&2
            exit 1
        fi
    done
    staged_path="$(mktemp "$output_directory/.${output_name}.new.XXXXXX")"
    index=${#RELEASE_OUTPUT_PATHS[@]}
    RELEASE_OUTPUT_PATHS[$index]="$output_path"
    RELEASE_STAGED_PATHS[$index]="$staged_path"
    RELEASE_BACKUP_PATHS[$index]=""
    cp "$source_path" "$staged_path"
    chmod 644 "$staged_path"
    if [ -f "$output_path" ]; then
        backup_path="$(mktemp "$output_directory/.${output_name}.backup.XXXXXX")"
        RELEASE_BACKUP_PATHS[$index]="$backup_path"
        cp -p "$output_path" "$backup_path"
    fi
}

SWIFT_SCRATCH="$BUILD_TMP_ROOT/swift"
# Swift Build can stamp the deployment target as the SDK in the Mach-O header.
# Pass both versions to the linker using the same SDK selected for compilation.
xcrun swift build -c release --sdk "$SDKROOT" --jobs "$SWIFT_BUILD_JOBS" --disable-sandbox --scratch-path "$SWIFT_SCRATCH" \
    -Xlinker -platform_version -Xlinker macos -Xlinker "$MACOSX_DEPLOYMENT_TARGET" -Xlinker "$SDK_VERSION" \
    -Xswiftc -load-plugin-library -Xswiftc "$SWIFT_UI_MACRO_PLUGIN" \
    -Xswiftc -strict-concurrency=complete \
    -Xswiftc -warn-concurrency \
    -Xswiftc -warnings-as-errors \
    "${SWIFT_PRIVACY_FLAGS[@]}"
BIN_DIR="$(xcrun swift build -c release --sdk "$SDKROOT" --scratch-path "$SWIFT_SCRATCH" --show-bin-path)"

if [ -n "$UPDATE_PRIVATE_KEY_PATH" ]; then
    DERIVED_PUBLIC_KEY="$("$BIN_DIR/VentiladorUpdateSigner" public "$UPDATE_PRIVATE_KEY_PATH")"
    if [ -n "$UPDATE_PUBLIC_KEY_BASE64" ] && [ "$DERIVED_PUBLIC_KEY" != "$UPDATE_PUBLIC_KEY_BASE64" ]; then
        echo "❌ Update public key does not match the private key"
        exit 1
    fi
    UPDATE_PUBLIC_KEY_BASE64="$DERIVED_PUBLIC_KEY"
fi

TEMP_DIR="$BUILD_TMP_ROOT/package"
WORK_DMG="$BUILD_TMP_ROOT/VentiladorMacOS-${BUILD_NUMBER}.dmg"
FINAL_DMG="${FINAL_DMG:-$(pwd)/VentiladorMacOS-${APP_VERSION}-AppleSilicon.dmg}"
APP_BUNDLE="$TEMP_DIR/VentiladorMacOS.app"
HELPER_PATH="$APP_BUNDLE/Contents/MacOS/$HELPER_NAME"
DAEMON_PLIST="$APP_BUNDLE/Contents/Library/LaunchDaemons/$HELPER_NAME.plist"
LEGACY_DAEMON_PLIST="$APP_BUNDLE/Contents/Library/LaunchDaemons/$LEGACY_HELPER_NAME.plist"
LEGACY_DAEMON_PLIST_2="$APP_BUNDLE/Contents/Library/LaunchDaemons/$LEGACY_HELPER_NAME_2.plist"

rm -rf "$TEMP_DIR"
mkdir -p "$TEMP_DIR/dmg_source"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
mkdir -p "$APP_BUNDLE/Contents/Library/LaunchDaemons"

cp "$BIN_DIR/VentiladorMacOS" "$APP_BUNDLE/Contents/MacOS/VentiladorMacOS"
cp "$BIN_DIR/VentiladorSMCHelper" "$HELPER_PATH"
chmod 755 "$APP_BUNDLE/Contents/MacOS/VentiladorMacOS" "$HELPER_PATH"

for executable in "$APP_BUNDLE/Contents/MacOS/VentiladorMacOS" "$HELPER_PATH"; do
    # Swift release binaries retain STABS source paths unless their debug
    # symbols are stripped. Public packages must not reveal the build account.
    strip -S "$executable"
    if [ "$(lipo -archs "$executable")" != "arm64" ]; then
        echo "❌ Public package must contain native arm64 executables: $executable"
        exit 1
    fi
    if /usr/bin/grep -a -F -q "$BUILD_SOURCE_ROOT" "$executable"; then
        echo "❌ Public package contains the local source path: $executable"
        exit 1
    fi
done

if [ -f "icon.png" ]; then
    mkdir -p "$TEMP_DIR/icon.iconset"
    sips -z 16 16 icon.png --out "$TEMP_DIR/icon.iconset/icon_16x16.png" >/dev/null
    sips -z 32 32 icon.png --out "$TEMP_DIR/icon.iconset/icon_16x16@2x.png" >/dev/null
    sips -z 32 32 icon.png --out "$TEMP_DIR/icon.iconset/icon_32x32.png" >/dev/null
    sips -z 64 64 icon.png --out "$TEMP_DIR/icon.iconset/icon_32x32@2x.png" >/dev/null
    sips -z 128 128 icon.png --out "$TEMP_DIR/icon.iconset/icon_128x128.png" >/dev/null
    sips -z 256 256 icon.png --out "$TEMP_DIR/icon.iconset/icon_128x128@2x.png" >/dev/null
    sips -z 256 256 icon.png --out "$TEMP_DIR/icon.iconset/icon_256x256.png" >/dev/null
    sips -z 512 512 icon.png --out "$TEMP_DIR/icon.iconset/icon_256x256@2x.png" >/dev/null
    sips -z 512 512 icon.png --out "$TEMP_DIR/icon.iconset/icon_512x512.png" >/dev/null
    sips -z 1024 1024 icon.png --out "$TEMP_DIR/icon.iconset/icon_512x512@2x.png" >/dev/null
    iconutil -c icns "$TEMP_DIR/icon.iconset" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
    cp "icon.png" "$APP_BUNDLE/Contents/Resources/AppIcon.png"
fi

if [ -f "Ventilador.icon/Assets/fan_halftone.png" ]; then
    cp "Ventilador.icon/Assets/fan_halftone.png" "$APP_BUNDLE/Contents/Resources/fan_halftone.png"
fi

# Learned observations, neural weights and custom cooling profiles belong to
# each Mac. Built-in profiles ship in code; keep every local data file out of
# the package and preserve each user's Application Support state on install.
if [ ! -d "Assets/CoreAI/ThermalShadow.aimodel" ]; then
    echo "❌ The reproducible Core AI shadow model is missing" >&2
    exit 1
fi
mkdir -p "$APP_BUNDLE/Contents/Resources/CoreAI"
cp -R "Assets/CoreAI/ThermalShadow.aimodel" "$APP_BUNDLE/Contents/Resources/CoreAI/"

xml_escape() {
    printf '%s' "$1" | sed \
        -e 's/&/\&amp;/g' \
        -e 's/</\&lt;/g' \
        -e 's/>/\&gt;/g' \
        -e 's/"/\&quot;/g'
}

APP_VERSION_XML="$(xml_escape "$APP_VERSION")"
BUILD_NUMBER_XML="$(xml_escape "$BUILD_NUMBER")"
BUILD_DATE_ISO_XML="$(xml_escape "$BUILD_DATE_ISO")"
BUNDLE_ID_XML="$(xml_escape "$BUNDLE_ID")"
DEVELOPER_TEAM_ID_XML="$(xml_escape "$DEVELOPER_TEAM_ID")"
UPDATE_MANIFEST_URL_XML="$(xml_escape "$UPDATE_MANIFEST_URL")"
UPDATE_PUBLIC_KEY_BASE64_XML="$(xml_escape "$UPDATE_PUBLIC_KEY_BASE64")"
HELPER_NAME_XML="$(xml_escape "$HELPER_NAME")"

cat <<EOF > "$APP_BUNDLE/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>VentiladorMacOS</string>
<key>CFBundleDisplayName</key><string>Ventilador macOS</string>
<key>CFBundleIdentifier</key><string>${BUNDLE_ID_XML}</string>
<key>CFBundleName</key><string>VentiladorMacOS</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${APP_VERSION_XML}</string>
<key>CFBundleVersion</key><string>${BUILD_NUMBER_XML}</string>
<key>VentiladorBuildDateISO</key><string>${BUILD_DATE_ISO_XML}</string>
<key>CFBundleGetInfoString</key><string>Ventilador macOS ${APP_VERSION_XML} · Diego Verdezoto · Team STAT</string>
<key>NSHumanReadableCopyright</key><string>Copyright © 2026 Diego Verdezoto and Team STAT</string>
<key>LSMinimumSystemVersion</key><string>27.0</string>
<key>LSArchitecturePriority</key><array><string>arm64</string></array>
<key>LSRequiresNativeExecution</key><true/>
<key>LSUIElement</key><true/>
<key>LSMultipleInstancesProhibited</key><true/>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
<key>DeveloperTeamIdentifier</key><string>${DEVELOPER_TEAM_ID_XML}</string>
<key>UpdateManifestURL</key><string>${UPDATE_MANIFEST_URL_XML}</string>
<key>UpdateSigningPublicKey</key><string>${UPDATE_PUBLIC_KEY_BASE64_XML}</string>
</dict></plist>
EOF

cat <<EOF > "$DAEMON_PLIST"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>${HELPER_NAME_XML}</string>
<key>BundleProgram</key><string>Contents/MacOS/${HELPER_NAME_XML}</string>
<key>MachServices</key><dict><key>${HELPER_NAME_XML}</key><true/></dict>
<key>RunAtLoad</key><false/>
<key>KeepAlive</key><dict><key>Crashed</key><true/></dict>
<key>ProcessType</key><string>Interactive</string>
<key>ThrottleInterval</key><integer>5</integer>
</dict></plist>
EOF

# Migration-only descriptor. The app never registers this service; it is
# included so SMAppService can identify and unregister the obsolete v3.1 label.
cat <<EOF > "$LEGACY_DAEMON_PLIST"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>${LEGACY_HELPER_NAME}</string>
<key>BundleProgram</key><string>Contents/MacOS/${HELPER_NAME}</string>
<key>MachServices</key><dict><key>${LEGACY_HELPER_NAME}</key><true/></dict>
<key>RunAtLoad</key><false/>
</dict></plist>
EOF

cat <<EOF > "$LEGACY_DAEMON_PLIST_2"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>${LEGACY_HELPER_NAME_2}</string>
<key>BundleProgram</key><string>Contents/MacOS/${HELPER_NAME}</string>
<key>MachServices</key><dict><key>${LEGACY_HELPER_NAME_2}</key><true/></dict>
<key>RunAtLoad</key><false/>
</dict></plist>
EOF

NATIVE_PACKAGE_ROOT="$BUILD_TMP_ROOT/native"
bash Scripts/package_native_extensions.sh "$APP_BUNDLE" "$BIN_DIR" "$SWIFT_SCRATCH" \
    "$BUILD_SOURCE_ROOT" "$NATIVE_PACKAGE_ROOT" "$APP_VERSION" "$BUILD_NUMBER" "$DEVELOPER_TEAM_ID"
WIDGET_BUNDLE="$APP_BUNDLE/Contents/PlugIns/VentiladorWidgets.appex"
bash Scripts/verify_resource_privacy.sh "$APP_BUNDLE/Contents"
plutil -lint "$APP_BUNDLE/Contents/Info.plist" "$DAEMON_PLIST" "$LEGACY_DAEMON_PLIST" "$LEGACY_DAEMON_PLIST_2" \
    "$WIDGET_BUNDLE/Contents/Info.plist"
# Strip all quarantine and provenance extended attributes from the entire bundle.
# This must run after the plists are written so launchd does not log
# "Unknown key: _Quarantined / SHA256" when loading the daemon registration.
xattr -cr "$APP_BUNDLE"

echo "🔏 Signing privileged helper, then the containing app..."
if [ -n "$CODESIGN_IDENTITY" ]; then
    codesign --force --options runtime --timestamp --identifier "${BUNDLE_ID}.widgets" \
        --entitlements "$NATIVE_PACKAGE_ROOT/widget.entitlements" --sign "$CODESIGN_IDENTITY" "$WIDGET_BUNDLE"
    codesign --force --options runtime --timestamp --identifier "$HELPER_NAME" --sign "$CODESIGN_IDENTITY" "$HELPER_PATH"
    codesign --force --options runtime --timestamp --identifier "$BUNDLE_ID" \
        --entitlements "$NATIVE_PACKAGE_ROOT/app.entitlements" --sign "$CODESIGN_IDENTITY" "$APP_BUNDLE"
else
    echo "⚠️ Community Build with ad-hoc signature; Gatekeeper approval is required on first launch"
    codesign --force --options runtime --identifier "${BUNDLE_ID}.widgets" \
        --entitlements "$NATIVE_PACKAGE_ROOT/widget.entitlements" --sign - "$WIDGET_BUNDLE"
    codesign --force --options runtime --identifier "$HELPER_NAME" --sign - "$HELPER_PATH"
    codesign --force --options runtime --identifier "$BUNDLE_ID" --sign - "$APP_BUNDLE"
fi
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
if [[ "$CODESIGN_IDENTITY" == Developer\ ID\ Application:* ]] || [ -n "$DEVELOPER_TEAM_ID" ]; then
    # Fail before creating or notarizing an installer whose updates would be
    # rejected by the Team ID embedded in its own signed Info.plist.
    bash Scripts/verify_signing_team.sh "$DEVELOPER_TEAM_ID" "$APP_BUNDLE" "$HELPER_PATH" "$WIDGET_BUNDLE"
fi

VOLUME_NAME="VentiladorMacOS"
DMG_RW="$BUILD_TMP_ROOT/VentiladorMacOS_RW.dmg"
DMG_BACKGROUND="Assets/dmg_background.png"

if [ ! -f "$DMG_BACKGROUND" ]; then
    echo "🎨 Generating Retina DMG background with gradient aura..."
    swift "Scripts/generate_dmg_background.swift" "$DMG_BACKGROUND"
fi

echo "💿 Creating styled installer DMG volume..."
rm -f "$DMG_RW" "$WORK_DMG"

hdiutil create -size 120m -fs HFS+ -volname "$VOLUME_NAME" "$DMG_RW" -ov -quiet
mkdir "$MOUNT_DIR"
# The private path also lets cleanup recover a partially successful attach.
# Never detach an existing /Volumes entry or address a disk by display name.
DMG_MOUNT_PENDING=1
hdiutil attach "$DMG_RW" -mountpoint "$MOUNT_DIR" -nobrowse -quiet

mkdir -p "$MOUNT_DIR/.background"
cp "$DMG_BACKGROUND" "$MOUNT_DIR/.background/background.png"
cp -R "$APP_BUNDLE" "$MOUNT_DIR/"
ln -s /Applications "$MOUNT_DIR/Applications"

if [ -f "INSTALL.md" ]; then
    cp "INSTALL.md" "$MOUNT_DIR/LEEME - Instalación sin certificado.md"
    SetFile -a V "$MOUNT_DIR/LEEME - Instalación sin certificado.md" 2>/dev/null || true
fi

if [ -f "$APP_BUNDLE/Contents/Resources/AppIcon.icns" ]; then
    cp "$APP_BUNDLE/Contents/Resources/AppIcon.icns" "$MOUNT_DIR/.VolumeIcon.icns"
    SetFile -c icnC "$MOUNT_DIR/.VolumeIcon.icns" 2>/dev/null || true
    SetFile -a C "$MOUNT_DIR" 2>/dev/null || true
    SetFile -a V "$MOUNT_DIR/.VolumeIcon.icns" 2>/dev/null || true
fi

SetFile -a V "$MOUNT_DIR/.background" 2>/dev/null || true

echo "🎨 Applying Finder visual layout and background..."
osascript - "$MOUNT_DIR" <<'APPLESCRIPT' || true
on run argv
set stagingFolder to POSIX file (item 1 of argv) as alias
tell application "Finder"
    tell folder stagingFolder
        open
        delay 1
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {300, 200, 960, 600}
        set theViewOptions to the icon view options of container window
        set arrangement of theViewOptions to not arranged
        set icon size of theViewOptions to 128
        set text size of theViewOptions to 12
        set background picture of theViewOptions to file ".background:background.png"
        set position of item "VentiladorMacOS.app" of container window to {180, 195}
        set position of item "Applications" of container window to {480, 195}
        close
        delay 0.5
        open
        delay 0.5
        update without registering applications
        delay 1
    end tell
end tell
end run
APPLESCRIPT

sync
hdiutil detach "$MOUNT_DIR" -quiet || hdiutil detach "$MOUNT_DIR" -force -quiet
DMG_MOUNT_PENDING=0
hdiutil convert "$DMG_RW" -format UDZO -imagekey zlib-level=9 -o "$WORK_DMG" -ov -quiet
rm -f "$DMG_RW"

if [ -n "$CODESIGN_IDENTITY" ]; then
    codesign --force --timestamp --sign "$CODESIGN_IDENTITY" "$WORK_DMG"
    codesign --verify --strict --verbose=2 "$WORK_DMG"
fi

if [ -n "$NOTARY_PROFILE" ]; then
    echo "📨 Notarizing and stapling final DMG..."
    xcrun notarytool submit "$WORK_DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$WORK_DMG"
    xcrun stapler validate "$WORK_DMG"
fi

if [ -n "$UPDATE_PRIVATE_KEY_PATH" ]; then
    DMG_SHA256="$(shasum -a 256 "$WORK_DMG" | awk '{print $1}')"
    PUBLISHED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    "$BIN_DIR/VentiladorUpdateSigner" create \
        "$UPDATE_PRIVATE_KEY_PATH" \
        "$BUILD_TMP_ROOT/update-manifest.json" \
        "$APP_VERSION" \
        "$BUILD_NUMBER" \
        "27" \
        "$UPDATE_DOWNLOAD_URL" \
        "$DMG_SHA256" \
        "$PUBLISHED_AT" \
        "$UPDATE_RELEASE_NOTES"
fi

REQUIRE_NOTARIZATION="$PUBLIC_RELEASE" EXPECTED_DEVELOPER_TEAM_ID="$DEVELOPER_TEAM_ID" \
    EXPECTED_MACOS_SDK_VERSION="$SDK_VERSION" bash Scripts/verify_release.sh \
    "$WORK_DMG" "$APP_VERSION" "$BUILD_NUMBER"
FINAL_DMG_SHA256="$(shasum -a 256 "$WORK_DMG" | awk '{print $1}')"
printf '%s  %s\n' "$FINAL_DMG_SHA256" "$(basename "$FINAL_DMG")" > "$BUILD_TMP_ROOT/SHA256SUMS.txt"

# Copy every verified output into its destination filesystem before replacing
# any published file. The signed manifest is published last, after its DMG.
stage_release_output "$WORK_DMG" "$FINAL_DMG"
stage_release_output "$BUILD_TMP_ROOT/SHA256SUMS.txt" "$(pwd)/SHA256SUMS.txt"
if [ -n "$UPDATE_PRIVATE_KEY_PATH" ]; then
    stage_release_output "$BUILD_TMP_ROOT/update-manifest.json" "$UPDATE_MANIFEST_OUTPUT"
fi
for ((release_index = 0; release_index < ${#RELEASE_OUTPUT_PATHS[@]}; release_index++)); do
    # Count the attempt before rename so a signal immediately afterward also
    # restores this output; restoring an unchanged output is safe on failure.
    RELEASE_REPLACED_COUNT=$((release_index + 1))
    mv -f "${RELEASE_STAGED_PATHS[$release_index]}" "${RELEASE_OUTPUT_PATHS[$release_index]}"
done
RELEASE_PUBLICATION_COMPLETE=1
echo "✅ DMG: $FINAL_DMG"
echo "✅ SHA-256: $FINAL_DMG_SHA256"
if [ -n "$UPDATE_PRIVATE_KEY_PATH" ]; then
    echo "✅ Signed update manifest: ${RELEASE_OUTPUT_PATHS[${#RELEASE_OUTPUT_PATHS[@]}-1]}"
fi
