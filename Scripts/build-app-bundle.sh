#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/PrismDrop.app"
APPEX="$APP/Contents/PlugIns/PrismDropSafariExtension.appex"
SIGN_ID="${CODESIGN_IDENTITY:--}"

echo "Building PrismDrop & prismdrop-host (release)…"
(cd "$ROOT" && swift build --disable-sandbox -c release)

echo "Building browser extensions…"
"$ROOT/BrowserExtension/build.sh"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"
cp "$ROOT/.build/release/PrismDrop" "$APP/Contents/MacOS/PrismDrop"
cp "$ROOT/.build/release/prismdrop-host" "$APP/Contents/MacOS/prismdrop-host"

if [[ -f "$ROOT/Assets/AppIcon.icns" ]]; then
  cp "$ROOT/Assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

# Bundle self-contained standalone binaries (zero Homebrew dependencies)
for bin in ffmpeg yt-dlp rqbit; do
  if [[ -x "$ROOT/Vendor/$bin" ]]; then
    cp "$ROOT/Vendor/$bin" "$APP/Contents/Resources/$bin"
    chmod +x "$APP/Contents/Resources/$bin"
  fi
done

# Compile native Safari Web Extension (.appex)
echo "Building PrismDropSafariExtension.appex…"
SDK_PATH="$(xcrun --show-sdk-path)"
xcrun swiftc -O \
  -module-name PrismDropSafariExtension \
  -target arm64-apple-macos26.0 \
  -sdk "$SDK_PATH" \
  -application-extension \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -framework SafariServices -framework AppKit -framework Foundation \
  "$ROOT/MacApp/SafariExtension/SafariWebExtensionHandler.swift" \
  -o "$APPEX/Contents/MacOS/PrismDropSafariExtension"

cp -R "$ROOT/BrowserExtension/dist/safari/." "$APPEX/Contents/Resources/"

cat > "$APPEX/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>PrismDrop for Safari</string>
  <key>CFBundleExecutable</key>
  <string>PrismDropSafariExtension</string>
  <key>CFBundleIdentifier</key>
  <string>com.prismdrop.app.safari-extension</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>PrismDropSafariExtension</string>
  <key>CFBundlePackageType</key>
  <string>XPC!</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>26.0</string>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright © 2026 Abhishek Bhardwaj. All rights reserved.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>PrismDrop uses Finder automation to open your Encrypted Vault in a dedicated window and automatically lock it as soon as that window or tab closes.</string>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key>
    <string>com.apple.Safari.web-extension</string>
    <key>NSExtensionPrincipalClass</key>
    <string>PrismDropSafariExtension.SafariWebExtensionHandler</string>
  </dict>
</dict>
</plist>
PLIST

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>PrismDrop</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.prismdrop.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>PrismDrop</string>
  <key>CFBundleDisplayName</key>
  <string>PrismDrop</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>26.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright © 2026 Abhishek Bhardwaj. All rights reserved.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>PrismDrop uses Finder automation to open your Encrypted Vault in a dedicated window and automatically lock it as soon as that window or tab closes.</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key>
      <string>com.prismdrop.url</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>prismdrop</string>
        <string>magnet</string>
      </array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key>
      <string>BitTorrent Document</string>
      <key>CFBundleTypeRole</key>
      <string>Viewer</string>
      <key>CFBundleTypeExtensions</key>
      <array>
        <string>torrent</string>
      </array>
      <key>LSHandlerRank</key>
      <string>Alternate</string>
    </dict>
  </array>
</dict>
</plist>
PLIST

# Sign inner components first, then outer app bundle
for bin in ffmpeg yt-dlp rqbit; do
  if [[ -x "$APP/Contents/Resources/$bin" ]]; then
    codesign --force --sign "$SIGN_ID" "$APP/Contents/Resources/$bin" 2>/dev/null || true
  fi
done
codesign --force --sign "$SIGN_ID" --entitlements "$ROOT/MacApp/SafariExtension/SafariExtension.entitlements" "$APPEX" 2>/dev/null || true
codesign --force --sign "$SIGN_ID" "$APP/Contents/MacOS/prismdrop-host" 2>/dev/null || true
codesign --force --sign "$SIGN_ID" "$APP" 2>/dev/null || true
echo "Packaged $APP (with Safari Web Extension)"

if [[ "${1:-}" == "--install" ]]; then
  osascript -e 'tell application "PrismDrop" to quit' 2>/dev/null || true
  sleep 0.5
  rm -rf /Applications/PrismDrop.app
  cp -R "$APP" /Applications/PrismDrop.app
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/PrismDrop.app >/dev/null 2>&1 || true
  pluginkit -a /Applications/PrismDrop.app/Contents/PlugIns/PrismDropSafariExtension.appex >/dev/null 2>&1 || true
  echo "Installed -> /Applications/PrismDrop.app (Safari extension registered)"
fi
