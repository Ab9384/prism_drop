/**
 * PrismDrop MV3 Background Service Worker (Chromium & Safari compatible).
 */

const api = globalThis.browser ?? globalThis.chrome;
const IS_SAFARI =
  typeof globalThis.browser !== "undefined" &&
  /Safari/i.test(navigator.userAgent) &&
  !/Chrome|Chromium|Edg/i.test(navigator.userAgent);
const NATIVE_HOST_CHROMIUM = "com.prismdrop.host";
const NATIVE_HOST_SAFARI = "com.prismdrop.app";
const MAX_STREAMS_PER_TAB = 60;
const MIN_PROGRESSIVE_BYTES = 200 * 1024;

const memoryTabs = new Map();
const pendingHeaders = new Map();
const notifyTimers = new Map();

async function detectBrowser() {
  if (IS_SAFARI) return "safari";
  try {
    if (navigator.brave && (await navigator.brave.isBrave())) return "brave";
  } catch (_) {}
  const ua = navigator.userAgent || "";
  if (ua.includes("Edg/")) return "edge";
  if (ua.includes("Arc/")) return "arc";
  if (ua.includes("Chrome/")) return "chrome";
  if (ua.includes("Chromium/")) return "chromium";
  return "unknown";
}

function emptyTabState() {
  return { streams: [], drm: [], page: null, extQueries: {} };
}

async function getTabState(tabId) {
  if (tabId == null || tabId < 0) return emptyTabState();
  if (memoryTabs.has(tabId)) return memoryTabs.get(tabId);
  try {
    if (api.storage?.session) {
      const key = `tab_${tabId}`;
      const res = await api.storage.session.get(key);
      if (res && res[key]) {
        memoryTabs.set(tabId, res[key]);
        return res[key];
      }
    }
  } catch (_) {}
  const fresh = emptyTabState();
  memoryTabs.set(tabId, fresh);
  return fresh;
}

async function saveTabState(tabId, state) {
  if (tabId == null || tabId < 0) return;
  memoryTabs.set(tabId, state);
  try {
    if (api.storage?.session) {
      await api.storage.session.set({ [`tab_${tabId}`]: state });
    }
  } catch (_) {}
  updateBadge(tabId, state);
}

async function clearTabState(tabId) {
  if (tabId == null || tabId < 0) return;
  memoryTabs.delete(tabId);
  try {
    if (api.storage?.session) await api.storage.session.remove(`tab_${tabId}`);
  } catch (_) {}
  updateBadge(tabId, emptyTabState());
}

let cachedExtensionEnabled = true;

async function isExtensionEnabled() {
  try {
    if (api.storage?.local) {
      const res = await api.storage.local.get("extensionEnabled");
      if (typeof res?.extensionEnabled === "boolean") {
        cachedExtensionEnabled = res.extensionEnabled;
        return res.extensionEnabled;
      }
    }
  } catch (_) {}
  return cachedExtensionEnabled;
}

function updateBadge(tabId, state) {
  try {
    if (!cachedExtensionEnabled) {
      api.action?.setBadgeText?.({ tabId, text: "OFF" });
      api.action?.setBadgeBackgroundColor?.({ tabId, color: "#6B7280" });
      return;
    }
    const count = state.streams.length;
    const text = count > 0 ? (count > 99 ? "99+" : String(count)) : "";
    api.action?.setBadgeText?.({ tabId, text });
    if (count > 0) {
      api.action?.setBadgeBackgroundColor?.({ tabId, color: state.drm.length ? "#D97706" : "#0A84FF" });
    }
  } catch (_) {}
}

async function refreshAllTabBadges() {
  try {
    const tabs = await api.tabs.query({});
    for (const t of tabs) {
      if (t.id != null) {
        const state = await getTabState(t.id);
        updateBadge(t.id, state);
      }
    }
  } catch (_) {}
}

isExtensionEnabled().then(() => refreshAllTabBadges()).catch(() => {});

