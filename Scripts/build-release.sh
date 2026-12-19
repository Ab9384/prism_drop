#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-1.0.1}"
ARCH="$(uname -m)"
RELEASE_DIR="$ROOT/release"
WORK_DIR="$RELEASE_DIR/.work"
APP_STAGE="$WORK_DIR/root/Applications/PrismDrop.app"
SCRIPTS_DIR="$WORK_DIR/scripts"
RES_DIR="$WORK_DIR/resources"
ENT="$ROOT/MacApp/SafariExtension/SafariExtension.entitlements"
APP_ENT="$ROOT/MacApp/Entitlements/PrismDrop.entitlements"
VENDOR_ENT="$ROOT/MacApp/Entitlements/VendorBinary.entitlements"
NOTARY_PROFILE="${NOTARY_PROFILE:-PrismDropNotary}"

# Auto-detect paid Apple Developer ID certificates in the login keychain (for public notarized distribution)
DEV_ID_APP="${DEV_ID_APP:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application:/ {print $2; exit}' || true)}"
DEV_ID_INSTALLER="${DEV_ID_INSTALLER:-$(security find-identity -v 2>/dev/null | awk -F'"' '/Developer ID Installer:/ {print $2; exit}' || true)}"

PKG_OUT="$RELEASE_DIR/PrismDrop-macOS-${ARCH}.pkg"
ZIP_OUT="$RELEASE_DIR/PrismDrop-macOS-${ARCH}.zip"
EXT_ZIP="$RELEASE_DIR/PrismDrop-Chromium-Extension.zip"

# Ensure fresh dist/PrismDrop.app exists
if [[ ! -d "$ROOT/dist/PrismDrop.app" ]]; then
  echo "Building PrismDrop.app bundle..."
  "$ROOT/Scripts/build-app-bundle.sh"
fi

if [[ ! -d "$ROOT/BrowserExtension/dist/chromium" ]]; then
  echo "Building browser extensions..."
  "$ROOT/BrowserExtension/build.sh"
fi

rm -rf "$WORK_DIR" "$PKG_OUT" "$ZIP_OUT" "$EXT_ZIP" "$RELEASE_DIR/SHA256SUMS.txt"
mkdir -p "$WORK_DIR/root/Applications" "$SCRIPTS_DIR" "$RES_DIR"

echo "Staging PrismDrop.app for public distribution..."
cp -R "$ROOT/dist/PrismDrop.app" "$APP_STAGE"

# Embed ready-to-load Chromium extension inside Resources for 1-click installer / PKG
rm -rf "$APP_STAGE/Contents/Resources/ChromiumExtension"
cp -R "$ROOT/BrowserExtension/dist/chromium" "$APP_STAGE/Contents/Resources/ChromiumExtension"

# Sign inner-to-outer: use Developer ID Application + Hardened Runtime if available, else ad-hoc (-)
if [[ -n "$DEV_ID_APP" ]]; then
  echo "Signing release bundle with: ${DEV_ID_APP} (Hardened Runtime + Timestamp)..."
  for bin in \
    "$APP_STAGE/Contents/Resources/ffmpeg" \
    "$APP_STAGE/Contents/Resources/yt-dlp" \
    "$APP_STAGE/Contents/Resources/rqbit"; do
    if [[ -f "$bin" ]]; then
      codesign --force --sign "$DEV_ID_APP" --options runtime --timestamp --entitlements "$VENDOR_ENT" "$bin"
    fi
  done
  codesign --force --sign "$DEV_ID_APP" --options runtime --timestamp "$APP_STAGE/Contents/MacOS/prismdrop-host"
  codesign --force --sign "$DEV_ID_APP" --options runtime --timestamp --entitlements "$ENT" "$APP_STAGE/Contents/PlugIns/PrismDropSafariExtension.appex"
  codesign --force --sign "$DEV_ID_APP" --options runtime --timestamp --entitlements "$APP_ENT" "$APP_STAGE"
  codesign --verify --deep --strict "$APP_STAGE"
  echo "Developer ID Application signature verified."
else
  echo "No 'Developer ID Application' certificate found — ad-hoc signing release bundle..."
  for bin in \
    "$APP_STAGE/Contents/Resources/ffmpeg" \
    "$APP_STAGE/Contents/Resources/yt-dlp" \
    "$APP_STAGE/Contents/Resources/rqbit" \
    "$APP_STAGE/Contents/MacOS/prismdrop-host"; do
    if [[ -f "$bin" ]]; then
      codesign --force --sign - --timestamp=none "$bin"
    fi
  done
  codesign --force --sign - --timestamp=none --entitlements "$ENT" "$APP_STAGE/Contents/PlugIns/PrismDropSafariExtension.appex"
  codesign --force --sign - --timestamp=none "$APP_STAGE"
  codesign --verify --deep --strict "$APP_STAGE"
  echo "Release bundle signature verified (ad-hoc)."
fi

