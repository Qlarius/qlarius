// Tells the host page how tall a widget's content is, so its embed script can
// fit the iframe: {type: "qadabra_widget_height", height}.
//
// A page marks its content blocks with `data-widget-content`; their heights are
// added up. Never mark something sized from the viewport (100vh and friends):
// it follows the iframe, so the height would feed back into itself. Pages that
// scroll inside the iframe declare a fixed `data-widget-height` instead.

// Dialogs are fixed to the iframe, so they need this much room while open.
const OVERLAY_HEIGHT = 720
const OVERLAYS = '[aria-modal="true"], [data-body-scroll-lock="true"]'

function contentHeight(blocks) {
  if (blocks.length > 0) {
    const total = blocks.reduce((sum, el) => sum + el.getBoundingClientRect().height, 0)
    return Math.ceil(total)
  }
  const fixed = document.querySelector("[data-widget-height]")
  return fixed ? parseInt(fixed.dataset.widgetHeight, 10) : 0
}

function overlayOpen() {
  return [...document.querySelectorAll(OVERLAYS)].some((el) => el.getClientRects().length > 0)
}

export function reportWidgetHeight() {
  if (window.parent === window) return
  if (!document.documentElement.classList.contains("embed-document")) return

  const observed = new WeakSet()
  let lastHeight = 0
  let timer = null

  const measure = () => {
    timer = null
    if (document.querySelector("[data-widget-loading]")) return

    const blocks = [...document.querySelectorAll("[data-widget-content]")]
    blocks.forEach((el) => {
      if (observed.has(el)) return
      observed.add(el)
      resizeObserver.observe(el)
    })

    let height = contentHeight(blocks)
    if (!(height > 0)) return
    if (overlayOpen()) height = Math.max(height, OVERLAY_HEIGHT)
    if (height === lastHeight) return
    lastHeight = height
    window.parent.postMessage({ type: "qadabra_widget_height", height }, "*")
  }

  // A timer, not requestAnimationFrame: Chrome pauses frames (and resize
  // observers) in off-screen cross-origin iframes, and widgets often start
  // below the fold. A pending timer is kept, so steady DOM updates can't
  // postpone the report forever.
  const schedule = () => {
    if (timer === null) timer = setTimeout(measure, 50)
  }

  const resizeObserver = new ResizeObserver(schedule)

  // LiveView patches, dialogs opening and closing, live navigation.
  new MutationObserver(schedule).observe(document.body, {
    childList: true,
    subtree: true,
    attributes: true,
    attributeFilter: ["class", "style"]
  })

  // Captured, because image load events don't bubble.
  document.addEventListener("load", schedule, true)
  window.addEventListener("load", schedule)
  window.addEventListener("resize", schedule)
  document.fonts?.ready.then(schedule)

  measure()
}