function normalizeForDedupe(rawUrl) {
  try {
    const u = new URL(rawUrl);
    u.searchParams.delete("range");
    u.searchParams.delete("bytes");
    u.searchParams.delete("rn");
    u.searchParams.delete("rbuf");
    u.searchParams.delete("ump");
    return u.href;
  } catch (_) {
    return rawUrl;
  }
}

function isYTDLPPage(rawUrl) {
  try {
    const u = new URL(rawUrl);
    const h = u.hostname.toLowerCase();
    const hosts = ["youtube.com", "youtu.be", "music.youtube.com", "vimeo.com", "twitch.tv", "x.com", "twitter.com", "reddit.com", "tiktok.com", "instagram.com", "soundcloud.com"];
    return hosts.some((d) => h === d || h.endsWith("." + d));
  } catch (_) {
    return false;
  }
}

function isMediaSegment(url) {
  try {
    const u = new URL(url);
    const host = u.hostname.toLowerCase();
    // YouTube serves chunked SABR/range segments on googlevideo.com & UI beeps under /s/search/audio/
    if (host.endsWith("googlevideo.com")) return true;
    const path = u.pathname.toLowerCase();
    if (path.includes("/s/search/audio/") || path.includes("/poster_frames/")) return true;
    if (/\.(ts|m4s|cmfv|cmfa|vtt|srt|key|jpg|jpeg|png|webp|gif|svg|css|js|woff2?)$/.test(path)) return true;
    if (/\/(seg|chunk|frag|part)[-_]?\d+\./i.test(path)) return true;
  } catch (_) {}
  return false;
}

function classify(url, contentType) {
  const ct = (contentType || "").toLowerCase().split(";")[0].trim();
  if (ct === "application/vnd.apple.mpegurl" || ct === "application/x-mpegurl" || ct === "audio/mpegurl") {
    return "hls";
  }
  if (ct === "application/dash+xml") return "dash";
  if (ct.startsWith("video/") || ct.startsWith("audio/")) {
    if (ct === "video/mp2t") return null;
    return "progressive";
  }
  try {
    const u = new URL(url);
    const path = u.pathname.toLowerCase();
    if (path.endsWith(".m3u8") || path.endsWith(".m3u")) return "hls";
    if (path.endsWith(".mpd")) return "dash";
    if (/\.(mp4|m4v|webm|mov|mkv|m4a|mp3|ogg|opus)$/.test(path)) return "progressive";
    // YouTube / googlevideo.com/videoplayback & query-typed media streams
    const qMime = (u.searchParams.get("mime") || "").toLowerCase();
    if (qMime.startsWith("video/") || qMime.startsWith("audio/")) return "progressive";
  } catch (_) {}
  return null;
}

function extractForwardableHeaders(requestHeaders) {
  const out = {};
  if (!Array.isArray(requestHeaders)) return out;
  for (const h of requestHeaders) {
    if (!h?.name || !h?.value) continue;
    const lower = h.name.toLowerCase();
    if (
      lower === "cookie" ||
      lower === "referer" ||
      lower === "origin" ||
      lower === "user-agent" ||
      lower === "authorization" ||
      lower.startsWith("x-")
    ) {
      out[h.name] = h.value;
    }
  }
  return out;
}

function rankStream(stream, frameUrl) {
  let score = 0;
  if (frameUrl && stream.frameUrl === frameUrl) score += 20;
  if (stream.kind === "hls") {
    score += 100;
    if (/master|index|playlist/i.test(stream.url)) score += 15;
  } else if (stream.kind === "dash") {
    score += 90;
  } else if (stream.kind === "progressive") {
    score += 50;
    if (stream.size) score += Math.min(30, Math.log10(stream.size));
  }
  return score;
}

