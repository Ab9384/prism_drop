#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EXT_ID="poggiabfaikdjpebnllblmadjpanjjfi"
if [[ -f "$ROOT/BrowserExtension/keys/extension-id.txt" ]]; then
  EXT_ID="$(tr -d '[:space:]' < "$ROOT/BrowserExtension/keys/extension-id.txt")"
fi

if [[ -n "${1:-}" ]]; then
  HOST_BIN="$1"
elif [[ -x "/Applications/PrismDrop.app/Contents/MacOS/prismdrop-host" ]]; then
  HOST_BIN="/Applications/PrismDrop.app/Contents/MacOS/prismdrop-host"
else
  HOST_BIN="$ROOT/.build/release/prismdrop-host"
fi

if [[ ! -x "$HOST_BIN" ]]; then
  echo "Building prismdrop-host (release)…"
  (cd "$ROOT" && swift build --disable-sandbox -c release --product prismdrop-host)
fi

HOST_NAME="com.prismdrop.host"
MANIFEST_JSON=$(cat <<JSON
{
  "name": "$HOST_NAME",
  "description": "PrismDrop Native Messaging Host for Chromium browsers",
  "path": "$HOST_BIN",
  "type": "stdio",
  "allowed_origins": [
    "chrome-extension://$EXT_ID/"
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

INSTALLED=0
for dir in "${TARGETS[@]}"; do
  parent="$(dirname "$dir")"
  if [[ -d "$parent" ]] && mkdir -p "$dir" 2>/dev/null; then
    printf '%s\n' "$MANIFEST_JSON" > "$dir/$HOST_NAME.json"
    echo "Installed native host manifest -> $dir/$HOST_NAME.json"
    INSTALLED=$((INSTALLED + 1))
  fi
done

echo ""
if [[ "$INSTALLED" -eq 0 ]]; then
  echo "No Chromium browsers detected yet. Open Chrome/Brave/Edge/Arc once, then re-run this script."
else
  echo "Done! Installed Native Messaging bridge for $INSTALLED browser(s)."
  echo "Host binary:  $HOST_BIN"
  echo "Extension ID: $EXT_ID"
fi
