#!/bin/bash
# macOS 27 Apple Silicon package. Developer ID builds fail closed unless every
# signing, notarization, and signed-update input is present.

set -euo pipefail

APP_VERSION="${APP_VERSION:-3.3.4}"
BUILD_NUMBER="${BUILD_NUMBER:-334}"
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
UPDATE_RELEASE_NOTES="${UPDATE_RELEASE_NOTES:-Ventilador macOS ${APP_VERSION}: aprendizaje persistente con respaldo, historial inteligente verificable y menor consumo en segundo plano.}"

if [ -z "${DEVELOPER_DIR:-}" ]; then
    if [ -d "/Applications/Xcode-beta.app/Contents/Developer" ]; then
        DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"
    else
        DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    fi
fi
export DEVELOPER_DIR
export MACOSX_DEPLOYMENT_TARGET=27.0
BUILD_SOURCE_ROOT="$(pwd -P)"
SWIFT_PRIVACY_FLAGS=(
    -Xswiftc -debug-prefix-map
    -Xswiftc "${BUILD_SOURCE_ROOT}=VentiladorMacOS"
    -Xswiftc -file-prefix-map
    -Xswiftc "${BUILD_SOURCE_ROOT}=VentiladorMacOS"
    -Xcc "-fdebug-prefix-map=${BUILD_SOURCE_ROOT}=VentiladorMacOS"
    -Xcc "-ffile-prefix-map=${BUILD_SOURCE_ROOT}=VentiladorMacOS"
)

SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
if [[ "$SDK_VERSION" != 27.* ]]; then
    echo "❌ macOS 27 SDK required; active SDK is $SDK_VERSION"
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
SWIFT_SCRATCH="/tmp/VentiladorMacOSSwiftBuild"
rm -rf "$SWIFT_SCRATCH"
xcrun swift build -c release --disable-sandbox --scratch-path "$SWIFT_SCRATCH" \
    -Xswiftc -strict-concurrency=complete \
    -Xswiftc -warn-concurrency \
    "${SWIFT_PRIVACY_FLAGS[@]}"
BIN_DIR="$(xcrun swift build -c release --scratch-path "$SWIFT_SCRATCH" --show-bin-path)"

if [ -n "$UPDATE_PRIVATE_KEY_PATH" ]; then
    DERIVED_PUBLIC_KEY="$("$BIN_DIR/VentiladorUpdateSigner" public "$UPDATE_PRIVATE_KEY_PATH")"
    if [ -n "$UPDATE_PUBLIC_KEY_BASE64" ] && [ "$DERIVED_PUBLIC_KEY" != "$UPDATE_PUBLIC_KEY_BASE64" ]; then
        echo "❌ Update public key does not match the private key"
        exit 1
    fi
    UPDATE_PUBLIC_KEY_BASE64="$DERIVED_PUBLIC_KEY"
fi

TEMP_DIR="/tmp/VentiladorMacOSBuild"
WORK_DMG="/tmp/VentiladorMacOS-${BUILD_NUMBER}.dmg"
FINAL_DMG="${FINAL_DMG:-$(pwd)/VentiladorMacOS-${APP_VERSION}-AppleSilicon.dmg}"
APP_BUNDLE="$TEMP_DIR/VentiladorMacOS.app"
HELPER_PATH="$APP_BUNDLE/Contents/Library/HelperTools/$HELPER_NAME"
DAEMON_PLIST="$APP_BUNDLE/Contents/Library/LaunchDaemons/$HELPER_NAME.plist"
LEGACY_DAEMON_PLIST="$APP_BUNDLE/Contents/Library/LaunchDaemons/$LEGACY_HELPER_NAME.plist"
LEGACY_DAEMON_PLIST_2="$APP_BUNDLE/Contents/Library/LaunchDaemons/$LEGACY_HELPER_NAME_2.plist"

rm -rf "$TEMP_DIR"
mkdir -p "$TEMP_DIR/dmg_source"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
mkdir -p "$APP_BUNDLE/Contents/Library/HelperTools"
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
fi