# 1. Build portable ZIP (preserves symlinks, xattrs & signatures; used by install.sh & direct download)
echo "Creating ${ZIP_OUT}..."
ditto -c -k --sequesterRsrc --keepParent "$APP_STAGE" "$ZIP_OUT"

# 2. Build standalone Chromium Extension ZIP
echo "Creating ${EXT_ZIP}..."
(cd "$ROOT/BrowserExtension/dist" && zip -qr "$EXT_ZIP" chromium)

# 3. Build native macOS .pkg installer with automatic postinstall setup
cat > "$SCRIPTS_DIR/postinstall" <<'POSTINSTALL'
#!/usr/bin/env bash
set -euo pipefail

APP_PATH="/Applications/PrismDrop.app"
HOST_BIN="${APP_PATH}/Contents/MacOS/prismdrop-host"
HOST_NAME="com.prismdrop.host"
EXT_ID="poggiabfaikdjpebnllblmadjpanjjfi"

# Clear quarantine on installed app
xattr -dr com.apple.quarantine "$APP_PATH" 2>/dev/null || true

# Determine the active desktop user (Installer runs postinstall as root)
CONSOLE_USER="$(stat -f%Su /dev/console 2>/dev/null || echo "")"
if [[ -z "$CONSOLE_USER" || "$CONSOLE_USER" == "root" ]]; then
  exit 0
fi
USER_HOME="$(dscl . -read "/Users/${CONSOLE_USER}" NFSHomeDirectory 2>/dev/null | awk '{print $2}' || echo "/Users/${CONSOLE_USER}")"

# Register app & Safari Web Extension for the logged-in user
sudo -u "$CONSOLE_USER" /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_PATH" 2>/dev/null || true
if [[ -d "${APP_PATH}/Contents/PlugIns/PrismDropSafariExtension.appex" ]]; then
  sudo -u "$CONSOLE_USER" pluginkit -a "${APP_PATH}/Contents/PlugIns/PrismDropSafariExtension.appex" 2>/dev/null || true
fi

# Install Chromium Native Messaging manifests for all detected browsers
MANIFEST_JSON=$(cat <<JSON
{
  "name": "${HOST_NAME}",
  "description": "PrismDrop Native Messaging Host for Chromium browsers",
  "path": "${HOST_BIN}",
  "type": "stdio",
  "allowed_origins": [
    "chrome-extension://${EXT_ID}/"
  ]
}
JSON
)

TARGETS=(
  "${USER_HOME}/Library/Application Support/Google/Chrome/NativeMessagingHosts"
  "${USER_HOME}/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts"
  "${USER_HOME}/Library/Application Support/Microsoft Edge/NativeMessagingHosts"
  "${USER_HOME}/Library/Application Support/Arc/User Data/NativeMessagingHosts"
  "${USER_HOME}/Library/Application Support/Vivaldi/NativeMessagingHosts"
  "${USER_HOME}/Library/Application Support/Chromium/NativeMessagingHosts"
)

for dir in "${TARGETS[@]}"; do
  parent="$(dirname "$dir")"
  if [[ -d "$parent" ]]; then
    sudo -u "$CONSOLE_USER" mkdir -p "$dir" 2>/dev/null || true
    printf '%s\n' "$MANIFEST_JSON" > "${dir}/${HOST_NAME}.json"
    chown "$CONSOLE_USER":staff "${dir}/${HOST_NAME}.json" 2>/dev/null || true
  fi
done

# Copy unpacked Chromium extension to a convenient folder for Load Unpacked
EXT_DEST="${USER_HOME}/Library/Application Support/PrismDrop/ChromiumExtension"
if [[ -d "${APP_PATH}/Contents/Resources/ChromiumExtension" ]]; then
  sudo -u "$CONSOLE_USER" mkdir -p "$(dirname "$EXT_DEST")"
  rm -rf "$EXT_DEST"
  cp -R "${APP_PATH}/Contents/Resources/ChromiumExtension" "$EXT_DEST"
  chown -R "$CONSOLE_USER":staff "$EXT_DEST" 2>/dev/null || true
fi

exit 0
POSTINSTALL
chmod +x "$SCRIPTS_DIR/postinstall"

cat > "$RES_DIR/welcome.html" <<HTML
<!doctype html>
<html>
<body style="font-family: -apple-system, BlinkMacSystemFont, sans-serif; font-size: 13px; line-height: 1.5; padding: 12px;">
  <h2>Welcome to PrismDrop ${VERSION}</h2>
  <p>This installer installs <strong>PrismDrop.app</strong> into your <code>/Applications</code> folder and automatically configures:</p>
  <ul>
    <li>The bundled <strong>Safari Web Extension</strong></li>
    <li>The <strong>Native Messaging Bridge</strong> for Chrome, Brave, Arc, Edge, and Vivaldi</li>
    <li>Self-contained <code>ffmpeg</code>, <code>yt-dlp</code>, and <code>rqbit</code> engines (zero Homebrew required)</li>
  </ul>
</body>
</html>
HTML

