(function() {
  'use strict';

  // Guard to prevent multiple initializations
  if (window.tiqitArqadeInitialized) {
    console.log('[Tiqit Arqade] Already initialized, skipping');
    return;
  }
  window.tiqitArqadeInitialized = true;

  // Guard to prevent multiple activations
  let activationInProgress = false;

  // Publisher pages (e.g. daily-local.com) must iframe Qadabra, not themselves.
  // Local demosite / tunnel hosts hit the local Phoenix app on :4001.
  // Resolve from the *page* hostname so the same embed HTML works in local
  // testing and production without swapping script/iframe URLs.
  function resolveBaseUrl() {
    const host = window.location.hostname;
    if (host === 'localhost' || host === '127.0.0.1') {
      return 'https://localhost:4001';
    }
    return 'https://qadabra.app';
  }

  // One id per host page, shared by every Qadabra widget iframe on it, so
  // a sign-in in one widget reaches the others even when the browser
  // withholds the widget session cookie.
  function pageSyncId() {
    if (window.__qadabraSyncId) return window.__qadabraSyncId;
    let id;
    if (window.crypto && typeof window.crypto.randomUUID === 'function') {
      id = window.crypto.randomUUID();
    } else {
      id = 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, function (c) {
        const r = (Math.random() * 16) | 0;
        return (c === 'x' ? r : (r & 0x3) | 0x8).toString(16);
      });
    }
    window.__qadabraSyncId = id;
    return id;
  }

  function forcedTheme() {
    const marker = document.getElementById('tiqit-paywall-hide-start');
    const theme = marker && marker.getAttribute('data-force-theme');
    return theme === 'light' || theme === 'dark' ? theme : null;
  }

  function widgetUrl(baseUrl, path) {
    const theme = forcedTheme();
    const themeParam = theme ? `&force_theme=${theme}` : '';
    return `${baseUrl}${path}?host_url=${encodeURIComponent(document.URL)}&sync_id=${encodeURIComponent(pageSyncId())}${themeParam}`;
  }

  // Browsers paint an opaque backdrop behind an iframe whose color-scheme
  // differs from the page inside it. The widget reports its own scheme on load
  // (`qadabra_widget_color_scheme`), which covers a creator's pinned theme.
  function matchColorScheme(source, scheme) {
    if (!['light', 'dark', 'light dark'].includes(scheme)) return;
    ['tiqit-arqade-purchase-iframe', 'tiqit-arqade-timer-iframe'].forEach(function (id) {
      const iframe = document.getElementById(id);
      if (iframe && iframe.contentWindow === source) iframe.style.colorScheme = scheme;
    });
  }

  // The widget reports its content height (`qadabra_widget_height`) as it loads,
  // when a dialog opens or closes, and after moving to another page. Only the
  // purchase iframe follows it: the timer iframe stays 80px to show just the bar.
  function fitHeight(source, height) {
    const iframe = document.getElementById('tiqit-arqade-purchase-iframe');
    if (!iframe || iframe.contentWindow !== source) return;
    if (typeof height !== 'number' || !Number.isFinite(height) || height <= 0) return;
    iframe.style.height = `${Math.ceil(height)}px`;
    // Embed markup reserves space for the iframe before it loads.
    if (iframe.parentNode) iframe.parentNode.style.minHeight = '0';
  }

  function initTiqitArqadeWidget() {
    console.log('[Tiqit Arqade] Initializing widget...');
    const marker = document.getElementById('tiqit-paywall-hide-start');
    if (!marker) {
      console.warn('Tiqit Arqade: Marker div #tiqit-paywall-hide-start not found');
      return;
    }
    console.log('[Tiqit Arqade] Found marker div');

    const pieceId = marker.getAttribute('data-piece-id');
    if (!pieceId) {
      console.warn('Tiqit Arqade: data-piece-id attribute not found on marker div');
      return;
    }
    console.log('[Tiqit Arqade] Piece ID:', pieceId);

    const wrapper = marker.closest('.tiqit-paywall-story-wrap');
    if (!wrapper) {
      console.warn('Tiqit Arqade: Could not find .tiqit-paywall-story-wrap wrapper');
      return;
    }

    const paywallSection = wrapper.querySelector('.tiqit-paywall-section');
    if (!paywallSection) {
      console.warn('Tiqit Arqade: Could not find .tiqit-paywall-section');
      return;
    }

    const paywallContainer = paywallSection.querySelector('.paywall-container');
    if (!paywallContainer) {
      console.warn('Tiqit Arqade: Could not find .paywall-container');
      return;
    }

    const baseUrl = resolveBaseUrl();
    const iframeUrl = widgetUrl(baseUrl, `/widgets/arqade/${encodeURIComponent(pieceId)}`);
    console.log('[Tiqit Arqade] Creating iframe with URL:', iframeUrl);

    const purchaseIframe = document.createElement('iframe');
    purchaseIframe.id = 'tiqit-arqade-purchase-iframe';
    purchaseIframe.src = iframeUrl;
    purchaseIframe.style.width = '100%';
    // Until the widget reports its height.
    purchaseIframe.style.height = '720px';
    purchaseIframe.style.border = 'none';
    purchaseIframe.style.colorScheme = forcedTheme() || 'light dark';
    purchaseIframe.setAttribute('allow', 'fullscreen');

    paywallContainer.innerHTML = '';
    paywallContainer.appendChild(purchaseIframe);
    console.log('[Tiqit Arqade] Iframe injected successfully');

    window.addEventListener('message', function(event) {
      console.log('[Tiqit Arqade] Received postMessage:', event.data);
      console.log('[Tiqit Arqade] Message origin:', event.origin, 'Expected:', baseUrl);
      
      if (event.origin !== baseUrl) {
        console.warn('[Tiqit Arqade] Origin mismatch - ignoring message');
        return;
      }

      const data = event.data;
      console.log('[Tiqit Arqade] Message data:', data);
      
      if (data.type === 'tiqit_purchased' || data.type === 'tiqit_already_active') {
        if (activationInProgress) {
          console.warn('[Tiqit Arqade] Activation already in progress, ignoring duplicate message');
          return;
        }
        console.log('[Tiqit Arqade] Triggering activation for type:', data.type);
        activationInProgress = true;
        handleTiqitActivation(data, wrapper, paywallSection, baseUrl);
      } else if (data.type === 'qadabra_widget_color_scheme') {
        matchColorScheme(event.source, data.scheme);
      } else if (data.type === 'qadabra_widget_height') {
        fitHeight(event.source, data.height);
      } else {
        console.log('[Tiqit Arqade] Ignoring message type:', data.type);
      }
    });
  }

  function handleTiqitActivation(data, wrapper, paywallSection, baseUrl) {
    console.log('[Tiqit Arqade] Activating tiqit - removing paywall and revealing content');
    console.log('[Tiqit Arqade] Paywall section to remove:', paywallSection);
    
    // Find the marker first (before removing paywall section)
    const marker = document.getElementById('tiqit-paywall-hide-start');
    
    // Remove the paywall section (gradient + paywall container + iframe)
    if (paywallSection && paywallSection.parentNode) {
      paywallSection.parentNode.removeChild(paywallSection);
      console.log('[Tiqit Arqade] Paywall section removed successfully');
    } else {
      console.warn('[Tiqit Arqade] Could not remove paywall section - element not found or no parent');
    }
    
    // Double-check: remove any remaining purchase iframes
    const remainingPurchaseIframe = document.getElementById('tiqit-arqade-purchase-iframe');
    if (remainingPurchaseIframe) {
      remainingPurchaseIframe.remove();
      console.log('[Tiqit Arqade] Removed lingering purchase iframe');
    }
    
    // Reveal all content by removing height constraint and overflow hidden
    wrapper.style.height = 'auto';
    wrapper.style.overflow = 'visible';
    wrapper.style.opacity = '1';
    wrapper.style.filter = 'none';
    
    // Ensure all content after the marker is fully visible
    let elementsRevealed = 0;
    if (marker) {
      let currentElement = marker.nextElementSibling;
      while (currentElement) {
        // Skip the script tag
        if (currentElement.tagName !== 'SCRIPT') {
          currentElement.style.display = '';  // Reset to default display
          currentElement.style.opacity = '1';
          currentElement.style.visibility = 'visible';
          currentElement.style.filter = 'none';
          currentElement.style.color = '';  // Remove any color override
          elementsRevealed++;
        }
        currentElement = currentElement.nextElementSibling;
      }
    }
    
    console.log(`[Tiqit Arqade] Content revealed (${elementsRevealed} elements), injecting timer bar`);
    
    // Create and inject the timer bar iframe
    const timerSection = document.createElement('div');
    timerSection.className = 'tiqit-timer-section';
    timerSection.style.marginTop = '2rem';
    
    const timerIframe = document.createElement('iframe');
    timerIframe.id = 'tiqit-arqade-timer-iframe';
    timerIframe.src = widgetUrl(baseUrl, `/widgets/arqade/${encodeURIComponent(data.piece_id)}`);
    timerIframe.style.width = '100%';
    timerIframe.style.height = '80px';
    timerIframe.style.border = 'none';
    timerIframe.style.colorScheme = forcedTheme() || 'light dark';
    timerIframe.setAttribute('scrolling', 'no');
    
    timerSection.appendChild(timerIframe);
    
    // Insert timer bar after the marker
    if (marker && marker.parentNode) {
      marker.parentNode.insertBefore(timerSection, marker.nextSibling);
    } else {
      // Fallback: append to wrapper
      wrapper.appendChild(timerSection);
    }
    
    console.log('[Tiqit Arqade] Timer bar injected successfully');
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', initTiqitArqadeWidget);
  } else {
    initTiqitArqadeWidget();
  }
})();
