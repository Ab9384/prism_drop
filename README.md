<p align="center">
  <img src="Assets/AppIcon.png" width="128" height="128" alt="PrismDrop App Icon" />
</p>

<h1 align="center">PrismDrop</h1>

<p align="center">
  <strong>Native macOS Liquid Glass Universal Download Manager, BitTorrent Client &amp; AES-256 Encrypted Vault</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26%2B%20(Apple%20Silicon)-0A84FF?style=flat-square&logo=apple&logoColor=white" alt="macOS 26+" />
  <img src="https://img.shields.io/badge/Swift-6.0%20%2F%20SwiftUI-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6" />
  <img src="https://img.shields.io/badge/UI-Liquid%20Glass-5AC8FA?style=flat-square" alt="Liquid Glass" />
  <img src="https://img.shields.io/badge/Vault-AES--256%20APFS-C7A661?style=flat-square" alt="AES-256 Vault" />
  <img src="https://img.shields.io/badge/Dependencies-Zero%20(Self--Contained)-30D158?style=flat-square" alt="Zero Dependencies" />
  <img src="https://img.shields.io/badge/License-MIT-gray?style=flat-square" alt="MIT License" />
</p>

<p align="center">
  <a href="#-download--install">Quick Install</a> •
  <a href="#-screenshots">Screenshots</a> •
  <a href="#-browser-installation-guide">Browser Setup</a> •
  <a href="#-encrypted-incognito-vault">Encrypted Vault</a> •
  <a href="#-build-from-source">Build from Source</a>
</p>

---

**PrismDrop** is an Internet Download Manager (IDM)–inspired native macOS application crafted with **Swift 6**, **SwiftUI**, and macOS 26 **Liquid Glass** materials. It captures videos, audio, archives, installers, documents, and `magnet:` torrents across **Safari, Google Chrome, Brave, Arc, Microsoft Edge, and Vivaldi**, accelerates transfers across up to **32 dedicated parallel TCP sockets**, and bundles every media & torrent engine inside a single **100% self-contained `.app`** (zero Homebrew installs required).

---

## ✨ Key Features

- **Universal IDM-Style Multi-Socket Engine:** Up to **32 dedicated TCP connections** per file (bypassing HTTP/2 single-socket multiplexing limits), with automatic pause/resume, bandwidth throttling, and real-time speed sparklines.
- **Multi-Browser Video & File Capture:**
  - Floating on-video **Download** pill over `<video>` players (Shadow DOM & SPA aware, YouTube Trusted Types CSP safe).
  - Automatic capture of browser downloads (`ZIP`, `DMG`, `PDF`, `ISO`, `MP3`, `MP4`, etc.) with a one-click popup toggle.
  - Cold-launch support — clicking Download in any browser automatically opens PrismDrop even if it wasn't running.
- **Quality & Container Picker:** Inspects `HLS` (`.m3u8` including session-authorized AES-128 & signed CloudFront/CDN query tokens), `DASH` (`.mpd`), `YouTube`, progressive media, and direct files. Choose **4K/2160p → 480p**, framerates, audio tracks, and output containers (**MP4, MKV, MOV, WebM, M4A, MP3**).
- **Built-in BitTorrent Engine (`rqbit`):** Click any `magnet:` link or drop a `.torrent` file to preview files & sizes, check/uncheck individual files, and download into per-torrent subfolders.
- **AES-256 Encrypted Incognito Vault:**
  - Hardware-accelerated **AES-256 APFS** encrypted sparsebundle with zero-knowledge password protection.
  - Global Incognito toggle + per-download / per-torrent Vault override + batch **Select All → Move to Vault**.
  - **Strict Privacy Isolation:** Vault downloads, active speeds, counts, and Vault torrents are completely hidden everywhere in PrismDrop while locked.
  - **Auto-Lock Finder Window:** Opens in a dedicated Finder window and automatically unmounts & locks the moment that window/tab closes, on Mac sleep, or on quit.
- **Smart Auto-Organization:** Automatically sorts downloads into extension folders (`MP4/`, `MP3/`, `ZIP/`, `PDF/`, `Torrents/`) inside your chosen directory or Encrypted Vault.
- **100% Self-Contained App:** Bundles static `ffmpeg`, `yt-dlp`, and `rqbit` right inside `PrismDrop.app/Contents/Resources/` — no Homebrew or external CLI tools needed.