async function addStream(tabId, entry) {
  if (tabId == null || tabId < 0 || !entry.url) return;
  if (isMediaSegment(entry.url)) return;

  const state = await getTabState(tabId);
  const key = normalizeForDedupe(entry.url);
  const existingIdx = state.streams.findIndex((s) => normalizeForDedupe(s.url) === key);

  if (existingIdx >= 0) {
    const existing = state.streams[existingIdx];
    existing.headers = { ...existing.headers, ...(entry.headers || {}) };
    if (entry.mime && !existing.mime) existing.mime = entry.mime;
    if (entry.size && (!existing.size || entry.size > existing.size)) existing.size = entry.size;
    if (entry.kind && existing.kind === "unknown") existing.kind = entry.kind;
    if (entry.frameUrl && !existing.frameUrl) existing.frameUrl = entry.frameUrl;
  } else {
    state.streams.push({
      url: entry.url,
      kind: entry.kind || "unknown",
      mime: entry.mime || null,
      headers: entry.headers || {},
      size: entry.size || null,
      detectedAt: entry.detectedAt || Date.now(),
      via: entry.via || "webRequest",
      frameUrl: entry.frameUrl || null,
    });
    if (state.streams.length > MAX_STREAMS_PER_TAB) {
      state.streams.splice(0, state.streams.length - MAX_STREAMS_PER_TAB);
    }
    scheduleNativeDetectedPush(tabId);
  }

  await saveTabState(tabId, state);
}

if (api.webRequest) {
  const filter = {
    urls: ["<all_urls>"],
    types: ["media", "xmlhttprequest", "other", "object"],
  };

  try {
    api.webRequest.onBeforeSendHeaders.addListener(onBeforeSend, filter, ["requestHeaders", "extraHeaders"]);
  } catch (_) {
    try {
      api.webRequest.onBeforeSendHeaders.addListener(onBeforeSend, filter, ["requestHeaders"]);
    } catch (_) {}
  }

  try {
    api.webRequest.onHeadersReceived.addListener(onHeadersReceived, filter, ["responseHeaders"]);
  } catch (_) {}
}

function recordExtQuery(tabId, rawUrl) {
  try {
    const u = new URL(rawUrl);
    if (!u.search || u.search.length < 4) return;
    const path = u.pathname.toLowerCase();
    const m = /\.(key|ts|m4s|aac|mp4|cmfv|cmfa)$/.exec(path);
    if (!m) return;
    const key = `${u.hostname.toLowerCase()}|.${m[1]}`;
    const q = u.search.slice(1);
    getTabState(tabId).then((state) => {
      if (!state.extQueries) state.extQueries = {};
      if (state.extQueries[key] !== q) {
        state.extQueries[key] = q;
        saveTabState(tabId, state);
      }
    }).catch(() => {});
  } catch (_) {}
}

function onBeforeSend(details) {
  if (details.tabId < 0) return;
  recordExtQuery(details.tabId, details.url);
  const headers = extractForwardableHeaders(details.requestHeaders);
  pendingHeaders.set(details.requestId, {
    headers,
    url: details.url,
    tabId: details.tabId,
    frameUrl: details.documentUrl || details.initiator || null,
  });
  if (pendingHeaders.size > 400) {
    const firstKey = pendingHeaders.keys().next().value;
    pendingHeaders.delete(firstKey);
  }

  const kind = classify(details.url, null);
  if (kind === "hls" || kind === "dash") {
    addStream(details.tabId, {
      url: details.url,
      kind,
      headers,
      via: "webRequest",
      frameUrl: details.documentUrl || details.initiator || null,
    });
  }
}

