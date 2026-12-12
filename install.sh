#!/usr/bin/env bash
set -euo pipefail

REPO="Ab9384/prism_drop"
APP_NAME="PrismDrop.app"
INSTALL_DIR="/Applications"
APP_PATH="${INSTALL_DIR}/${APP_NAME}"
EXT_ID="poggiabfaikdjpebnllblmadjpanjjfi"
EXT_DEST="$HOME/Library/Application Support/PrismDrop/ChromiumExtension"
HOST_NAME="com.prismdrop.host"

BOLD='\033[1m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
RESET='\033[0m'

info()  { printf "${CYAN}==>${RESET} ${BOLD}%s${RESET}\n" "$*"; }
ok()    { printf "${GREEN}  ✓${RESET} %s\n" "$*"; }
warn()  { printf "${YELLOW}  !${RESET} %s\n" "$*"; }
err()   { printf "${RED}Error:${RESET} %s\n" "$*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || err "PrismDrop is only supported on macOS."

ARCH="$(uname -m)"
if [[ "$ARCH" != "arm64" ]]; then
  warn "PrismDrop is built for Apple Silicon (arm64); detected $ARCH."
fi

TMP_DIR="$(mktemp -d /tmp/prismdrop-install.XXXXXX)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

BASE_URL="https://github.com/${REPO}/releases/latest/download"
ZIP_URL="${BASE_URL}/PrismDrop-macOS-arm64.zip"
EXT_URL="${BASE_URL}/PrismDrop-Chromium-Extension.zip"
SUMS_URL="${BASE_URL}/SHA256SUMS.txt"

info "Downloading PrismDrop from GitHub Releases..."
curl -fL --progress-bar "$ZIP_URL" -o "${TMP_DIR}/PrismDrop-macOS-arm64.zip" \
  || err "Download failed. Check https://github.com/${REPO}/releases for the latest release."

if curl -fsSL "$SUMS_URL" -o "${TMP_DIR}/SHA256SUMS.txt" 2>/dev/null; then
  EXPECTED="$(grep 'PrismDrop-macOS-arm64.zip' "${TMP_DIR}/SHA256SUMS.txt" | awk '{print $1}' || true)"
  if [[ -n "$EXPECTED" ]]; then
    ACTUAL="$(shasum -a 256 "${TMP_DIR}/PrismDrop-macOS-arm64.zip" | awk '{print $1}')"
    [[ "$EXPECTED" == "$ACTUAL" ]] || err "SHA-256 checksum mismatch! Expected $EXPECTED, got $ACTUAL."
    ok "SHA-256 checksum verified"
  fi
fi

info "Extracting PrismDrop.app..."
ditto -x -k "${TMP_DIR}/PrismDrop-macOS-arm64.zip" "${TMP_DIR}/extracted"
[[ -d "${TMP_DIR}/extracted/${APP_NAME}" ]] || err "Archive did not contain ${APP_NAME}."

# Quit running instance if present
osascript -e 'tell application "PrismDrop" to quit' 2>/dev/null || true
sleep 0.4

info "Installing to ${APP_PATH}..."
if [[ -w "$INSTALL_DIR" ]]; then
  rm -rf "$APP_PATH"
  mv "${TMP_DIR}/extracted/${APP_NAME}" "$APP_PATH"
else
  sudo rm -rf "$APP_PATH"
  sudo mv "${TMP_DIR}/extracted/${APP_NAME}" "$APP_PATH"
fi

# Strip quarantine attribute so Gatekeeper does not block the app or bundled binaries
xattr -dr com.apple.quarantine "$APP_PATH" 2>/dev/null || true
ok "Installed ${APP_PATH}"

# Register app, URL schemes (prismdrop://, magnet:), and Safari Web Extension
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_PATH" 2>/dev/null || true
if [[ -d "${APP_PATH}/Contents/PlugIns/PrismDropSafariExtension.appex" ]]; then
  pluginkit -a "${APP_PATH}/Contents/PlugIns/PrismDropSafariExtension.appex" 2>/dev/null || true
  ok "Registered Safari Web Extension"
fi

# Install Chromium Native Messaging Host manifests for all detected browsers
info "Configuring Chromium browser bridge..."
HOST_BIN="${APP_PATH}/Contents/MacOS/prismdrop-host"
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
  "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
  "$HOME/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts"
  "$HOME/Library/Application Support/Microsoft Edge/NativeMessagingHosts"
  "$HOME/Library/Application Support/Arc/User Data/NativeMessagingHosts"
  "$HOME/Library/Application Support/Vivaldi/NativeMessagingHosts"
  "$HOME/Library/Application Support/Chromium/NativeMessagingHosts"
)

BRIDGE_COUNT=0
for dir in "${TARGETS[@]}"; do
  parent="$(dirname "$dir")"
  if [[ -d "$parent" ]] && mkdir -p "$dir" 2>/dev/null; then
    printf '%s\n' "$MANIFEST_JSON" > "${dir}/${HOST_NAME}.json"
    BRIDGE_COUNT=$((BRIDGE_COUNT + 1))
  fi
done
if [[ "$BRIDGE_COUNT" -gt 0 ]]; then
  ok "Installed Native Messaging bridge for ${BRIDGE_COUNT} Chromium browser(s)"
else
  warn "No Chromium browsers detected yet (you can re-run this installer later)"
fi

# Extract Chromium extension to a stable path for easy "Load unpacked"
mkdir -p "$(dirname "$EXT_DEST")"
if [[ -d "${APP_PATH}/Contents/Resources/ChromiumExtension" ]]; then
  rm -rf "$EXT_DEST"
  cp -R "${APP_PATH}/Contents/Resources/ChromiumExtension" "$EXT_DEST"
  ok "Chromium extension ready at: ${EXT_DEST}"
elif curl -fsSL "$EXT_URL" -o "${TMP_DIR}/ext.zip" 2>/dev/null; then
  rm -rf "$EXT_DEST"
  ditto -x -k "${TMP_DIR}/ext.zip" "${TMP_DIR}/ext"
  mv "${TMP_DIR}/ext/chromium" "$EXT_DEST"
  ok "Chromium extension ready at: ${EXT_DEST}"
fi

info "Launching PrismDrop..."
open "$APP_PATH"

printf "\n${GREEN}${BOLD}PrismDrop is installed and running!${RESET}\n\n"
printf "${BOLD}Next steps to enable browser capture:${RESET}\n"
printf "  • ${BOLD}Safari:${RESET} Open Safari → Settings (⌘,) → Extensions → enable ${BOLD}PrismDrop${RESET} → Always Allow on Every Website.\n"
printf "  • ${BOLD}Chrome / Brave / Arc / Edge / Vivaldi:${RESET}\n"
printf "      1. Open chrome://extensions (or brave://extensions)\n"
printf "      2. Enable ${BOLD}Developer mode${RESET} → click ${BOLD}Load unpacked${RESET}\n"
printf "      3. Select: ${CYAN}%s${RESET}\n\n" "$EXT_DEST"
