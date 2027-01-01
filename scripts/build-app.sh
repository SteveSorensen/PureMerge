#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:-0.1.0}"
APP_NAME="Media Manager"
BUNDLE_ID="com.stevesorensen.MediaManager"
DIST_DIR="dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"

echo "Building MediaManagerApp (release)..."
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
BIN_PATH="${BIN_DIR}/MediaManagerApp"
CLI_PATH="${BIN_DIR}/mediamanager"
RESOURCE_BUNDLE="${BIN_DIR}/MediaManager_MediaManagerApp.bundle"

rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/MediaManager"
chmod +x "${APP_BUNDLE}/Contents/MacOS/MediaManager"

if [ -f "${CLI_PATH}" ]; then
  cp "${CLI_PATH}" "${APP_BUNDLE}/Contents/MacOS/mediamanager"
  chmod +x "${APP_BUNDLE}/Contents/MacOS/mediamanager"
fi

if [ -d "${RESOURCE_BUNDLE}" ]; then
  cp -R "${RESOURCE_BUNDLE}" "${APP_BUNDLE}/Contents/Resources/"
fi

if [ -f "Assets/AppIcon.icns" ]; then
  cp "Assets/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>MediaManager</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Folders and Files</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.folder</string>
                <string>public.item</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

# Prefer a local Apple Development / Developer ID certificate so macOS Keychain
# keeps trusting the app across rebuilds; fall back to ad-hoc signing otherwise.
SIGN_IDENTITY="${MEDIAMANAGER_SIGN_IDENTITY:-}"
if [ -z "${SIGN_IDENTITY}" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -E 'Apple Development|Developer ID Application' \
    | head -n 1 \
    | sed -E 's/.*"([^"]+)".*/\1/' || true)"
fi
if [ -n "${SIGN_IDENTITY}" ]; then
  echo "Signing with identity: ${SIGN_IDENTITY}"
  codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
else
  echo "No local signing identity found; using ad-hoc signing (-)"
  codesign --force --deep --sign - "${APP_BUNDLE}"
fi

ZIP_NAME="MediaManager-v${VERSION}-macos.zip"
(cd "${DIST_DIR}" && ditto -c -k --sequesterRsrc --keepParent "${APP_NAME}.app" "${ZIP_NAME}")
SHA="$(shasum -a 256 "${DIST_DIR}/${ZIP_NAME}" | awk '{print $1}')"

echo "Built: ${DIST_DIR}/${ZIP_NAME}"
echo "SHA256: ${SHA}"
