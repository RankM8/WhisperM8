#!/bin/bash
# WhisperM8 DMG Builder
# Creates a distributable DMG file and optionally signs/notarizes it.

set -euo pipefail

APP_NAME="WhisperM8"
APP_BUNDLE="${APP_NAME}.app"
INFO_PLIST="WhisperM8/Info.plist"
ENTITLEMENTS="WhisperM8/WhisperM8.entitlements"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${INFO_PLIST}")
DMG_DIR="dist"
DMG_VERSIONED_PATH="${DMG_DIR}/${APP_NAME}-${VERSION}.dmg"
DMG_LATEST_PATH="${DMG_DIR}/${APP_NAME}.dmg"
STAGING_DIR="${DMG_DIR}/staging"

DEVELOPER_ID_APPLICATION="${DEVELOPER_ID_APPLICATION:-}"
NOTARYTOOL_PROFILE="${NOTARYTOOL_PROFILE:-}"
APPLE_ID="${APPLE_ID:-}"
APPLE_TEAM_ID="${APPLE_TEAM_ID:-}"
APPLE_APP_SPECIFIC_PASSWORD="${APPLE_APP_SPECIFIC_PASSWORD:-}"

echo "📦 Building ${APP_NAME} DMG (${VERSION})"
echo "======================================="
echo ""

# Build release
echo "1. Building release app bundle..."
# Das lokale Entwicklungszertifikat gehört nicht ins ausgelieferte Paket.
make build DMG_BUILD=1

# Re-sign with Developer ID when configured. Otherwise keep the ad-hoc signature.
if [[ -n "${DEVELOPER_ID_APPLICATION}" ]]; then
    echo "2. Signing app with Developer ID (inside-out)..."
    # P8: Inside-out-Signing statt deprecated `--deep` — erst eingebettete
    # Frameworks/Helper (sobald vorhanden, z. B. Sparkle-XPC-Services), dann
    # das Bundle selbst. `--deep` überschreibt Entitlements eingebetteter
    # Binaries und ist von Apple offiziell abgekündigt.
    find "${APP_BUNDLE}/Contents/Frameworks" -depth \( -name "*.framework" -o -name "*.dylib" -o -name "*.xpc" -o -name "*.app" \) -print0 2>/dev/null \
        | while IFS= read -r -d '' nested; do
            codesign --force --options runtime --timestamp \
                --preserve-metadata=entitlements \
                --sign "${DEVELOPER_ID_APPLICATION}" \
                "${nested}"
        done
    codesign --force --options runtime --timestamp \
        --entitlements "${ENTITLEMENTS}" \
        --sign "${DEVELOPER_ID_APPLICATION}" \
        "${APP_BUNDLE}"
else
    echo "2. Developer ID not configured; keeping ad-hoc signature."
    echo "   WARNING: Unsigned/ad-hoc builds are blocked by Gatekeeper on other Macs."
fi

echo "3. Verifying app signature..."
codesign --verify --deep --strict --verbose=4 "${APP_BUNDLE}"
if [[ -z "${DEVELOPER_ID_APPLICATION}" ]]; then
    signature=$(codesign -dv "${APP_BUNDLE}" 2>&1)
    if ! grep -qx 'Signature=adhoc' <<< "$signature"; then
        echo "Fehler: Für das DMG wurde keine Ad-hoc-Signatur erstellt." >&2
        exit 1
    fi
fi
# Das Homebrew-Paket setzt Apple Silicon voraus.
# lipo erwartet die Datei vor dem Befehl, sonst bricht es mit dem Hilfetext ab.
lipo "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}" -verify_arch arm64

# Create staging directory
echo "4. Preparing DMG contents..."
rm -rf "${STAGING_DIR}"
mkdir -p "${STAGING_DIR}"
mkdir -p "${DMG_DIR}"

# Copy app bundle
cp -R "${APP_BUNDLE}" "${STAGING_DIR}/"

cat > "${STAGING_DIR}/LIES MICH.txt" << 'EOF'
WhisperM8 installieren oder aktualisieren
=========================================

Homebrew lädt das passende Paket und prüft die Prüfsumme. Kopiere die App
nicht von Hand. Öffne das Terminal und nutze den passenden Befehl:

Erste Installation: brew install --cask rankm8/tap/whisperm8
Update:             brew upgrade --cask whisperm8

Lass laufende Chats vor einem Update fertig arbeiten und beende WhisperM8.
Starte die App anschließend aus dem Ordner „Programme“.

Hilfe: https://github.com/RankM8/WhisperM8#troubleshooting
EOF

# Remove old DMGs if they exist
rm -f "${DMG_VERSIONED_PATH}" "${DMG_LATEST_PATH}"

# Create DMG
echo "5. Creating DMG..."
hdiutil create -volname "${APP_NAME}" \
    -srcfolder "${STAGING_DIR}" \
    -ov -format UDZO \
    "${DMG_VERSIONED_PATH}"

# Sign DMG for distribution if we have Developer ID
if [[ -n "${DEVELOPER_ID_APPLICATION}" ]]; then
    echo "6. Signing DMG..."
    codesign --force --timestamp \
        --sign "${DEVELOPER_ID_APPLICATION}" \
        "${DMG_VERSIONED_PATH}"

    # Optional notarization
    if [[ -n "${NOTARYTOOL_PROFILE}" ]]; then
        echo "7. Notarizing DMG with keychain profile '${NOTARYTOOL_PROFILE}'..."
        xcrun notarytool submit "${DMG_VERSIONED_PATH}" \
            --keychain-profile "${NOTARYTOOL_PROFILE}" \
            --wait
        xcrun stapler staple "${DMG_VERSIONED_PATH}"
    elif [[ -n "${APPLE_ID}" && -n "${APPLE_TEAM_ID}" && -n "${APPLE_APP_SPECIFIC_PASSWORD}" ]]; then
        echo "7. Notarizing DMG with Apple ID credentials (Passwort über @env, nicht in argv)..."
        xcrun notarytool submit "${DMG_VERSIONED_PATH}" \
            --apple-id "${APPLE_ID}" \
            --team-id "${APPLE_TEAM_ID}" \
            --password "@env:APPLE_APP_SPECIFIC_PASSWORD" \
            --wait
        xcrun stapler staple "${DMG_VERSIONED_PATH}"
    else
        echo "7. Notarization credentials not configured; skipping notarization."
    fi
fi

# Ohne diesen Beleg gibt es kein fertiges Paket: 2.29.0 und 2.30.0 starteten nur
# auf dem Mac, auf dem sie gebaut wurden.
echo "Startprobe ohne Build-Ordner..."
if ! scripts/verify-dmg-start.sh "${DMG_VERSIONED_PATH}"; then
    mv "${DMG_VERSIONED_PATH}" "${DMG_VERSIONED_PATH%.dmg}-STARTET-NICHT.dmg"
    exit 1
fi

# Create stable filename for GitHub latest-download links
cp "${DMG_VERSIONED_PATH}" "${DMG_LATEST_PATH}"

# Cleanup
rm -rf "${STAGING_DIR}"

echo ""
echo "✅ DMG erstellt:"
echo "   - ${DMG_VERSIONED_PATH}"
echo "   - ${DMG_LATEST_PATH}"
echo ""
echo "Größe: $(du -h "${DMG_VERSIONED_PATH}" | cut -f1)"