function onHeadersReceived(details) {
  const captured = pendingHeaders.get(details.requestId);
  pendingHeaders.delete(details.requestId);
  if (details.tabId < 0) return;
  if (details.statusCode && (details.statusCode < 200 || details.statusCode >= 400)) return;

  let contentType = "";
  let contentLength = null;
  for (const h of details.responseHeaders || []) {
    const name = h.name?.toLowerCase();
    if (name === "content-type") contentType = h.value || "";
    else if (name === "content-length") {
      const n = Number(h.value);
      if (Number.isFinite(n) && n > 0) contentLength = n;
    } else if (name === "content-range") {
      const m = /\/(\d+)$/.exec(h.value || "");
      if (m) contentLength = Number(m[1]);
    }
  }

  const kind = classify(details.url, contentType);
  if (!kind) return;
  if (kind === "progressive" && contentLength != null && contentLength < MIN_PROGRESSIVE_BYTES) return;

  addStream(details.tabId, {
    url: details.url,
    kind,
    mime: contentType ? contentType.split(";")[0].trim() : null,
    headers: captured?.headers || {},
    size: contentLength,
    via: "webRequest",
    frameUrl: captured?.frameUrl || details.documentUrl || details.initiator || null,
  });
}

api.tabs?.onRemoved?.addListener((tabId) => clearTabState(tabId));
api.tabs?.onUpdated?.addListener((tabId, changeInfo) => {
  if (changeInfo.status === "loading" && changeInfo.url) clearTabState(tabId);
});

function setupContextMenus() {
  if (!api.contextMenus) return;
  try {
    api.contextMenus.removeAll(() => {
      api.contextMenus.create({
        id: "prismdrop-download",
        title: "Download with PrismDrop",
        contexts: ["link", "video", "audio", "image", "page"],
      });
    });
  } catch (_) {}
}

api.runtime?.onInstalled?.addListener(setupContextMenus);
api.runtime?.onStartup?.addListener(setupContextMenus);

// ---------------------------------------------------------------------------
// Universal Browser Download Interception (Chromium: chrome.downloads.onCreated)
// ---------------------------------------------------------------------------

async function isInterceptEnabled() {
  if (!(await isExtensionEnabled())) return false;
  try {
    if (api.storage?.local) {
      const res = await api.storage.local.get("interceptDownloads");
      if (typeof res?.interceptDownloads === "boolean") return res.interceptDownloads;
    }
  } catch (_) {}
  return true; // enabled by default (IDM behavior)
}

