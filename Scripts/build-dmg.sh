#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-1.0.0}"
ARCH="$(uname -m)"
RELEASE_DIR="$ROOT/release"
STAGING_DIR="$RELEASE_DIR/.dmg-staging"
APP_SRC="${APP_SRC:-/Applications/PrismDrop.app}"
DMG_NAME="PrismDrop-${VERSION}-macOS-${ARCH}.dmg"
DMG_PATH="$RELEASE_DIR/$DMG_NAME"
EXT_ZIP="$RELEASE_DIR/PrismDrop-Chromium-Extension-${VERSION}.zip"

if [[ ! -d "$APP_SRC" ]]; then
  APP_SRC="$ROOT/dist/PrismDrop.app"
fi

if [[ ! -d "$APP_SRC" ]]; then
  echo "PrismDrop.app not found — building first…"
  "$ROOT/Scripts/build-app-bundle.sh"
  APP_SRC="$ROOT/dist/PrismDrop.app"
fi

mkdir -p "$RELEASE_DIR"
rm -rf "$STAGING_DIR" "$DMG_PATH" "$EXT_ZIP"
mkdir -p "$STAGING_DIR"

echo "Staging PrismDrop.app from ${APP_SRC}..."
cp -R "$APP_SRC" "$STAGING_DIR/PrismDrop.app"
ln -s /Applications "$STAGING_DIR/Applications"

# Include a quick install helper for Chromium Native Messaging inside the DMG
cp "$ROOT/Scripts/install-native-host.sh" "$STAGING_DIR/Install Browser Bridge.command"
chmod +x "$STAGING_DIR/Install Browser Bridge.command"

if [[ -f "$ROOT/Assets/AppIcon.icns" ]]; then
  cp "$ROOT/Assets/AppIcon.icns" "$STAGING_DIR/.VolumeIcon.icns"
fi

echo "Creating compressed DMG -> ${DMG_PATH}..."
hdiutil create \
  -volname "PrismDrop ${VERSION}" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_PATH"

rm -rf "$STAGING_DIR"

echo "Packaging Chromium Extension ZIP -> ${EXT_ZIP}..."
if [[ ! -d "$ROOT/BrowserExtension/dist/chromium" ]]; then
  (cd "$ROOT/BrowserExtension" && node build.mjs)
fi
(cd "$ROOT/BrowserExtension/dist" && zip -qr "$EXT_ZIP" chromium)

echo "Generating SHA256SUMS.txt…"
(cd "$RELEASE_DIR" && shasum -a 256 "$DMG_NAME" "$(basename "$EXT_ZIP")" > SHA256SUMS.txt)

echo ""
echo "Release artifacts ready in $RELEASE_DIR:"
ls -lh "$DMG_PATH" "$EXT_ZIP" "$RELEASE_DIR/SHA256SUMS.txt"
cat "$RELEASE_DIR/SHA256SUMS.txt"