cat > "$RES_DIR/conclusion.html" <<HTML
<!doctype html>
<html>
<body style="font-family: -apple-system, BlinkMacSystemFont, sans-serif; font-size: 13px; line-height: 1.5; padding: 12px;">
  <h2>PrismDrop is Installed!</h2>
  <p><strong>Enable Browser Capture:</strong></p>
  <ul>
    <li><strong>Safari:</strong> Open <em>Safari &rarr; Settings (&#x2318;,) &rarr; Extensions</em>, enable <strong>PrismDrop</strong>, and click <em>Always Allow on Every Website</em>.</li>
    <li><strong>Chrome / Brave / Arc / Edge / Vivaldi:</strong> Open <code>chrome://extensions</code> (or <code>brave://extensions</code>), enable <strong>Developer mode</strong>, click <strong>Load unpacked</strong>, and select:<br/>
    <code>~/Library/Application Support/PrismDrop/ChromiumExtension</code></li>
  </ul>
</body>
</html>
HTML

cp "$ROOT/LICENSE" "$RES_DIR/LICENSE.txt"

cat > "$WORK_DIR/distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>PrismDrop ${VERSION}</title>
  <welcome file="welcome.html"/>
  <license file="LICENSE.txt"/>
  <conclusion file="conclusion.html"/>
  <options customize="never" require-scripts="false" hostArchitectures="arm64"/>
  <choices-outline>
    <line choice="default">
      <line choice="com.prismdrop.app.pkg"/>
    </line>
  </choices-outline>
  <choice id="default"/>
  <choice id="com.prismdrop.app.pkg" visible="false">
    <pkg-ref id="com.prismdrop.app.pkg"/>
  </choice>
  <pkg-ref id="com.prismdrop.app.pkg" version="${VERSION}" onConclusion="none">PrismDrop-component.pkg</pkg-ref>
</installer-gui-script>
XML

echo "Building component package..."
pkgbuild \
  --root "$WORK_DIR/root" \
  --scripts "$SCRIPTS_DIR" \
  --identifier "com.prismdrop.app.pkg" \
  --version "$VERSION" \
  --install-location "/" \
  "$WORK_DIR/PrismDrop-component.pkg"

echo "Building product installer -> ${PKG_OUT}..."
if [[ -n "$DEV_ID_INSTALLER" ]]; then
  echo "Signing installer package with: ${DEV_ID_INSTALLER}..."
  productbuild \
    --distribution "$WORK_DIR/distribution.xml" \
    --resources "$RES_DIR" \
    --package-path "$WORK_DIR" \
    --sign "$DEV_ID_INSTALLER" \
    --timestamp \
    "$PKG_OUT"
else
  productbuild \
    --distribution "$WORK_DIR/distribution.xml" \
    --resources "$RES_DIR" \
    --package-path "$WORK_DIR" \
    "$PKG_OUT"
fi

# 4. Notarize & staple automatically when Developer ID certs + notarytool profile are configured
if [[ -n "$DEV_ID_APP" && "${SKIP_NOTARIZE:-0}" != "1" ]]; then
  if xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    echo "Submitting ${ZIP_OUT} to Apple Notary Service (profile: ${NOTARY_PROFILE})..."
    xcrun notarytool submit "$ZIP_OUT" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP_STAGE"
    # Re-create ZIP containing the stapled PrismDrop.app
    rm -f "$ZIP_OUT"
    ditto -c -k --sequesterRsrc --keepParent "$APP_STAGE" "$ZIP_OUT"
    spctl -a -vvv -t exec "$APP_STAGE" || true

    if [[ -n "$DEV_ID_INSTALLER" ]]; then
      echo "Submitting ${PKG_OUT} to Apple Notary Service..."
      xcrun notarytool submit "$PKG_OUT" --keychain-profile "$NOTARY_PROFILE" --wait
      xcrun stapler staple "$PKG_OUT"
      spctl -a -vvv -t install "$PKG_OUT" || true
    fi
    echo "Notarization & stapling complete!"
  else
    echo "NOTE: Developer ID cert found, but notarytool profile '${NOTARY_PROFILE}' is not configured yet."
    echo "Run once: xcrun notarytool store-credentials \"${NOTARY_PROFILE}\" --apple-id <email> --team-id <TEAM_ID> --password <app-specific-password>"
  fi
fi

rm -rf "$WORK_DIR"

echo "Generating SHA256SUMS.txt..."
(cd "$RELEASE_DIR" && shasum -a 256 \
  "$(basename "$PKG_OUT")" \
  "$(basename "$ZIP_OUT")" \
  "$(basename "$EXT_ZIP")" > SHA256SUMS.txt)

echo ""
echo "Release artifacts ready in ${RELEASE_DIR}:"
ls -lh "$PKG_OUT" "$ZIP_OUT" "$EXT_ZIP" "$RELEASE_DIR/SHA256SUMS.txt"
cat "$RELEASE_DIR/SHA256SUMS.txt"