---

## 📸 Screenshots

### Main Library & Liquid Glass Workspace
![PrismDrop Main Window](docs/screenshots/main-window.png)

### Quality, Container & Incognito Vault Picker
![PrismDrop Quality Picker](docs/screenshots/quality-picker.png)

### AES-256 Encrypted Vault (Brushed Titanium & Champagne Gold)
![PrismDrop Encrypted Vault](docs/screenshots/encrypted-vault.png)

---

## 📦 Download & Install

### Option 1 — One-Line Installer *(Recommended — Zero Gatekeeper Friction)*

Paste this into **Terminal** to download, verify SHA-256, install `/Applications/PrismDrop.app`, register Safari & Chromium bridges, and launch PrismDrop automatically:

```bash
curl -fsSL https://raw.githubusercontent.com/Ab9384/prism_drop/main/install.sh | bash
```

### Option 2 — Direct Download (`.pkg` Installer or Portable `.zip`)

Download directly from **[GitHub Releases](https://github.com/Ab9384/prism_drop/releases/latest)**:

| Format | Direct Download | What It Does |
| --- | --- | --- |
| **macOS Installer (`.pkg`)** | [`PrismDrop-macOS-arm64.pkg`](https://github.com/Ab9384/prism_drop/releases/latest/download/PrismDrop-macOS-arm64.pkg) | Guided macOS Installer wizard — installs `PrismDrop.app`, registers Safari extension, and configures Chrome/Brave/Arc/Edge/Vivaldi automatically |
| **Portable Archive (`.zip`)** | [`PrismDrop-macOS-arm64.zip`](https://github.com/Ab9384/prism_drop/releases/latest/download/PrismDrop-macOS-arm64.zip) | Double-click to unzip and drag `PrismDrop.app` into `/Applications` |
| **Chromium Extension (`.zip`)** | [`PrismDrop-Chromium-Extension.zip`](https://github.com/Ab9384/prism_drop/releases/latest/download/PrismDrop-Chromium-Extension.zip) | Companion Manifest V3 extension (also pre-extracted automatically by the one-line installer & `.pkg`) |
| **Checksums** | [`SHA256SUMS.txt`](https://github.com/Ab9384/prism_drop/releases/latest/download/SHA256SUMS.txt) | SHA-256 verification hashes |

> **Note for browser downloads on macOS 15+ / 26:** Because PrismDrop is an open-source build without paid Apple notarization, macOS may show *"Apple could not verify PrismDrop is free of malware"*.  
> - **Easiest fix:** Use the **One-Line Installer** above (zero Gatekeeper warning).  
> - **If already downloaded via browser:** Click **Done** (not *Move to Bin*) → open **System Settings → Privacy & Security** → scroll to the bottom → click **Open Anyway**.

---

## 🌐 Browser Installation Guide

> See the full step-by-step guide with troubleshooting in **[docs/INSTALL.md](docs/INSTALL.md)**.

### 1. Safari (Built-in Native Extension)
The Safari Web Extension is bundled directly inside `PrismDrop.app` — no separate download needed:
1. Launch **PrismDrop** from `/Applications` at least once.
2. Open **Safari → Settings (`⌘,`) → Extensions**.
3. Check **PrismDrop** to enable it.
4. Click **Always Allow on Every Website…** so the floating on-video pill and download capture work seamlessly across sites.

> **Note:** If PrismDrop does not appear in Safari Extensions on a locally signed build, enable **Safari → Settings → Advanced → Show features for web developers**, then check **Develop → Allow Unsigned Extensions** (or sign with your own Apple Development certificate).

### 2. Google Chrome, Brave, Arc, Microsoft Edge, Vivaldi & Chromium
All Chromium-based browsers share the same Manifest V3 extension and Native Messaging bridge:

1. **Install the Native Messaging Bridge** (already done automatically if you used the One-Line Installer or `.pkg`!):
   - If you installed manually from `.zip`, run:
     ```bash
     ./Scripts/install-native-host.sh /Applications/PrismDrop.app/Contents/MacOS/prismdrop-host
     ```
   - This registers `com.prismdrop.host.json` for Chrome, Brave, Edge, Arc, Vivaldi, and Chromium.
2. **Load the Extension:**
   - The extension is already extracted at `~/Library/Application Support/PrismDrop/ChromiumExtension` (or unzip `PrismDrop-Chromium-Extension.zip`).
   - Open your browser's extensions page:
     - **Google Chrome:** `chrome://extensions`
     - **Brave:** `brave://extensions`
     - **Arc:** `arc://extensions`
     - **Microsoft Edge:** `edge://extensions`
     - **Vivaldi:** `vivaldi://extensions`
   - Enable **Developer mode** (top-right toggle).
   - Click **Load unpacked** and select the extracted `chromium` folder.
   - Confirm the extension ID is `poggiabfaikdjpebnllblmadjpanjjfi` and pin **PrismDrop** to your toolbar.

---

## 🔐 Encrypted Incognito Vault

- **Setup:** Click **Vault** in the sidebar → **Create AES-256 Vault** and set a password (6+ characters with live strength & match validation). Your password is **never stored** on disk or in Keychain.
- **Global & Per-Download Modes:** Toggle **Incognito** in the toolbar to route all new downloads into the Vault, or toggle **"Save to Encrypted Vault"** on any individual download or torrent dialog.
- **Move Existing Files:** Click **Select** in the toolbar → pick files (or **Select All**) → **Move to Vault**.
- **Dedicated Finder Window & Auto-Lock:** Clicking **Open in Finder** mounts the Vault with `-nobrowse` (hidden from Finder's sidebar/Desktop) and opens a dedicated Finder window. Navigating subfolders works normally; closing that Finder window/tab, sleeping your Mac, or quitting PrismDrop automatically unmounts and locks the Vault.

---

## 🏗 Architecture

```text
Browser (Safari / Chrome / Brave / Arc / Edge)
  ├── content.js + page-hook.js   → On-video pill, Shadow DOM & MSE/HLS/DASH hook, magnet: capture
  ├── background.js               → Network stream sniffing, signed CDN query capture, chrome.downloads hook
  └── Native Messaging / AppEx    → prismdrop-host (Chromium) or SafariWebExtensionHandler (Safari)
                                         │  Unix socket + 127.0.0.1:47821/ipc + cold-launch
                                         ▼
PrismDrop.app (Swift 6 + SwiftUI Liquid Glass)
  ├── MediaEngine                 → HLS/DASH parser, AES-128 decryptor, 1–32 socket HTTP downloader, yt-dlp/ffmpeg muxer
  ├── TorrentStore                → Bundled Rust rqbit daemon (127.0.0.1:3039) with file preview & magnet handler
  └── VaultManager                → AES-256 APFS sparsebundle + Finder close watcher + zero-leak privacy isolation
```

---

## 🛠 Build from Source

### Prerequisites
- macOS 26+ (Apple Silicon recommended)
- Xcode 26+ / Swift 6 toolchain
- Node.js 18+ (only for building the browser extension bundle)

### Build, Test & Package
```bash
# 1. Run MediaEngine unit tests
swift test --disable-sandbox

# 2. Build PrismDrop.app (Swift app + Native Host + Safari Web Extension + Chromium Extension)
./Scripts/build-app-bundle.sh

# 3. Package macOS .pkg installer, portable .zip, Chromium extension .zip & SHA-256 checksums into release/
./Scripts/build-release.sh 1.0.1
```

> **Note on Bundled Binaries:** To keep the Git repository lightweight (under GitHub's 100 MB file limit), the prebuilt `Vendor/ffmpeg`, `Vendor/yt-dlp`, and `Vendor/rqbit` binaries are excluded from Git and packaged directly into the downloadable `.dmg` in [GitHub Releases](../../releases/latest). Place macOS arm64/universal binaries of `ffmpeg`, `yt-dlp`, and `rqbit` in `Vendor/` before running `./Scripts/build-app-bundle.sh` to build a fully self-contained bundle from source.

---

## ⚖️ DRM & Compliance Notice

PrismDrop is designed strictly for **authorized, personal, and non-DRM media downloading**:
- **Supported:** Progressive files, HLS/DASH streams, session-authorized signed URLs, `Cookie`/`Referer`/`Origin`-gated streams, and standard accessible HLS AES-128 streams.
- **Not Supported:** Hardware/CDM DRM systems (**Widevine, FairPlay, PlayReady**). PrismDrop detects DRM-protected streams and clearly notifies you rather than attempting circumvention.

---

## 👤 Author & License

Created by **Abhishek Bhardwaj**.  
Released under the [MIT License](LICENSE).
