#!/bin/bash
# Explicit installation only. Normal builds and quality checks never download tools.
set -euo pipefail
umask 077

SWIFTLINT_VERSION="0.65.1"
SWIFTLINT_ARCHIVE_SHA256="c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0"
SWIFTLINT_ARCHIVE_URL="https://github.com/realm/SwiftLint/releases/download/${SWIFTLINT_VERSION}/portable_swiftlint.zip"
TOOLS_DIRECTORY="${VENTILADOR_TOOLS_DIR:-${HOME}/Library/Caches/VentiladorMacOS/tools}"
INSTALL_DIRECTORY="${TOOLS_DIRECTORY}/swiftlint/${SWIFTLINT_VERSION}"

if [ "${1:-}" = "--help" ] && [ "$#" -eq 1 ]; then
    echo "Usage: bash Scripts/bootstrap_tools.sh"
    echo "Installs the pinned SwiftLint ${SWIFTLINT_VERSION} release after SHA-256 verification."
    echo "Destination: ${INSTALL_DIRECTORY}"
    echo "Set VENTILADOR_TOOLS_DIR to use a different absolute cache directory."
    exit 0
elif [ "$#" -ne 0 ]; then
    echo "Usage: bash Scripts/bootstrap_tools.sh" >&2
    exit 64
fi

case "$TOOLS_DIRECTORY" in
    /*) ;;
    *) echo "VENTILADOR_TOOLS_DIR must be an absolute directory path." >&2; exit 64 ;;
esac
if [ "$(uname -s)" != "Darwin" ]; then
    echo "This bootstrap installs the macOS SwiftLint binary; run it on macOS." >&2
    exit 69
fi

if [ -x "${INSTALL_DIRECTORY}/swiftlint" ] && \
   [ "$("${INSTALL_DIRECTORY}/swiftlint" version)" = "$SWIFTLINT_VERSION" ]; then
    echo "SwiftLint ${SWIFTLINT_VERSION} is already installed at ${INSTALL_DIRECTORY}/swiftlint"
    exit 0
fi

mkdir -p "${TOOLS_DIRECTORY}/swiftlint"
STAGING_DIRECTORY="$(mktemp -d "${TOOLS_DIRECTORY}/swiftlint/.install.XXXXXX")"
cleanup() {
    if [ -e "${STAGING_DIRECTORY}/previous" ] && [ ! -e "$INSTALL_DIRECTORY" ]; then
        if ! mv "${STAGING_DIRECTORY}/previous" "$INSTALL_DIRECTORY"; then
            echo "Previous installation preserved at ${STAGING_DIRECTORY}/previous" >&2
            return
        fi
    fi
    rm -rf "$STAGING_DIRECTORY"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo "Downloading official SwiftLint ${SWIFTLINT_VERSION} release…"
/usr/bin/curl --fail --location --proto '=https' --proto-redir '=https' \
    --tlsv1.2 --retry 2 --connect-timeout 15 --max-time 240 \
    --output "${STAGING_DIRECTORY}/swiftlint.zip" "$SWIFTLINT_ARCHIVE_URL"
DOWNLOADED_SHA256="$(/usr/bin/shasum -a 256 "${STAGING_DIRECTORY}/swiftlint.zip" | /usr/bin/awk '{ print $1 }')"
if [ "$DOWNLOADED_SHA256" != "$SWIFTLINT_ARCHIVE_SHA256" ]; then
    echo "SwiftLint archive checksum mismatch. The download was rejected before extraction or execution." >&2
    exit 65
fi

mkdir "${STAGING_DIRECTORY}/payload"
/usr/bin/ditto -x -k "${STAGING_DIRECTORY}/swiftlint.zip" "${STAGING_DIRECTORY}/payload"
STAGED_EXECUTABLE="${STAGING_DIRECTORY}/payload/swiftlint"
if [ ! -x "$STAGED_EXECUTABLE" ] || [ "$("$STAGED_EXECUTABLE" version)" != "$SWIFTLINT_VERSION" ]; then
    echo "The verified archive did not contain a runnable SwiftLint ${SWIFTLINT_VERSION}." >&2
    exit 65
fi

# Keep an incomplete previous installation until the verified replacement is ready.
if [ -e "$INSTALL_DIRECTORY" ]; then
    mv "$INSTALL_DIRECTORY" "${STAGING_DIRECTORY}/previous"
fi
if ! mv "${STAGING_DIRECTORY}/payload" "$INSTALL_DIRECTORY"; then
    if [ -e "${STAGING_DIRECTORY}/previous" ]; then
        mv "${STAGING_DIRECTORY}/previous" "$INSTALL_DIRECTORY"
    fi
    exit 74
fi
echo "Installed SwiftLint ${SWIFTLINT_VERSION} at ${INSTALL_DIRECTORY}/swiftlint"