cat <<EOF > "$APP_BUNDLE/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>VentiladorMacOS</string>
<key>CFBundleDisplayName</key><string>Ventilador macOS</string>
<key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
<key>CFBundleName</key><string>VentiladorMacOS</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${APP_VERSION}</string>
<key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
<key>VentiladorBuildDateISO</key><string>${BUILD_DATE_ISO}</string>
<key>CFBundleGetInfoString</key><string>Ventilador macOS ${APP_VERSION} · Diego Verdezoto · Team STAT</string>
<key>NSHumanReadableCopyright</key><string>Copyright © 2026 Diego Verdezoto and Team STAT</string>
<key>LSMinimumSystemVersion</key><string>27.0</string>
<key>LSArchitecturePriority</key><array><string>arm64</string></array>
<key>LSRequiresNativeExecution</key><true/>
<key>LSUIElement</key><true/>
<key>LSMultipleInstancesProhibited</key><true/>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
<key>DeveloperTeamIdentifier</key><string>${DEVELOPER_TEAM_ID}</string>
<key>UpdateManifestURL</key><string>${UPDATE_MANIFEST_URL}</string>
<key>UpdateSigningPublicKey</key><string>${UPDATE_PUBLIC_KEY_BASE64}</string>
</dict></plist>
EOF

cat <<EOF > "$DAEMON_PLIST"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>${HELPER_NAME}</string>
<key>BundleProgram</key><string>Contents/Library/HelperTools/${HELPER_NAME}</string>
<key>AssociatedBundleIdentifiers</key><array><string>${BUNDLE_ID}</string></array>
<key>MachServices</key><dict><key>${HELPER_NAME}</key><true/></dict>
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
<key>BundleProgram</key><string>Contents/Library/HelperTools/${HELPER_NAME}</string>
<key>AssociatedBundleIdentifiers</key><array><string>${BUNDLE_ID}</string></array>
<key>MachServices</key><dict><key>${LEGACY_HELPER_NAME}</key><true/></dict>
<key>RunAtLoad</key><false/>
</dict></plist>
EOF

cat <<EOF > "$LEGACY_DAEMON_PLIST_2"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>${LEGACY_HELPER_NAME_2}</string>
<key>BundleProgram</key><string>Contents/Library/HelperTools/${HELPER_NAME}</string>
<key>AssociatedBundleIdentifiers</key><array><string>${BUNDLE_ID}</string></array>
<key>MachServices</key><dict><key>${LEGACY_HELPER_NAME_2}</key><true/></dict>
<key>RunAtLoad</key><false/>
</dict></plist>
EOF

plutil -lint "$APP_BUNDLE/Contents/Info.plist" "$DAEMON_PLIST" "$LEGACY_DAEMON_PLIST" "$LEGACY_DAEMON_PLIST_2"
xattr -cr "$APP_BUNDLE"

echo "🔏 Signing privileged helper, then the containing app..."
if [ -n "$CODESIGN_IDENTITY" ]; then
    codesign --force --options runtime --timestamp --identifier "$HELPER_NAME" --sign "$CODESIGN_IDENTITY" "$HELPER_PATH"
    codesign --force --options runtime --timestamp --identifier "$BUNDLE_ID" --sign "$CODESIGN_IDENTITY" "$APP_BUNDLE"
else
    echo "⚠️ Community Build with ad-hoc signature; Gatekeeper approval is required on first launch"
    codesign --force --options runtime --identifier "$HELPER_NAME" --sign - "$HELPER_PATH"
    codesign --force --options runtime --identifier "$BUNDLE_ID" --sign - "$APP_BUNDLE"
fi
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

cp -R "$APP_BUNDLE" "$TEMP_DIR/dmg_source/"
ln -s /Applications "$TEMP_DIR/dmg_source/Applications"
cp "INSTALL.md" "$TEMP_DIR/dmg_source/LEEME - Instalación sin certificado.md"
rm -f "$WORK_DMG" "$FINAL_DMG"
diskutil image create from \
    --volumeName "VentiladorMacOS" \
    --format UDZO \
    "$TEMP_DIR/dmg_source" \
    "$WORK_DMG"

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
        "$UPDATE_MANIFEST_OUTPUT" \
        "$APP_VERSION" \
        "$BUILD_NUMBER" \
        "27" \
        "$UPDATE_DOWNLOAD_URL" \
        "$DMG_SHA256" \
        "$PUBLISHED_AT" \
        "$UPDATE_RELEASE_NOTES"
fi

mv "$WORK_DMG" "$FINAL_DMG"
FINAL_DMG_SHA256="$(shasum -a 256 "$FINAL_DMG" | awk '{print $1}')"
printf '%s  %s\n' "$FINAL_DMG_SHA256" "$(basename "$FINAL_DMG")" > SHA256SUMS.txt
rm -rf "$TEMP_DIR"
rm -rf "$SWIFT_SCRATCH"
echo "✅ DMG: $FINAL_DMG"
echo "✅ SHA-256: $FINAL_DMG_SHA256"
if [ -f "$UPDATE_MANIFEST_OUTPUT" ]; then
    echo "✅ Signed update manifest: $(pwd)/$UPDATE_MANIFEST_OUTPUT"
fi
