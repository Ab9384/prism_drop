# PrismDrop Installation Guide (All Browsers)

This guide walks through installing **PrismDrop** on macOS and connecting it to **Safari**, **Google Chrome**, **Brave**, **Arc**, **Microsoft Edge**, **Vivaldi**, and **Chromium**.

---

## 1. Install PrismDrop on macOS

### Option A — One-Line Installer *(Fastest & Recommended)*
Run in **Terminal**:
```bash
curl -fsSL https://raw.githubusercontent.com/Ab9384/prism_drop/main/install.sh | bash
```
This automatically downloads the latest release, verifies SHA-256, installs `/Applications/PrismDrop.app`, strips browser quarantine, registers the Safari Web Extension, installs the Chromium Native Messaging bridge for all browsers, and places the Chromium extension at `~/Library/Application Support/PrismDrop/ChromiumExtension`.

### Option B — Guided macOS Installer (`.pkg`)
1. Download **[`PrismDrop-macOS-arm64.pkg`](https://github.com/Ab9384/prism_drop/releases/latest/download/PrismDrop-macOS-arm64.pkg)** and double-click it.
2. If macOS says *"Apple could not verify PrismDrop is free of malware"*, click **Done** (not *Move to Bin*), then go to **System Settings → Privacy & Security** → scroll to the bottom → click **Open Anyway**. *(Or run `xattr -dr com.apple.quarantine ~/Downloads/PrismDrop-macOS-arm64.pkg && open ~/Downloads/PrismDrop-macOS-arm64.pkg` in Terminal.)*
3. Click **Continue → Install**. The installer automatically installs `PrismDrop.app` into `/Applications`, registers the Safari extension, and configures Chrome/Brave/Arc/Edge/Vivaldi.

### Option C — Portable Archive (`.zip`)
1. Download **[`PrismDrop-macOS-arm64.zip`](https://github.com/Ab9384/prism_drop/releases/latest/download/PrismDrop-macOS-arm64.zip)** and double-click to unzip.
2. Drag **`PrismDrop.app`** into `/Applications`.
3. Clear Gatekeeper quarantine and launch:
   ```bash
   xattr -dr com.apple.quarantine /Applications/PrismDrop.app
   open /Applications/PrismDrop.app
   ```

---

## 2. Safari Setup

PrismDrop ships with a native **Safari Web Extension** (`PrismDropSafariExtension.appex`) embedded inside `PrismDrop.app`.

1. Make sure you have launched **`/Applications/PrismDrop.app`** at least once.
2. Open **Safari**.
3. Go to **Safari → Settings (`⌘,`) → Extensions**.
4. Enable **PrismDrop** in the left sidebar.
5. Under permissions, click **Always Allow on Every Website…** (recommended so the on-video Download button, `magnet:` capture, and direct file downloads work automatically).

### Troubleshooting Safari
- **Extension doesn't appear in Safari Settings:**
  1. Run:
     ```bash
     /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/PrismDrop.app
     pluginkit -a /Applications/PrismDrop.app/Contents/PlugIns/PrismDropSafariExtension.appex
     ```
  2. Quit and reopen Safari.
  3. If using a locally signed build, open **Safari → Settings → Advanced → Show features for web developers**, then enable **Develop → Allow Unsigned Extensions**.

---

## 3. Chromium Browsers (Chrome, Brave, Arc, Edge, Vivaldi, Chromium)

All Chromium-based browsers use the same **Manifest V3 extension** and **Native Messaging Host** (`com.prismdrop.host`).

### Step A — Install the Native Messaging Bridge
If you used the **One-Line Installer** or **`.pkg` Installer**, this step is **already done**!

If you installed manually from `.zip`, run:
```bash
./Scripts/install-native-host.sh /Applications/PrismDrop.app/Contents/MacOS/prismdrop-host
```

This writes `com.prismdrop.host.json` to all detected Chromium browsers on your Mac:
- `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/`
- `~/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts/`
- `~/Library/Application Support/Arc/User Data/NativeMessagingHosts/`
- `~/Library/Application Support/Microsoft Edge/NativeMessagingHosts/`
- `~/Library/Application Support/Vivaldi/NativeMessagingHosts/`
- `~/Library/Application Support/Chromium/NativeMessagingHosts/`

### Step B — Load the Extension in Your Browser

1. Use the pre-extracted folder at `~/Library/Application Support/PrismDrop/ChromiumExtension` (or download and unzip **`PrismDrop-Chromium-Extension.zip`**).
2. Open your browser's Extensions page:
   - **Google Chrome:** `chrome://extensions`
   - **Brave:** `brave://extensions`
   - **Arc:** `arc://extensions`
   - **Microsoft Edge:** `edge://extensions`
   - **Vivaldi:** `vivaldi://extensions`
   - **Chromium:** `chrome://extensions`
3. Toggle **Developer mode** ON (top right).
4. Click **Load unpacked** and select the `chromium/` folder.
5. Pin **PrismDrop** to your browser toolbar so you can see detected streams and toggle **Intercept all downloads** at any time.

> **Deterministic Extension ID:** The manifest includes a fixed public key so the unpacked extension always loads with ID `poggiabfaikdjpebnllblmadjpanjjfi`, matching `com.prismdrop.host.json` automatically.

---

## 4. Verifying Browser Integration

1. Play any video on YouTube or an HTML5 video site — a compact **Download** pill should appear in the top-right corner of the video player.
2. Click any direct file download link (`.zip`, `.dmg`, `.pdf`, `.mp3`, etc.) — PrismDrop intercepts the download and opens the **Download Options** window (even if PrismDrop was closed!).
3. Click any `magnet:` link — PrismDrop opens the **Add Torrent** confirmation dialog showing the torrent's files and sizes before downloading.

---

## 5. Uninstalling

1. Quit **PrismDrop** and move `/Applications/PrismDrop.app` to the Trash.
2. Remove the Chromium extension from your browser's Extensions page.
3. *(Optional)* Remove Native Messaging manifests:
   ```bash
   rm -f ~/Library/Application\ Support/*/NativeMessagingHosts/com.prismdrop.host.json
   rm -f ~/Library/Application\ Support/*/*/NativeMessagingHosts/com.prismdrop.host.json
   ```
4. *(Optional)* Remove local app settings and Encrypted Vault (`~/Library/Application Support/PrismDrop/`).
