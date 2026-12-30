(function () {
  "use strict";

  if (window.tiqitPassInitialized) {
    console.log("[Tiqit Pass] Already initialized, skipping");
    return;
  }
  window.tiqitPassInitialized = true;

  // Publisher pages must iframe Qadabra, not themselves.
  // Local demosite / tunnel hosts hit the local Phoenix app on :4001.
  function resolveBaseUrl() {
    var host = window.location.hostname;
    if (host === "localhost" || host === "127.0.0.1") {
      return "https://localhost:4001";
    }
    return "https://qadabra.app";
  }

  // One id per host page, shared by every Qadabra widget iframe on it, so
  // a sign-in in one widget reaches the others even when the browser
  // withholds the widget session cookie.
  function pageSyncId() {
    if (window.__qadabraSyncId) return window.__qadabraSyncId;
    var id;
    if (window.crypto && typeof window.crypto.randomUUID === "function") {
      id = window.crypto.randomUUID();
    } else {
      id = "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx".replace(/[xy]/g, function (c) {
        var r = (Math.random() * 16) | 0;
        return (c === "x" ? r : (r & 0x3) | 0x8).toString(16);
      });
    }
    window.__qadabraSyncId = id;
    return id;
  }

  function revealGatedContent(marker) {
    var el = marker.nextElementSibling;
    while (el) {
      if (el.style) {
        el.style.display = "";
        el.style.visibility = "";
      }
      el = el.nextElementSibling;
    }
    marker.style.display = "none";
  }

  function dismissOverlay(iframe) {
    if (iframe && iframe.parentNode) {
      iframe.parentNode.removeChild(iframe);
    }
  }

  function initTiqitPassWidget() {
    console.log("[Tiqit Pass] Initializing widget...");
    var gate = document.getElementById("tiqit-pass-gate");
    if (!gate) {
      console.warn("Tiqit Pass: Marker #tiqit-pass-gate not found");
      return;
    }

    var catalogId = gate.getAttribute("data-catalog-id");
    if (!catalogId) {
      console.warn("Tiqit Pass: data-catalog-id attribute not found");
      return;
    }

    var homeHref = gate.getAttribute("data-home-href") || "index.html";
    var marker = document.getElementById("tiqit-pass-hide-start");
    var baseUrl = resolveBaseUrl();
    var iframeUrl =
      baseUrl +
      "/widgets/tiqit_pass/" +
      encodeURIComponent(catalogId) +
      "?host_url=" +
      encodeURIComponent(document.URL) +
      "&sync_id=" +
      encodeURIComponent(pageSyncId());

    // Browsers paint an opaque backdrop behind an iframe whose color-scheme
    // differs from the page inside it. The widget reports its own scheme on
    // load (`qadabra_widget_color_scheme`), which covers a creator's theme.
    var colorScheme = "light dark";
    var forceTheme = gate.getAttribute("data-force-theme");
    if (forceTheme === "light" || forceTheme === "dark") {
      iframeUrl += "&force_theme=" + encodeURIComponent(forceTheme);
      colorScheme = forceTheme;
    }

    console.log("[Tiqit Pass] Creating iframe with URL:", iframeUrl);

    var iframe = document.createElement("iframe");
    iframe.id = "tiqit-pass-iframe";
    iframe.src = iframeUrl;
    iframe.setAttribute("allow", "fullscreen");
    iframe.setAttribute("title", "Tiqit Pass");
    iframe.style.cssText = [
      "position: fixed",
      "inset: 0",
      "width: 100%",
      "height: 100%",
      "border: 0",
      "background: transparent",
      "z-index: 999998",
      "color-scheme: " + colorScheme
    ].join(";");

    document.body.appendChild(iframe);
    console.log("[Tiqit Pass] Iframe injected successfully");

    window.addEventListener("message", function (event) {
      if (event.origin !== baseUrl) return;
      if (!event.data || typeof event.data !== "object") return;

      var type = event.data.type;
      console.log("[Tiqit Pass] Received postMessage:", type);

      if (type === "tiqit_purchased" || type === "tiqit_already_active") {
        dismissOverlay(iframe);
        if (marker) revealGatedContent(marker);
        return;
      }

      if (type === "qadabra_widget_color_scheme") {
        var scheme = event.data.scheme;
        if (
          event.source === iframe.contentWindow &&
          ["light", "dark", "light dark"].indexOf(scheme) !== -1
        ) {
          iframe.style.colorScheme = scheme;
        }
        return;
      }

      if (type === "tiqit_pass_back_home") {
        window.location.href = homeHref;
        return;
      }

      if (type === "open_sponster_drawer") {
        window.postMessage({ type: "open_sponster_drawer" }, window.location.origin);
      }
    });
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", initTiqitPassWidget);
  } else {
    initTiqitPassWidget();
  }
})();