if (api.downloads?.onCreated) {
  api.downloads.onCreated.addListener(async (item) => {
    try {
      if (!(await isInterceptEnabled())) return;
      const url = item.finalUrl || item.url;
      if (!url || !/^https?:\/\//i.test(url)) return;
      // Skip tiny tracking/favicon/data saves (< 32 KB when size is known)
      if (item.totalBytes && item.totalBytes > 0 && item.totalBytes < 32 * 1024) return;
      // Skip .torrent files if user wants browser to open them directly, OR route them!
      if (item.state && item.state !== "in_progress") return;

      // Pause first so browser doesn't waste bandwidth; only cancel+erase if PrismDrop accepts it
      try { await api.downloads.pause(item.id); } catch (_) {}

      const browser = await detectBrowser();
      const headers = {};
      if (item.referrer) headers.Referer = item.referrer;
      if (navigator.userAgent) headers["User-Agent"] = navigator.userAgent;

      const enriched = await enrichWithCookies([
        {
          url,
          kind: classify(url, item.mime) || "file",
          mime: item.mime || null,
          headers,
          size: item.totalBytes > 0 ? item.totalBytes : null,
          detectedAt: Date.now(),
          via: "downloads",
        },
      ]);

      const rawName = (item.filename || "").split(/[\\/]/).pop() || "";
      const titleNoExt = rawName.replace(/\.[^.]+$/, "");

      const message = {
        v: 1,
        type: "grab",
        browser,
        tabId: null,
        frameUrl: item.referrer || url,
        page: {
          url: item.referrer || url,
          title: titleNoExt || rawName || "",
          thumbnail: null,
        },
        streams: enriched,
        preferredUrl: url,
        video: null,
        drm: [],
      };

      const res = await sendToNativeApp(message);
      if (res?.ok) {
        try { await api.downloads.cancel(item.id); } catch (_) {}
        try { await api.downloads.erase({ id: item.id }); } catch (_) {}
      } else {
        // PrismDrop unreachable — resume browser's own download so user is never blocked
        try { await api.downloads.resume(item.id); } catch (_) {}
      }
    } catch (_) {}
  });
}

api.contextMenus?.onClicked?.addListener(async (info, tab) => {
  if (info.menuItemId !== "prismdrop-download" || !tab?.id) return;
  const preferred = info.srcUrl || info.linkUrl || null;
  if (preferred && preferred.toLowerCase().startsWith("magnet:")) {
    await handleMagnetGrab(tab.id, preferred, { url: tab.url || "", title: tab.title || "", thumbnail: null });
    return;
  }
  await handleGrab(tab.id, {
    preferredUrl: preferred,
    frameUrl: info.frameUrl || tab.url,
    page: { url: tab.url || "", title: tab.title || "", thumbnail: null },
    video: null,
  });
});

async function enrichWithCookies(streams) {
  if (!api.cookies?.getAll) return streams;
  return Promise.all(
    streams.map(async (s) => {
      const headers = { ...(s.headers || {}) };
      const hasCookie = Object.keys(headers).some((k) => k.toLowerCase() === "cookie");
      if (!hasCookie) {
        try {
          const cookies = await api.cookies.getAll({ url: s.url });
          if (cookies && cookies.length > 0) {
            headers.Cookie = cookies.map((c) => `${c.name}=${c.value}`).join("; ");
          }
        } catch (_) {}
      }
      return {
        url: s.url,
        kind: s.kind || "unknown",
        mime: s.mime || null,
        headers,
        size: s.size || null,
        detectedAt: s.detectedAt || Date.now(),
        via: s.via || "webRequest",
      };
    })
  );
}

const LOOPBACK_IPC_URL = "http://127.0.0.1:47821/ipc";

async function sendViaLoopbackHTTP(message) {
  try {
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), 2000);
    const res = await fetch(LOOPBACK_IPC_URL, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(message),
      signal: ctrl.signal,
    });
    clearTimeout(timer);
    if (!res.ok) return { ok: false, error: `HTTP ${res.status}` };
    const data = await res.json().catch(() => ({ ok: true }));
    return data || { ok: true };
  } catch (err) {
    return { ok: false, error: err?.message || String(err) };
  }
}

async function sendViaNativeMessaging(message) {
  const host = IS_SAFARI ? NATIVE_HOST_SAFARI : NATIVE_HOST_CHROMIUM;
  if (!api.runtime?.sendNativeMessage) {
    return { ok: false, error: "Native Messaging API unavailable" };
  }
  try {
    if (typeof globalThis.browser !== "undefined" && typeof globalThis.browser?.runtime?.sendNativeMessage === "function") {
      const response = await globalThis.browser.runtime.sendNativeMessage(host, message);
      return response || { ok: true };
    }
    return await new Promise((resolve) => {
      try {
        api.runtime.sendNativeMessage(host, message, (response) => {
          const err = api.runtime.lastError;
          if (err) resolve({ ok: false, error: err.message });
          else resolve(response || { ok: true });
        });
      } catch (e) {
        resolve({ ok: false, error: e?.message || String(e) });
      }
    });
  } catch (err) {
    return { ok: false, error: err?.message || String(err) };
  }
}

async function sendToNativeApp(message) {
  // 1. Fast path when app is already open: try loopback HTTP for detected/ping,
  //    or Native Messaging first for grab/magnet (which also auto-launches the app if closed!).
  if (message.type === "detected" || message.type === "ping") {
    const httpRes = await sendViaLoopbackHTTP(message);
    if (httpRes.ok) return httpRes;
    return await sendViaNativeMessaging(message);
  }
  const nativeRes = await sendViaNativeMessaging(message);
  if (nativeRes.ok) return nativeRes;
  // 2. Fallback: direct loopback HTTP in case app is open but native host had a hiccup
  const httpRes = await sendViaLoopbackHTTP(message);
  if (httpRes.ok) return httpRes;
  return nativeRes;
}

