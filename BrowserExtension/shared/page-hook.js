/**
 * PrismDrop MAIN-world page hook.
 *
 * Runs inside the page's JavaScript realm (before site scripts via document_start)
 * to observe dynamically created streams, extensionless manifests, blob: MSE
 * players, and EME DRM key-system requests.
 *
 * Never mutates page semantics; all hooks are wrapped in try/catch.
 */
(() => {
  if (globalThis.__prismdropHookInstalled) return;
  globalThis.__prismdropHookInstalled = true;

  const CHANNEL = "__prismdrop_v1__";
  const seen = new Set();

  function post(event, detail) {
    try {
      window.postMessage({ [CHANNEL]: true, event, detail }, "*");
    } catch (_) {}
  }

  function resolveURL(raw) {
    try {
      if (!raw || typeof raw !== "string") return null;
      if (raw.startsWith("data:") || raw.startsWith("javascript:")) return null;
      return new URL(raw, document.baseURI).href;
    } catch (_) {
      return null;
    }
  }

  function classifyURL(url, mime) {
    const m = (mime || "").toLowerCase();
    if (m.includes("mpegurl")) return "hls";
    if (m.includes("dash+xml")) return "dash";
    if (m.startsWith("video/") || m.startsWith("audio/")) return "progressive";
    try {
      const path = new URL(url).pathname.toLowerCase();
      if (path.endsWith(".m3u8") || path.endsWith(".m3u")) return "hls";
      if (path.endsWith(".mpd")) return "dash";
      if (/\.(mp4|m4v|webm|mov|mkv|m4a|mp3|ogg|opus)$/.test(path)) return "progressive";
    } catch (_) {}
    return null;
  }

  function looksLikeSegment(url) {
    try {
      const path = new URL(url).pathname.toLowerCase();
      return /\.(ts|m4s|cmfv|cmfa|vtt|srt|key)$/.test(path);
    } catch (_) {
      return false;
    }
  }

  function reportStream(url, via, mime, kindOverride) {
    const resolved = resolveURL(url);
    if (!resolved || resolved.startsWith("blob:") || looksLikeSegment(resolved)) return;
    const kind = kindOverride || classifyURL(resolved, mime);
    if (!kind) return;
    const dedupeKey = `${kind}:${resolved}`;
    if (seen.has(dedupeKey)) return;
    seen.add(dedupeKey);
    post("stream", {
      url: resolved,
      kind,
      mime: mime || null,
      via,
      detectedAt: Date.now(),
    });
  }

  function detectDRMSystem(keySystem) {
    const s = String(keySystem || "").toLowerCase();
    if (s.includes("widevine")) return "widevine";
    if (s.includes("fps") || s.includes("fairplay") || s.includes("apple")) return "fairplay";
    if (s.includes("playready") || s.includes("microsoft")) return "playready";
    if (s.includes("clearkey")) return "clearkey";
    return null;
  }

  // 1. Wrap window.fetch
  try {
    const origFetch = window.fetch;
    if (typeof origFetch === "function") {
      window.fetch = function prismdropFetch(input, init) {
        const reqUrl =
          typeof input === "string"
            ? input
            : input instanceof URL
              ? input.href
              : input && typeof input.url === "string"
                ? input.url
                : null;

        if (reqUrl) reportStream(reqUrl, "fetch", null);

        const promise = origFetch.apply(this, arguments);
        if (promise && typeof promise.then === "function") {
          promise.then(
            (res) => {
              try {
                if (!res) return;
                const finalUrl = res.url || reqUrl;
                const ct = res.headers && res.headers.get ? res.headers.get("content-type") || "" : "";
                const kind = classifyURL(finalUrl, ct);
                if (kind) {
                  reportStream(finalUrl, "fetch", ct, kind);
                } else if (
                  finalUrl &&
                  !looksLikeSegment(finalUrl) &&
                  (ct.includes("text/plain") || ct.includes("octet-stream") || ct.includes("xml") || ct === "")
                ) {
                  // Cheaply sniff extensionless manifests when URL hints at playlist/manifest
                  if (/m3u8|mpd|manifest|playlist|master/i.test(finalUrl)) {
                    res
                      .clone()
                      .text()
                      .then((txt) => {
                        const head = (txt || "").trimStart().slice(0, 128);
                        if (head.startsWith("#EXTM3U")) reportStream(finalUrl, "fetch", "application/vnd.apple.mpegurl", "hls");
                        else if (head.includes("<MPD")) reportStream(finalUrl, "fetch", "application/dash+xml", "dash");
                      })
                      .catch(() => {});
                  }
                }
              } catch (_) {}
            },
            () => {}
          );
        }
        return promise;
      };
    }
  } catch (_) {}

  // 2. Wrap XMLHttpRequest
  try {
    const origOpen = XMLHttpRequest.prototype.open;
    const origSend = XMLHttpRequest.prototype.send;

    XMLHttpRequest.prototype.open = function (method, url) {
      try {
        this.__gg_url = typeof url === "string" ? url : url ? String(url) : null;
        if (this.__gg_url) reportStream(this.__gg_url, "xhr", null);
      } catch (_) {}
      return origOpen.apply(this, arguments);
    };

    XMLHttpRequest.prototype.send = function () {
      try {
        this.addEventListener(
          "load",
          function () {
            try {
              const finalUrl = this.responseURL || this.__gg_url;
              const ct = this.getResponseHeader("content-type") || "";
              const kind = classifyURL(finalUrl, ct);
              if (kind) {
                reportStream(finalUrl, "xhr", ct, kind);
              } else if (
                finalUrl &&
                (!this.responseType || this.responseType === "text") &&
                typeof this.responseText === "string"
              ) {
                const head = this.responseText.trimStart().slice(0, 64);
                if (head.startsWith("#EXTM3U")) reportStream(finalUrl, "xhr", "application/vnd.apple.mpegurl", "hls");
                else if (head.includes("<MPD")) reportStream(finalUrl, "xhr", "application/dash+xml", "dash");
              }
            } catch (_) {}
          },
          { once: true }
        );
      } catch (_) {}
      return origSend.apply(this, arguments);
    };
  } catch (_) {}

  // 3. Wrap HTMLMediaElement.prototype.src
  try {
    const desc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, "src");
    if (desc && typeof desc.set === "function") {
      Object.defineProperty(HTMLMediaElement.prototype, "src", {
        configurable: true,
        enumerable: desc.enumerable,
        get: desc.get,
        set(val) {
          try {
            if (typeof val === "string" && !val.startsWith("blob:")) {
              reportStream(val, "video-src", null);
            }
          } catch (_) {}
          return desc.set.call(this, val);
        },
      });
    }
  } catch (_) {}

  // 4. Observe MediaSource (MSE) codecs & blob creation
  try {
    if (typeof MediaSource !== "undefined" && MediaSource.prototype.addSourceBuffer) {
      const origAdd = MediaSource.prototype.addSourceBuffer;
      MediaSource.prototype.addSourceBuffer = function (mimeCodec) {
        try {
          post("mse", { mime: String(mimeCodec || "") });
        } catch (_) {}
        return origAdd.apply(this, arguments);
      };
    }
  } catch (_) {}

  // 5. Observe EME DRM (Widevine / FairPlay / PlayReady / ClearKey)
  try {
    if (navigator.requestMediaKeySystemAccess) {
      const origEME = navigator.requestMediaKeySystemAccess.bind(navigator);
      navigator.requestMediaKeySystemAccess = function (keySystem, configs) {
        try {
          const sys = detectDRMSystem(keySystem);
          if (sys) post("drm", { system: sys, raw: keySystem });
        } catch (_) {}
        return origEME(keySystem, configs);
      };
    }
  } catch (_) {}

  // Safari legacy FairPlay EME
  try {
    if (typeof window.WebKitMediaKeys === "function") {
      const OrigWK = window.WebKitMediaKeys;
      const origIsType = OrigWK.isTypeSupported;
      window.WebKitMediaKeys = function (keySystem) {
        const sys = detectDRMSystem(keySystem) || "fairplay";
        post("drm", { system: sys, raw: String(keySystem || "") });
        return new OrigWK(keySystem);
      };
      window.WebKitMediaKeys.prototype = OrigWK.prototype;
      if (origIsType) window.WebKitMediaKeys.isTypeSupported = origIsType.bind(OrigWK);
    }
  } catch (_) {}

  // Announce presence so content.js knows MAIN-world hook is active (Safari fallback check).
  post("ready", { v: 1 });
  window.addEventListener("message", (ev) => {
    if (ev.source === window && ev.data && ev.data[CHANNEL] && ev.data.event === "ping-hook") {
      post("ready", { v: 1 });
    }
  });
})();
