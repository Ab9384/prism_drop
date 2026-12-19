/**
 * PrismDrop Isolated-World Content Script.
 *
 * - Finds <video> elements (including inside open shadow roots and SPAs).
 * - Renders a floating Liquid Glass download pill over playing/hovered videos
 *   inside a single CLOSED shadow root (immune to page CSS).
 * - Relays MAIN-world page-hook.js events (and injects page-hook.js on Safari
 *   when manifest world:"MAIN" isn't honoured).
 */
(() => {
  if (globalThis.__prismdropContentLoaded) return;
  globalThis.__prismdropContentLoaded = true;

  const api = globalThis.browser ?? globalThis.chrome;
  const CHANNEL = "__prismdrop_v1__";
  const MIN_W = 200;
  const MIN_H = 112;

  let hookReady = false;
  let extensionEnabled = true;
  let interceptDownloads = true;
  const localDRM = new Set();
  const trackedVideos = new Map(); // videoEl -> { pill, menu, hideTimer, hovered, menuOpen }
  let shadowRoot = null;
  let hostEl = null;
  let toastEl = null;
  let rafScheduled = false;

  function applyEnabledState() {
    if (hostEl) {
      hostEl.style.display = extensionEnabled ? "" : "none";
    }
    if (extensionEnabled) {
      scheduleReposition();
    }
  }

  // Sync settings from background & react live when user toggles in popup
  try {
    api.storage?.onChanged?.addListener((changes, area) => {
      if (area !== "local") return;
      if (changes.extensionEnabled) {
        extensionEnabled = changes.extensionEnabled.newValue !== false;
        applyEnabledState();
      }
      if (changes.interceptDownloads) {
        interceptDownloads = changes.interceptDownloads.newValue !== false;
      }
    });
  } catch (_) {}

  // -------------------------------------------------------------------------
  // 1. Bridge with MAIN-world page-hook.js (with Safari fallback injection)
  // -------------------------------------------------------------------------

  window.addEventListener("message", (ev) => {
    if (ev.source !== window || !ev.data || !ev.data[CHANNEL]) return;
    const { event, detail } = ev.data;
    if (event === "ready") {
      hookReady = true;
    } else if (event === "stream" && detail?.url) {
      safeSend({ cmd: "page-stream", stream: detail });
    } else if (event === "drm" && detail?.system) {
      localDRM.add(detail.system);
      safeSend({ cmd: "page-drm", system: detail.system });
    }
  });

  // Check if MAIN-world hook already loaded; if not (e.g. Safari), inject via <script>
  try {
    window.postMessage({ [CHANNEL]: true, event: "ping-hook" }, "*");
    setTimeout(() => {
      if (!hookReady && api?.runtime?.getURL) {
        try {
          const s = document.createElement("script");
          s.src = api.runtime.getURL("page-hook.js");
          s.async = false;
          (document.head || document.documentElement)?.appendChild(s);
          s.onload = () => s.remove();
        } catch (_) {}
      }
    }, 60);
  } catch (_) {}

  const USE_PROMISE_API = typeof globalThis.browser !== "undefined" && typeof globalThis.browser?.runtime?.sendMessage === "function";

  function safeSend(msg) {
    if (!api?.runtime?.id) {
      return Promise.resolve({ ok: false, invalidated: true });
    }
    if (USE_PROMISE_API) {
      try {
        return globalThis.browser.runtime.sendMessage(msg).catch(() => null);
      } catch (_) {
        return Promise.resolve(null);
      }
    }
    return new Promise((resolve) => {
      try {
        api.runtime.sendMessage(msg, (resp) => {
          void api.runtime.lastError;
          resolve(resp || null);
        });
      } catch (_) {
        resolve(null);
      }
    });
  }

  function getPageMeta(video) {
    const isTop = window === window.top;
    const ogTitle = document.querySelector('meta[property="og:title"]')?.getAttribute("content")?.trim() || "";
    const twTitle = document.querySelector('meta[name="twitter:title"]')?.getAttribute("content")?.trim() || "";
    const docTitle = (document.title || "").trim();
    const ogImg = document.querySelector('meta[property="og:image"]')?.getAttribute("content") || null;
    const poster = video?.poster || null;
    return {
      isTopFrame: isTop,
      url: location.href,
      title: isTop ? (ogTitle || twTitle || docTitle) : docTitle,
      thumbnail: poster || ogImg,
    };
  }

  // -------------------------------------------------------------------------
  // 2. Closed Shadow DOM overlay host (Liquid Glass styling)
  // -------------------------------------------------------------------------

  const STYLES = `
    :host {
      all: initial;
      position: fixed;
      inset: 0;
      pointer-events: none;
      z-index: 2147483647;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
    }
    .gg-anchor {
      position: fixed;
      pointer-events: auto;
      opacity: 0;
      transform: translateY(-4px) scale(0.97);
      transition: opacity 0.2s ease, transform 0.2s cubic-bezier(0.22, 1, 0.36, 1);
    }
    .gg-anchor.visible {
      opacity: 1;
      transform: translateY(0) scale(1);
    }
    .gg-pill {
      all: unset;
      box-sizing: border-box;
      display: inline-flex;
      align-items: center;
      gap: 6px;
      height: 30px;
      padding: 0 12px 0 10px;
      border-radius: 999px;
      cursor: pointer;
      color: #fff;
      font-size: 12px;
      font-weight: 600;
      letter-spacing: -0.01em;
      background: linear-gradient(135deg, rgba(255,255,255,0.22), rgba(255,255,255,0.08)), rgba(18, 22, 32, 0.56);
      backdrop-filter: blur(18px) saturate(180%);
      -webkit-backdrop-filter: blur(18px) saturate(180%);
      border: 1px solid rgba(255, 255, 255, 0.28);
      box-shadow: 0 6px 20px rgba(0, 0, 0, 0.32), inset 0 1px 0 rgba(255, 255, 255, 0.35);
      transition: transform 0.16s ease, background 0.16s ease, box-shadow 0.16s ease;
    }
    .gg-pill:hover, .gg-pill:focus-visible {
      transform: scale(1.035);
      background: linear-gradient(135deg, rgba(10,132,255,0.55), rgba(48,209,88,0.28)), rgba(18, 22, 32, 0.72);
      box-shadow: 0 8px 26px rgba(10, 132, 255, 0.34), inset 0 1px 0 rgba(255, 255, 255, 0.45);
      outline: none;
    }
    .gg-pill.drm {
      background: linear-gradient(135deg, rgba(255,159,10,0.38), rgba(255,69,58,0.22)), rgba(28, 20, 14, 0.68);
    }
    .gg-icon { width: 13px; height: 13px; flex-shrink: 0; }
    .gg-menu {
      position: absolute;
      top: 36px;
      right: 0;
      min-width: 248px;
      max-width: 310px;
      padding: 6px;
      border-radius: 14px;
      background: rgba(22, 26, 36, 0.82);
      backdrop-filter: blur(24px) saturate(190%);
      -webkit-backdrop-filter: blur(24px) saturate(190%);
      border: 1px solid rgba(255, 255, 255, 0.2);
      box-shadow: 0 14px 36px rgba(0, 0, 0, 0.46), inset 0 1px 0 rgba(255, 255, 255, 0.25);
      color: #f5f7fa;
      display: none;
      flex-direction: column;
      gap: 3px;
    }
    .gg-menu.open { display: flex; }
    .gg-item {
      all: unset;
      box-sizing: border-box;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
      padding: 7px 9px;
      border-radius: 9px;
      font-size: 12px;
      cursor: pointer;
      color: #f5f7fa;
    }
    .gg-item:hover, .gg-item:focus-visible {
      background: rgba(255, 255, 255, 0.14);
      outline: none;
    }
    .gg-item.primary {
      background: rgba(10, 132, 255, 0.26);
      font-weight: 600;
    }
    .gg-item.primary:hover { background: rgba(10, 132, 255, 0.42); }
    .gg-badge {
      font-size: 10px;
      font-weight: 700;
      padding: 2px 6px;
      border-radius: 6px;
      background: rgba(255, 255, 255, 0.14);
      color: #a5d8ff;
      flex-shrink: 0;
    }
    .gg-sub {
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
      opacity: 0.85;
    }
    .gg-drm-box {
      padding: 8px 10px;
      border-radius: 9px;
      background: rgba(255, 159, 10, 0.18);
      border: 1px solid rgba(255, 159, 10, 0.35);
      font-size: 11.5px;
      line-height: 1.4;
      color: #ffd599;
      margin-bottom: 4px;
    }
    .gg-toast {
      position: fixed;
      bottom: 24px;
      right: 24px;
      padding: 9px 14px;
      border-radius: 999px;
      font-size: 12.5px;
      font-weight: 600;
      color: #fff;
      background: rgba(18, 22, 32, 0.84);
      backdrop-filter: blur(18px) saturate(180%);
      -webkit-backdrop-filter: blur(18px) saturate(180%);
      border: 1px solid rgba(255, 255, 255, 0.25);
      box-shadow: 0 10px 28px rgba(0, 0, 0, 0.4);
      opacity: 0;
      transform: translateY(8px);
      transition: opacity 0.2s ease, transform 0.2s ease;
      pointer-events: none;
    }
    .gg-toast.show { opacity: 1; transform: translateY(0); }

    @media (prefers-reduced-transparency: reduce) {
      .gg-pill, .gg-menu, .gg-toast {
        backdrop-filter: none;
        -webkit-backdrop-filter: none;
        background: #1c1e26;
      }
    }
    @media (prefers-reduced-motion: reduce) {
      .gg-anchor, .gg-pill, .gg-toast { transition: none; }
    }
  `;

  function ensureHost() {
    if (shadowRoot) return shadowRoot;
    hostEl = document.createElement("div");
    hostEl.setAttribute("data-prismdrop-host", "1");
    shadowRoot = hostEl.attachShadow({ mode: "closed" });
    const style = document.createElement("style");
    style.textContent = STYLES;
    shadowRoot.appendChild(style);
    toastEl = document.createElement("div");
    toastEl.className = "gg-toast";
    shadowRoot.appendChild(toastEl);
    (document.documentElement || document.body)?.appendChild(hostEl);
    return shadowRoot;
  }

  let toastTimer = null;
  function showToast(text) {
    ensureHost();
    toastEl.textContent = text;
    toastEl.classList.add("show");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toastEl.classList.remove("show"), 2600);
  }

  // Keep overlay visible inside fullscreen video elements
  function handleFullscreen() {
    if (!hostEl) return;
    const fs = document.fullscreenElement || document.webkitFullscreenElement;
    const target = fs || document.documentElement;
    if (target && hostEl.parentNode !== target) {
      try {
        target.appendChild(hostEl);
      } catch (_) {}
    }
    scheduleReposition();
  }
  document.addEventListener("fullscreenchange", handleFullscreen);
  document.addEventListener("webkitfullscreenchange", handleFullscreen);

  // -------------------------------------------------------------------------
  // 3. Video discovery & overlay tracking
  // -------------------------------------------------------------------------

  const SVG_NS = "http://www.w3.org/2000/svg";

  function createIconSVG(kind) {
    const svg = document.createElementNS(SVG_NS, "svg");
    svg.setAttribute("class", "gg-icon");
    svg.setAttribute("viewBox", "0 0 16 16");
    svg.setAttribute("fill", "none");
    svg.setAttribute("stroke", "currentColor");
    svg.setAttribute("stroke-width", kind === "lock" ? "1.8" : "2");
    svg.setAttribute("stroke-linecap", "round");
    svg.setAttribute("stroke-linejoin", "round");
    if (kind === "lock") {
      const rect = document.createElementNS(SVG_NS, "rect");
      rect.setAttribute("x", "3.5");
      rect.setAttribute("y", "7");
      rect.setAttribute("width", "9");
      rect.setAttribute("height", "6.5");
      rect.setAttribute("rx", "1.8");
      const path = document.createElementNS(SVG_NS, "path");
      path.setAttribute("d", "M5.5 7V5a2.5 2.5 0 0 1 5 0v2");
      svg.appendChild(rect);
      svg.appendChild(path);
    } else {
      const path = document.createElementNS(SVG_NS, "path");
      path.setAttribute("d", "M8 2.5v8M4.5 7.5 8 11l3.5-3.5M3 13.5h10");
      svg.appendChild(path);
    }
    return svg;
  }

  function setPillContent(pill, kind, label) {
    pill.replaceChildren();
    pill.appendChild(createIconSVG(kind));
    const span = document.createElement("span");
    span.textContent = label;
    pill.appendChild(span);
  }

  function formatBytes(n) {
    if (!n || n <= 0) return "";
    if (n >= 1024 * 1024 * 1024) return `${(n / 1073741824).toFixed(1)} GB`;
    if (n >= 1024 * 1024) return `${(n / 1048576).toFixed(1)} MB`;
    return `${Math.round(n / 1024)} KB`;
  }

  function isEligibleVideo(video) {
    if (!video || !video.isConnected) return false;
    const rect = video.getBoundingClientRect();
    if (rect.width < MIN_W || rect.height < MIN_H) return false;
    const cs = getComputedStyle(video);
    if (cs.display === "none" || cs.visibility === "hidden" || parseFloat(cs.opacity) === 0) return false;
    // Skip silent decorative background loops with no controls and no src/audio
    if (video.muted && video.loop && !video.controls && rect.height < 220) return false;
    return true;
  }

  function attachVideo(video) {
    if (trackedVideos.has(video)) return;
    const root = ensureHost();

    const anchor = document.createElement("div");
    anchor.className = "gg-anchor";

    const pill = document.createElement("button");
    pill.type = "button";
    pill.className = "gg-pill";
    pill.setAttribute("aria-label", "Download video with PrismDrop");
    setPillContent(pill, "download", "Download");

    const menu = document.createElement("div");
    menu.className = "gg-menu";

    anchor.appendChild(pill);
    anchor.appendChild(menu);
    root.appendChild(anchor);

    const entry = { anchor, pill, menu, hideTimer: null, hovered: false, menuOpen: false };
    trackedVideos.set(video, entry);

    const show = (keepOpen) => {
      if (!isEligibleVideo(video)) return;
      anchor.classList.add("visible");
      clearTimeout(entry.hideTimer);
      if (!keepOpen && !entry.hovered && !entry.menuOpen) {
        entry.hideTimer = setTimeout(() => {
          if (!entry.hovered && !entry.menuOpen) anchor.classList.remove("visible");
        }, 2500);
      }
    };

    anchor.addEventListener("mouseenter", () => {
      entry.hovered = true;
      show(true);
    });
    anchor.addEventListener("mouseleave", () => {
      entry.hovered = false;
      show(false);
    });

    video.addEventListener("mousemove", () => show(false), { passive: true });
    video.addEventListener("play", () => {
      reportVideoSrc(video);
      show(false);
    });
    video.addEventListener("loadedmetadata", () => {
      reportVideoSrc(video);
      scheduleReposition();
    });

    pill.addEventListener("click", async (ev) => {
      ev.stopPropagation();
      ev.preventDefault();
      if (entry.menuOpen) {
        closeMenu(entry);
        return;
      }
      await openMenu(video, entry);
    });

    resizeObserver?.observe(video);
    intersectionObserver?.observe(video);
    scheduleReposition();
  }

  function reportVideoSrc(video) {
    const src = video.currentSrc || video.src;
    if (src && !src.startsWith("blob:")) {
      safeSend({
        cmd: "page-stream",
        stream: { url: src, kind: null, mime: null, via: "video-src", detectedAt: Date.now() },
      });
    }
    const meta = getPageMeta(video);
    if (meta.isTopFrame) {
      safeSend({ cmd: "page-meta", page: meta });
    }
  }

  function closeMenu(entry) {
    entry.menuOpen = false;
    entry.menu.classList.remove("open");
  }

  async function openMenu(video, entry) {
    const resp = await safeSend({ cmd: "get-streams", frameUrl: location.href });
    const streams = resp?.streams || [];
    const drm = Array.from(new Set([...(resp?.drm || []), ...localDRM]));

    entry.menu.replaceChildren();
    if (drm.length > 0) {
      entry.pill.classList.add("drm");
      setPillContent(entry.pill, "lock", "DRM");
      const box = document.createElement("div");
      box.className = "gg-drm-box";
      box.textContent = `DRM-protected (${drm.join(", ")}) — cannot be downloaded.`;
      entry.menu.appendChild(box);
    }

    const bestBtn = document.createElement("button");
    bestBtn.type = "button";
    bestBtn.className = "gg-item primary";
    const bestLabel = document.createElement("span");
    bestLabel.textContent = drm.length ? "Inspect in PrismDrop…" : "Best quality (choose in PrismDrop…)";
    const bestBadge = document.createElement("span");
    bestBadge.className = "gg-badge";
    bestBadge.textContent = "APP";
    bestBtn.appendChild(bestLabel);
    bestBtn.appendChild(bestBadge);
    bestBtn.onclick = (e) => {
      e.stopPropagation();
      triggerGrab(video, null, entry);
    };
    entry.menu.appendChild(bestBtn);

    streams.slice(0, 4).forEach((s) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "gg-item";
      let host = s.url;
      try {
        host = new URL(s.url).hostname;
      } catch (_) {}
      const sizeStr = formatBytes(s.size);
      const label = [host, sizeStr].filter(Boolean).join(" · ");
      const subSpan = document.createElement("span");
      subSpan.className = "gg-sub";
      subSpan.textContent = label;
      const badgeSpan = document.createElement("span");
      badgeSpan.className = "gg-badge";
      badgeSpan.textContent = (s.kind || "FILE").toUpperCase();
      btn.appendChild(subSpan);
      btn.appendChild(badgeSpan);
      btn.onclick = (e) => {
        e.stopPropagation();
        triggerGrab(video, s.url, entry);
      };
      entry.menu.appendChild(btn);
    });

    entry.menuOpen = true;
    entry.menu.classList.add("open");
  }

  async function triggerGrab(video, preferredUrl, entry) {
    closeMenu(entry);
    const res = await safeSend({
      cmd: "grab",
      preferredUrl,
      frameUrl: location.href,
      page: getPageMeta(video),
      video: {
        width: video.videoWidth || 0,
        height: video.videoHeight || 0,
        duration: Number.isFinite(video.duration) ? video.duration : 0,
        currentSrc: video.currentSrc || video.src || "",
      },
    });
    if (res?.invalidated) {
      showToast("PrismDrop updated — refresh this tab");
    } else if (res?.ok && !res?.fallback) {
      showToast("Sent to PrismDrop ✓");
    } else if (res?.fallback) {
      showToast("Opened PrismDrop");
    } else {
      showToast("Could not reach PrismDrop — opening app…");
    }
  }

  function escapeHTML(str) {
    return String(str).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  }

  const IS_SAFARI_CONTENT =
    typeof globalThis.browser !== "undefined" &&
    /Safari/i.test(navigator.userAgent) &&
    !/Chrome|Chromium|Edg/i.test(navigator.userAgent);

  const DIRECT_DOWNLOAD_EXT_RE = /\.(zip|rar|7z|tar|gz|tgz|bz2|xz|dmg|pkg|iso|img|pdf|epub|docx?|xlsx?|pptx?|apk|ipa|exe|msi|deb|rpm|mp3|flac|wav|m4a|aac|ogg|opus|mp4|mkv|mov|webm|avi)(\?.*)?$/i;

  // Intercept magnet:? link clicks (all browsers) and direct file downloads in Safari
  // (Chromium uses chrome.downloads.onCreated for universal capture). Hold Alt/Option to bypass.
  document.addEventListener(
    "click",
    (ev) => {
      try {
        if (!extensionEnabled) return;
        if (ev.defaultPrevented || ev.button !== 0 || ev.metaKey || ev.ctrlKey || ev.shiftKey || ev.altKey) return;
        const link = ev.target?.closest?.("a[href]");
        if (!link) return;
        const href = link.getAttribute("href") || "";
        if (href.toLowerCase().startsWith("magnet:")) {
          ev.preventDefault();
          ev.stopPropagation();
          safeSend({ cmd: "grab-magnet", magnet: href, page: getPageMeta(null) }).then((res) => {
            showToast(res?.ok ? "Opening magnet in PrismDrop ✓" : "Could not reach PrismDrop");
          });
          return;
        }
        if (IS_SAFARI_CONTENT && interceptDownloads) {
          const absUrl = link.href;
          if (!absUrl || !/^https?:\/\//i.test(absUrl)) return;
          const hasDownloadAttr = link.hasAttribute("download");
          if (hasDownloadAttr || DIRECT_DOWNLOAD_EXT_RE.test(absUrl)) {
            ev.preventDefault();
            ev.stopPropagation();
            const filename = link.getAttribute("download") || "";
            safeSend({ cmd: "grab-file", url: absUrl, filename, page: getPageMeta(null) }).then((res) => {
              showToast(res?.ok ? "Sent download to PrismDrop ✓" : "Could not reach PrismDrop");
            });
          }
        }
      } catch (_) {}
    },
    true
  );

  // Close menus on outside click
  document.addEventListener("click", () => {
    for (const entry of trackedVideos.values()) {
      if (entry.menuOpen) closeMenu(entry);
    }
  });

  function repositionAll() {
    rafScheduled = false;
    for (const [video, entry] of trackedVideos.entries()) {
      if (!video.isConnected) {
        entry.anchor.remove();
        trackedVideos.delete(video);
        continue;
      }
      if (!isEligibleVideo(video)) {
        entry.anchor.style.display = "none";
        continue;
      }
      const rect = video.getBoundingClientRect();
      if (rect.bottom < 0 || rect.top > window.innerHeight || rect.right < 0 || rect.left > window.innerWidth) {
        entry.anchor.style.display = "none";
        continue;
      }
      entry.anchor.style.display = "block";
      const top = Math.max(8, rect.top + 12);
      const right = Math.max(8, window.innerWidth - rect.right + 12);
      entry.anchor.style.top = `${top}px`;
      entry.anchor.style.right = `${right}px`;
    }
  }

  function scheduleReposition() {
    if (rafScheduled) return;
    rafScheduled = true;
    requestAnimationFrame(repositionAll);
  }

  const resizeObserver = typeof ResizeObserver !== "undefined" ? new ResizeObserver(scheduleReposition) : null;
  const intersectionObserver = typeof IntersectionObserver !== "undefined" ? new IntersectionObserver(scheduleReposition) : null;
  window.addEventListener("scroll", scheduleReposition, { passive: true, capture: true });
  window.addEventListener("resize", scheduleReposition, { passive: true });

  // Recursive walk including open shadow roots
  function scanVideos(root) {
    if (!root) return;
    try {
      const vids = root.querySelectorAll ? root.querySelectorAll("video") : [];
      for (const v of vids) attachVideo(v);
      const all = root.querySelectorAll ? root.querySelectorAll("*") : [];
      for (const el of all) {
        if (el.shadowRoot) scanVideos(el.shadowRoot);
      }
    } catch (_) {}
  }

  // Capture-phase play/loadedmetadata catches dynamically inserted or shadow-DOM videos
  document.addEventListener(
    "play",
    (e) => {
      if (e.target instanceof HTMLVideoElement) attachVideo(e.target);
    },
    true
  );
  document.addEventListener(
    "loadedmetadata",
    (e) => {
      if (e.target instanceof HTMLVideoElement) attachVideo(e.target);
    },
    true
  );

  let scanTimer = null;
  const mo = new MutationObserver(() => {
    clearTimeout(scanTimer);
    scanTimer = setTimeout(() => scanVideos(document), 300);
  });

  function reportTopFrameMeta() {
    if (window !== window.top) return;
    const meta = getPageMeta(null);
    if (meta.title) {
      safeSend({ cmd: "page-meta", page: meta });
    }
  }

  function start() {
    safeSend({ cmd: "get-settings" }).then((res) => {
      if (res && typeof res.extensionEnabled === "boolean") extensionEnabled = res.extensionEnabled;
      if (res && typeof res.interceptDownloads === "boolean") interceptDownloads = res.interceptDownloads;
      applyEnabledState();
    });
    reportTopFrameMeta();
    scanVideos(document);
    if (document.documentElement) {
      mo.observe(document.documentElement, { childList: true, subtree: true });
    }
    setInterval(() => {
      if (document.visibilityState === "visible") scanVideos(document);
    }, 2000);
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", start, { once: true });
  } else {
    start();
  }
})();
