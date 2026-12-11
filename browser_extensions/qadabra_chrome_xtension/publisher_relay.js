// Top frame of every site. Brave often withholds both chrome.runtime and
// content scripts from a third-party qadabra.app iframe, so the iframe
// cannot reach the vault itself. This script can: it asks the service
// worker to redeem the vault and postMessages the one-shot widget socket
// token straight into the iframe.
//
// The vault identity token never leaves the service worker. The widget
// token is not written onto the publisher page; postMessage delivers it
// only to a Qadabra widget origin, once the iframe has either announced
// readiness or finished loading.

const bound = new WeakSet();
const inflight = new WeakSet();
const acked = new WeakMap();
const attempted = new WeakMap();
const lastSrc = new WeakMap();
const lastReadyAt = new WeakMap();
let generation = 0;

function qadabraWidget(iframe) {
  let url;
  try {
    url = new URL(iframe.src, window.location.href);
  } catch (_err) {
    return null;
  }

  const host = url.hostname;
  const ours =
    host === "qadabra.app" ||
    host.endsWith(".qadabra.app") ||
    host === "qlinkin.bio" ||
    host === "www.qlinkin.bio" ||
    host === "localhost" ||
    host.endsWith(".gigalixirapp.com");

  if (!ours || !url.pathname.startsWith("/widgets/")) return null;
  return { origin: url.origin, syncId: url.searchParams.get("sync_id") };
}

function framesIn(win, found) {
  let iframes;
  try {
    iframes = win.document.querySelectorAll("iframe");
  } catch (_err) {
    return;
  }

  iframes.forEach((iframe) => {
    found.push(iframe);
    try {
      framesIn(iframe.contentWindow, found);
    } catch (_err) {
      // Cross-origin frame. Its own document is not ours to walk.
    }
  });
}

function findFrameBySource(source, origin) {
  if (!source) return null;
  const found = [];
  framesIn(window, found);
  for (const iframe of found) {
    const target = qadabraWidget(iframe);
    if (target && target.origin === origin && iframe.contentWindow === source) {
      return iframe;
    }
  }
  return null;
}

async function relayFrame(iframe, { force = false, syncIdOverride = null } = {}) {
  if (inflight.has(iframe)) return;
  if (!force && acked.get(iframe) === generation) return;
  if (!force && attempted.get(iframe) === generation) return;

  const target = qadabraWidget(iframe);
  if (!target || !iframe.contentWindow) return;

  const myGen = generation;
  inflight.add(iframe);
  attempted.set(iframe, myGen);

  let response = null;
  try {
    response = await chrome.runtime.sendMessage({
      type: "qadabra:auth:relay-widget",
      sync_id: syncIdOverride || target.syncId,
      origin: target.origin
    });
  } catch (_err) {
    response = null;
  }
  inflight.delete(iframe);

  if (!response?.widget_token || !iframe.contentWindow) return;

  iframe.contentWindow.postMessage(
    {
      type: "qadabra:auth:please-reconnect",
      reason: "extension_exchange",
      widget_token: response.widget_token
    },
    target.origin
  );
}

function bindFrame(iframe) {
  if (bound.has(iframe)) return;
  bound.add(iframe);

  // Fallback for widgets that haven't deployed the ready-beacon yet, or
  // reloads inside the iframe: `load` fires after deferred scripts run.
  iframe.addEventListener("load", () => {
    if (!qadabraWidget(iframe)) return;
    if (acked.get(iframe) === generation) return;
    relayFrame(iframe);
  });
}

function scan({ ready = false } = {}) {
  const found = [];
  framesIn(window, found);
  found.forEach((iframe) => {
    const target = qadabraWidget(iframe);
    if (!target) return;

    const prevSrc = lastSrc.get(iframe);
    if (prevSrc && prevSrc !== iframe.src) {
      acked.delete(iframe);
      attempted.delete(iframe);
    }
    lastSrc.set(iframe, iframe.src);

    bindFrame(iframe);
    if (ready) relayFrame(iframe);
  });
}

window.addEventListener("message", (event) => {
  const type = event.data?.type;
  if (type !== "qadabra:widget:ready" && type !== "qadabra:widget:relay-ack") return;

  const iframe = findFrameBySource(event.source, event.origin);
  if (!iframe) return;

  bindFrame(iframe);

  if (type === "qadabra:widget:relay-ack") {
    acked.set(iframe, generation);
    return;
  }

  const now = Date.now();
  if (now - (lastReadyAt.get(iframe) || 0) < 3000) return;
  lastReadyAt.set(iframe, now);
  acked.delete(iframe);
  const syncId = typeof event.data?.sync_id === "string" ? event.data.sync_id : null;
  relayFrame(iframe, { force: true, syncIdOverride: syncId });
});

chrome.storage.onChanged.addListener((changes, area) => {
  if (area !== "local") return;
  const authChanged = Object.entries(changes).some(([key, change]) => {
    if (key === "qadabra_env") return change.newValue !== change.oldValue;
    return (
      (key === "qadabra_identity_token" || key.startsWith("qadabra_identity_token_")) &&
      change.newValue &&
      change.newValue !== change.oldValue
    );
  });
  if (!authChanged) return;
  generation += 1;
  scan({ ready: true });
});

scan({ ready: document.readyState === "complete" });

if (document.readyState !== "complete") {
  window.addEventListener("load", () => scan({ ready: true }), { once: true });
}

const observer = new MutationObserver(() => scan({ ready: false }));
observer.observe(document.documentElement, {
  childList: true,
  subtree: true,
  attributes: true,
  attributeFilter: ["src"]
});
