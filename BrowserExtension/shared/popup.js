const api = globalThis.browser ?? globalThis.chrome;

const statusEl = document.getElementById("status");
const drmEl = document.getElementById("drm-banner");
const listEl = document.getElementById("list");
const pingBtn = document.getElementById("ping-btn");
const grabPageBtn = document.getElementById("grab-page");
const enabledToggle = document.getElementById("enabled-toggle");
const interceptRow = document.getElementById("intercept-row");
const interceptToggle = document.getElementById("intercept-toggle");

function syncToggleUI() {
  const on = enabledToggle ? enabledToggle.checked : true;
  if (interceptToggle) interceptToggle.disabled = !on;
  if (interceptRow) interceptRow.style.opacity = on ? "1" : "0.45";
}

if (enabledToggle || interceptToggle) {
  api.runtime.sendMessage({ cmd: "get-settings" }).then((res) => {
    if (res) {
      if (enabledToggle && typeof res.extensionEnabled === "boolean") {
        enabledToggle.checked = res.extensionEnabled;
      }
      if (interceptToggle && typeof res.interceptDownloads === "boolean") {
        interceptToggle.checked = res.interceptDownloads;
      }
      syncToggleUI();
    }
  }).catch(() => {});

  if (enabledToggle) {
    enabledToggle.addEventListener("change", () => {
      syncToggleUI();
      api.runtime.sendMessage({ cmd: "set-extension-enabled", enabled: enabledToggle.checked }).catch(() => {});
    });
  }
  if (interceptToggle) {
    interceptToggle.addEventListener("change", () => {
      api.runtime.sendMessage({ cmd: "set-intercept", enabled: interceptToggle.checked }).catch(() => {});
    });
  }
}

let activeTab = null;

function formatBytes(n) {
  if (!n || n <= 0) return "";
  if (n >= 1073741824) return `${(n / 1073741824).toFixed(1)} GB`;
  if (n >= 1048576) return `${(n / 1048576).toFixed(1)} MB`;
  return `${Math.round(n / 1024)} KB`;
}

async function pingApp() {
  statusEl.textContent = "Checking app…";
  statusEl.className = "status";
  const res = await api.runtime.sendMessage({ cmd: "ping" }).catch(() => null);
  if (res?.ok) {
    statusEl.textContent = `Connected to ${res.app || "PrismDrop"} ${res.version || ""}`.trim();
    statusEl.className = "status ok";
  } else {
    statusEl.textContent = "Native host offline (URL fallback active)";
    statusEl.className = "status err";
  }
}

async function loadTabStreams() {
  const tabs = await api.tabs.query({ active: true, currentWindow: true });
  activeTab = tabs[0] || null;
  if (!activeTab) return;

  const res = await api.runtime.sendMessage({ cmd: "get-streams", tabId: activeTab.id }).catch(() => null);
  const streams = res?.streams || [];
  const drm = res?.drm || [];

  if (drm.length > 0) {
    drmEl.textContent = `DRM detected (${drm.join(", ")}). Protected streams cannot be downloaded.`;
    drmEl.classList.remove("hidden");
  } else {
    drmEl.classList.add("hidden");
  }

  listEl.innerHTML = "";
  if (!streams.length) {
    listEl.innerHTML = `<div class="empty">No streams detected yet. Start playing a video on this tab.</div>`;
    return;
  }

  streams.forEach((s) => {
    const row = document.createElement("div");
    row.className = "row";

    const meta = document.createElement("div");
    meta.className = "meta";

    let display = s.url;
    try {
      const u = new URL(s.url);
      const last = u.pathname.split("/").filter(Boolean).pop() || u.hostname;
      display = `${u.hostname}/${last}`;
    } catch (_) {}

    const urlDiv = document.createElement("div");
    urlDiv.className = "url";
    urlDiv.textContent = display;
    urlDiv.title = s.url;

    const sub = document.createElement("div");
    sub.className = "sub";
    const badge = document.createElement("span");
    badge.className = "badge";
    badge.textContent = (s.kind || "FILE").toUpperCase();
    sub.appendChild(badge);
    const infoParts = [s.via, formatBytes(s.size)].filter(Boolean).join(" · ");
    sub.appendChild(document.createTextNode(infoParts));

    meta.appendChild(urlDiv);
    meta.appendChild(sub);

    const btn = document.createElement("button");
    btn.className = "dl-btn";
    btn.textContent = "Download";
    btn.onclick = async () => {
      btn.textContent = "Sent ✓";
      await api.runtime.sendMessage({
        cmd: "grab",
        tabId: activeTab.id,
        preferredUrl: s.url,
        frameUrl: activeTab.url,
        page: { url: activeTab.url, title: activeTab.title, thumbnail: null },
      });
      setTimeout(() => (btn.textContent = "Download"), 1200);
    };

    row.appendChild(meta);
    row.appendChild(btn);
    listEl.appendChild(row);
  });
}

pingBtn.addEventListener("click", pingApp);
grabPageBtn.addEventListener("click", async () => {
  if (!activeTab) return;
  await api.runtime.sendMessage({
    cmd: "grab",
    tabId: activeTab.id,
    preferredUrl: null,
    frameUrl: activeTab.url,
    page: { url: activeTab.url, title: activeTab.title, thumbnail: null },
  });
  window.close();
});

pingApp();
loadTabStreams();