function base64UrlEncode(str) {
  const bytes = new TextEncoder().encode(str);
  let binary = "";
  for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function fallbackURLScheme(message) {
  const slim = {
    ...message,
    streams: (message.streams || []).slice(0, 6).map((s) => ({
      ...s,
      headers: Object.fromEntries(
        Object.entries(s.headers || {}).filter(([k]) => k.toLowerCase() !== "cookie")
      ),
    })),
  };
  const payload = base64UrlEncode(JSON.stringify(slim));
  const url = `prismdrop://ingest?payload=${payload}`;
  try {
    const tab = await api.tabs.create({ url, active: false });
    if (tab?.id != null) {
      setTimeout(() => {
        try {
          api.tabs.remove(tab.id);
        } catch (_) {}
      }, 1500);
    }
    return { ok: true, fallback: true };
  } catch (err) {
    return { ok: false, error: err?.message || String(err) };
  }
}

function isGenericOrCDNTitle(t) {
  const s = (t || "").trim();
  if (!s || s.length < 2) return true;
  if (/^https?:\/\//i.test(s)) return true;
  if (/^(video|video player|player|embed|stream|watch|index|master|playlist|manifest|untitled)$/i.test(s)) return true;
  // Bare UUID, hex hash, or CDN filename like a9f3e21b-4c2d.mp4
  if (/^[0-9a-f_-]{12,}(\.[a-z0-9]{2,4})?$/i.test(s)) return true;
  // Embedded CDN player titles like "Watch TID0066369.mp4 - VOE Content Delivery Network (CDN) & Video Cloud"
  if (/content delivery network|\(cdn\)|video cloud|^watch\s+[a-z0-9_-]+\.(mp4|mkv|webm|m3u8)/i.test(s)) return true;
  return false;
}

function titleFromPageURL(rawUrl) {
  try {
    const u = new URL(rawUrl);
    const segs = u.pathname.split("/").filter(Boolean);
    const last = segs[segs.length - 1] || "";
    const cleaned = decodeURIComponent(last).replace(/\.[a-z0-9]{2,4}$/i, "").replace(/[-_]+/g, " ").trim();
    if (cleaned.length >= 4 && !isGenericOrCDNTitle(cleaned)) {
      return cleaned.replace(/\b\w/g, (c) => c.toUpperCase());
    }
  } catch (_) {}
  return "";
}

function pickBestTitle(reqPage, tab, statePage) {
  // Always prioritize the top-level browser tab title & top-frame page metadata
  // over an embedded cross-origin CDN iframe's document.title.
  const isTop = reqPage?.isTopFrame === true && (!reqPage?.url || !tab?.url || reqPage.url === tab.url);
  const candidates = isTop
    ? [statePage?.title, tab?.title, reqPage?.title]
    : [tab?.title, statePage?.title, titleFromPageURL(tab?.url || statePage?.url || ""), reqPage?.title];
  for (const c of candidates) {
    if (c && !isGenericOrCDNTitle(c)) return c.trim();
  }
  return (tab?.title || statePage?.title || titleFromPageURL(tab?.url || "") || reqPage?.title || "").trim();
}

function scheduleNativeDetectedPush(tabId) {
  if (notifyTimers.has(tabId)) clearTimeout(notifyTimers.get(tabId));
  notifyTimers.set(
    tabId,
    setTimeout(async () => {
      notifyTimers.delete(tabId);
      try {
        const state = await getTabState(tabId);
        if (!state.streams.length) return;
        const tab = await api.tabs.get(tabId).catch(() => null);
        const browser = await detectBrowser();
        const sorted = [...state.streams].sort((a, b) => rankStream(b, null) - rankStream(a, null));
        const streams = await enrichWithCookies(sorted.slice(0, 12));
        await sendToNativeApp({
          v: 1,
          type: "detected",
          browser,
          tabId,
          frameUrl: tab?.url || null,
          page: {
            url: tab?.url || state.page?.url || "",
            title: pickBestTitle(null, tab, state.page),
            thumbnail: state.page?.thumbnail || null,
          },
          streams,
          preferredUrl: streams[0]?.url || null,
          video: null,
          drm: state.drm,
        });
      } catch (_) {}
    }, 800)
  );
}

async function handleGrab(tabId, req) {
  const state = await getTabState(tabId);
  const tab = tabId != null ? await api.tabs.get(tabId).catch(() => null) : null;
  const browser = await detectBrowser();
  const frameUrl = req.frameUrl || tab?.url || null;
  const topUrl = tab?.url || req.page?.url || state.page?.url || "";

  // For YouTube & JS-player sites, always send the clean watch/page URL so PrismDrop's
  // bundled yt-dlp resolves every 4K/1080p/720p video & audio track instead of UI sound effects.
  if (isYTDLPPage(topUrl)) {
    const message = {
      v: 1,
      type: "grab",
      browser,
      tabId: tabId ?? null,
      frameUrl: topUrl,
      page: {
        url: topUrl,
        title: pickBestTitle(req.page, tab, state.page),
        thumbnail: req.page?.thumbnail || state.page?.thumbnail || null,
      },
      streams: [],
      preferredUrl: topUrl,
      video: req.video || null,
      drm: state.drm,
    };
    const res = await sendToNativeApp(message);
    if (res.ok) return res;
    const fb = await fallbackURLScheme(message);
    return { ok: fb.ok, fallback: true, error: res.error };
  }

  let candidates = [...state.streams];
  if (req.preferredUrl && !req.preferredUrl.startsWith("blob:")) {
    const norm = normalizeForDedupe(req.preferredUrl);
    if (!candidates.some((s) => normalizeForDedupe(s.url) === norm)) {
      candidates.unshift({
        url: req.preferredUrl,
        kind: classify(req.preferredUrl, null) || "progressive",
        mime: null,
        headers: frameUrl ? { Referer: frameUrl } : {},
        size: null,
        detectedAt: Date.now(),
        via: "video-src",
        frameUrl,
      });
    }
  }

  candidates.sort((a, b) => rankStream(b, frameUrl) - rankStream(a, frameUrl));
  const streams = await enrichWithCookies(candidates.slice(0, 20));

  const preferredUrl =
    req.preferredUrl && !req.preferredUrl.startsWith("blob:")
      ? req.preferredUrl
      : req.video?.currentSrc && !req.video.currentSrc.startsWith("blob:")
        ? req.video.currentSrc
        : streams[0]?.url || null;

  const message = {
    v: 1,
    type: "grab",
    browser,
    tabId: tabId ?? null,
    frameUrl,
    page: {
      url: tab?.url || req.page?.url || state.page?.url || "",
      title: pickBestTitle(req.page, tab, state.page),
      thumbnail: req.page?.thumbnail || state.page?.thumbnail || null,
    },
    streams,
    preferredUrl,
    video: req.video || null,
    drm: state.drm,
    extQueries: state.extQueries || {},
  };

  const res = await sendToNativeApp(message);
  if (res.ok) return res;

  const fb = await fallbackURLScheme(message);
  return { ok: fb.ok, fallback: true, error: res.error };
}

async function handleFileGrab(tabId, url, filename, page) {
  const browser = await detectBrowser();
  const headers = {};
  if (page?.url) headers.Referer = page.url;
  if (navigator.userAgent) headers["User-Agent"] = navigator.userAgent;
  const enriched = await enrichWithCookies([
    {
      url,
      kind: classify(url, null) || "file",
      mime: null,
      headers,
      size: null,
      detectedAt: Date.now(),
      via: "link",
    },
  ]);
  const titleNoExt = (filename || "").replace(/\.[^.]+$/, "");
  const message = {
    v: 1,
    type: "grab",
    browser,
    tabId: tabId ?? null,
    frameUrl: page?.url || url,
    page: {
      url: page?.url || url,
      title: titleNoExt || page?.title || "",
      thumbnail: null,
    },
    streams: enriched,
    preferredUrl: url,
    video: null,
    drm: [],
  };
  const res = await sendToNativeApp(message);
  if (res.ok) return res;
  const fb = await fallbackURLScheme(message);
  return { ok: fb.ok, fallback: true, error: res.error };
}

async function handleMagnetGrab(tabId, magnet, page) {
  const browser = await detectBrowser();
  const message = {
    v: 1,
    type: "magnet",
    browser,
    tabId: tabId ?? null,
    frameUrl: page?.url || null,
    page: {
      url: page?.url || "",
      title: page?.title || "",
      thumbnail: null,
    },
    streams: [],
    preferredUrl: magnet,
    video: null,
    drm: [],
  };
  const res = await sendToNativeApp(message);
  if (res.ok) return res;
  const fb = await fallbackURLScheme(message);
  return { ok: fb.ok, fallback: true, error: res.error };
}

api.runtime?.onMessage?.addListener((msg, sender, sendResponse) => {
  const tabId = msg.tabId ?? sender.tab?.id ?? null;

  (async () => {
    switch (msg?.cmd) {
      case "page-stream": {
        if (tabId != null && msg.stream?.url) {
          await addStream(tabId, {
            ...msg.stream,
            frameUrl: sender.url || sender.tab?.url || null,
            headers: sender.url ? { Referer: sender.url } : {},
          });
        }
        return { ok: true };
      }
      case "page-drm": {
        if (tabId != null && msg.system) {
          const state = await getTabState(tabId);
          if (!state.drm.includes(msg.system)) {
            state.drm.push(msg.system);
            await saveTabState(tabId, state);
          }
        }
        return { ok: true };
      }
      case "page-meta": {
        if (tabId != null && msg.page) {
          const state = await getTabState(tabId);
          state.page = { ...(state.page || {}), ...msg.page };
          await saveTabState(tabId, state);
        }
        return { ok: true };
      }
      case "get-streams": {
        const state = await getTabState(tabId);
        const frameUrl = msg.frameUrl || sender.url || null;
        const sorted = [...state.streams].sort((a, b) => rankStream(b, frameUrl) - rankStream(a, frameUrl));
        return { ok: true, streams: sorted, drm: state.drm };
      }
      case "grab": {
        return await handleGrab(tabId, msg);
      }
      case "grab-magnet": {
        return await handleMagnetGrab(tabId, msg.magnet, msg.page);
      }
      case "grab-file": {
        return await handleFileGrab(tabId, msg.url, msg.filename, msg.page);
      }
      case "get-settings": {
        const extOn = await isExtensionEnabled();
        let intercept = true;
        try {
          if (api.storage?.local) {
            const res = await api.storage.local.get("interceptDownloads");
            if (typeof res?.interceptDownloads === "boolean") intercept = res.interceptDownloads;
          }
        } catch (_) {}
        return { ok: true, extensionEnabled: extOn, interceptDownloads: intercept };
      }
      case "set-extension-enabled": {
        const on = Boolean(msg.enabled);
        cachedExtensionEnabled = on;
        try {
          if (api.storage?.local) await api.storage.local.set({ extensionEnabled: on });
        } catch (_) {}
        await refreshAllTabBadges();
        return { ok: true, extensionEnabled: on };
      }
      case "set-intercept": {
        try {
          if (api.storage?.local) await api.storage.local.set({ interceptDownloads: Boolean(msg.enabled) });
        } catch (_) {}
        return { ok: true, interceptDownloads: Boolean(msg.enabled) };
      }
      case "ping": {
        const browser = await detectBrowser();
        return await sendToNativeApp({
          v: 1,
          type: "ping",
          browser,
          tabId,
          frameUrl: null,
          page: { url: "", title: "", thumbnail: null },
          streams: [],
          preferredUrl: null,
          video: null,
          drm: [],
        });
      }
      default:
        return { ok: false, error: "Unknown command" };
    }
  })()
    .then(sendResponse)
    .catch((err) => sendResponse({ ok: false, error: err?.message || String(err) }));

  return true;
});
