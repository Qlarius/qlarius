// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import topbar from "../vendor/topbar"
import {hooks as colocatedHooks} from "phoenix-colocated/qlarius"
import {computePosition, flip, shift, offset, arrow, size, autoUpdate} from "@floating-ui/dom"
import {
  ExtensionBridgeHook,
  globalExtensionLogout,
  mintTokenIntoExtension,
  startExtensionAuthBridge,
  syncExtensionWithSessionDebounced
} from "./hooks/extension_bridge"
import {
  broadcastWidgetLogout,
  clearAuthedTokens,
  installReloadGuard,
  isWidgetDocument,
  listenForParentExtensionHint,
  listenForRefusedStoredToken,
  listenForSessionTokens,
  pageSyncId,
  reconnectWidgetSocket,
  requestStorageAccess,
  setUpgradeToken,
  widgetSocketPath,
  widgetToken
} from "./widget_socket"
import { reportWidgetHeight } from "./widget_height"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
let Hooks = {}

Hooks.ExtensionBridge = ExtensionBridgeHook

// iOS standalone PWA lifecycle:
// Switching away can lead iOS to reload the page, which drops transient UI.
// That notice is only for coming back to an app still in the switcher, and
// only when this visit actually reloaded. A fresh launch from the icon must
// stay quiet. localStorage alone can't tell those apart (it survives quitting),
// so the flag is tied to this page session. sessionStorage dies with the
// process, which is also how a wiped eviction looks — indistinguishable from
// a fresh launch, so those stay quiet too.
const PWA_BG_PENDING_KEY = "qadabra:pwa_bg_pending"
const PWA_BG_AT_KEY = "qadabra:pwa_bg_at"
const PWA_BG_SESSION_KEY = "qadabra:pwa_bg_session"
const PWA_SESSION_KEY = "qadabra:pwa_session"

function safeLocalStorageGet(key) {
  try {
    return localStorage.getItem(key)
  } catch (_e) {
    return null
  }
}

function safeLocalStorageSet(key, value) {
  try {
    localStorage.setItem(key, value)
  } catch (_e) {}
}

function safeLocalStorageRemove(key) {
  try {
    localStorage.removeItem(key)
  } catch (_e) {}
}

function safeSessionStorageGet(key) {
  try {
    return sessionStorage.getItem(key)
  } catch (_e) {
    return null
  }
}

function safeSessionStorageSet(key, value) {
  try {
    sessionStorage.setItem(key, value)
  } catch (_e) {}
}

function pwaSessionId() {
  let id = safeSessionStorageGet(PWA_SESSION_KEY)
  if (!id) {
    id = `${Date.now()}-${Math.random().toString(36).slice(2)}`
    safeSessionStorageSet(PWA_SESSION_KEY, id)
  }
  return id
}

function markPwaBackgroundPending() {
  safeLocalStorageSet(PWA_BG_PENDING_KEY, "1")
  safeLocalStorageSet(PWA_BG_AT_KEY, String(Date.now()))
  safeLocalStorageSet(PWA_BG_SESSION_KEY, pwaSessionId())
}

function clearPwaBackgroundPending() {
  safeLocalStorageRemove(PWA_BG_PENDING_KEY)
  safeLocalStorageRemove(PWA_BG_AT_KEY)
  safeLocalStorageRemove(PWA_BG_SESSION_KEY)
}

function isTopLevelWindow() {
  try {
    return window.self === window.top
  } catch (_e) {
    return false
  }
}

// True only when this same visit was backgrounded and then the document
// reloaded. A leftover flag from a previous quit is cleared, not shown.
// Iframes share localStorage but not sessionStorage, so only the top window
// may read or clear the flag.
function readPwaBackgroundPending() {
  if (!isTopLevelWindow()) return null

  const pending = safeLocalStorageGet(PWA_BG_PENDING_KEY)
  if (pending !== "1") return null

  const session = safeSessionStorageGet(PWA_SESSION_KEY)
  const pendingSession = safeLocalStorageGet(PWA_BG_SESSION_KEY)
  if (!session || !pendingSession || session !== pendingSession) {
    clearPwaBackgroundPending()
    return null
  }

  const atRaw = safeLocalStorageGet(PWA_BG_AT_KEY)
  const at = atRaw ? parseInt(atRaw, 10) : NaN
  if (!Number.isFinite(at) || performance.timeOrigin <= at) return null

  return {at}
}

function installPwaBackgroundTracker(liveSocket, {isExtension}) {
  if (isExtension) return
  if (!detectIosPwa()) return

  const isTopLevel = (() => {
    try {
      return window.self === window.top
    } catch (_e) {
      return false
    }
  })()

  if (!isTopLevel) return

  // Created after the first connect, so a fresh launch can see an empty
  // sessionStorage and ignore a leftover flag. Later hides share this id.
  pwaSessionId()

  let armed = false

  const socketConnected = () => {
    if (!liveSocket) return false
    if (typeof liveSocket.isConnected === "function" && liveSocket.isConnected()) return true
    const rawSocket = typeof liveSocket.socket === "function" ? liveSocket.socket() : liveSocket.socket
    return !!(rawSocket && typeof rawSocket.isConnected === "function" && rawSocket.isConnected())
  }

  // Armed once this visit has actually been on screen. A hide before that
  // is the load itself, not the user switching away.
  const arm = () => {
    if (document.visibilityState === "visible") armed = true
  }

  // Coming back to a page that never reloaded: nothing to warn about.
  const clearIfConnected = () => {
    if (document.visibilityState !== "visible") return
    if (!socketConnected()) return
    const atRaw = safeLocalStorageGet(PWA_BG_AT_KEY)
    const at = atRaw ? parseInt(atRaw, 10) : NaN
    if (Number.isFinite(at) && performance.timeOrigin <= at) clearPwaBackgroundPending()
  }

  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") {
      if (armed) markPwaBackgroundPending()
    } else {
      clearIfConnected()
      arm()
    }
  })

  // Defensive: some WebKit paths fire pageshow without a visibilitychange transition.
  window.addEventListener("pageshow", () => {
    clearIfConnected()
    arm()
  })

  const rawSocket = typeof liveSocket.socket === "function" ? liveSocket.socket() : liveSocket.socket
  if (rawSocket && typeof rawSocket.onOpen === "function") {
    rawSocket.onOpen(() => {
      arm()
      clearIfConnected()
    })
  }
  arm()
}

Hooks.PwaLifecycle = {
  mounted() {
    this.handleEvent("pwa_clear_bg_pending", () => clearPwaBackgroundPending())
  }
}

// LiveView `push_event("qadabra:reconnect-socket")` (SessionSyncHooks) and
// AuthFinalize both land here — remount with the current session cookie.
function reconnectLiveSocket() {
  if (window.__qlariusLogoutNavigation) return

  const socket = window.liveSocket
  if (!socket) {
    window.location.reload()
    return
  }

  // Widget iframes never fall back to a timed reload: a slow reconnect
  // must leave the current state on screen instead of starting a loop.
  if (isWidgetDocument()) {
    reconnectWidgetSocket(socket, {onOpen: () => syncExtensionWithSessionDebounced()})
    return
  }

  const timeout = setTimeout(() => window.location.reload(), 5000)
  const rawSocket = typeof socket.socket === "function" ? socket.socket() : socket.socket
  if (rawSocket && typeof rawSocket.onOpen === "function") {
    rawSocket.onOpen(() => {
      clearTimeout(timeout)
      // After SessionSync / AuthFinalize remount, keep the extension vault
      // aligned with the new Phoenix session (mint or exchange).
      syncExtensionWithSessionDebounced()
    })
  }
  socket.disconnect()
  socket.connect()
}

// SessionSync PubSub can notify siblings before the authing/logout fetch's
// Set-Cookie hits the shared jar. Brief delay so remount sees the new session.
const SESSION_SYNC_RECONNECT_DELAY_MS = 200
let sessionSyncReconnectTimer = null

// Signup welcome sets the cookie, then must stay on screen until the visitor
// picks a next step. Session sync would otherwise remount /connect and bounce
// a now-authenticated visitor to /home. Other tabs still reconnect.
function holdAuthReconnect() {
  window.__qlariusDeferAuthReconnect = true
  if (sessionSyncReconnectTimer) {
    clearTimeout(sessionSyncReconnectTimer)
    sessionSyncReconnectTimer = null
  }
}

function releaseAuthReconnect() {
  window.__qlariusDeferAuthReconnect = false
}

function scheduleSessionSyncReconnect() {
  if (window.__qlariusDeferAuthReconnect) return
  if (sessionSyncReconnectTimer) clearTimeout(sessionSyncReconnectTimer)
  sessionSyncReconnectTimer = setTimeout(() => {
    sessionSyncReconnectTimer = null
    if (window.__qlariusDeferAuthReconnect) return
    reconnectLiveSocket()
  }, SESSION_SYNC_RECONNECT_DELAY_MS)
}

// iOS Audio Priming - unlock audio playback on first user interaction
// iOS Safari requires audio to be triggered by user gesture before programmatic playback works
// This global listener ensures audio is unlocked regardless of where user first interacts
function primeAudioForIOS() {
  if (window.walletAudioUnlocked) return
  
  // Create the shared audio object if it doesn't exist
  if (!window.walletCoinSound) {
    window.walletCoinSound = new Audio('/sounds/coin-clink.wav')
    window.walletCoinSound.volume = 0.5
  }
  
  const sound = window.walletCoinSound
  const originalVolume = sound.volume
  sound.volume = 0
  sound.currentTime = 0
  sound.play().then(() => {
    sound.pause()
    sound.currentTime = 0
    sound.volume = originalVolume
    window.walletAudioUnlocked = true
  }).catch(() => {
    sound.volume = originalVolume
  })
}

// Prime audio on first click or touch anywhere on the page
document.addEventListener('click', primeAudioForIOS, { once: true })
document.addEventListener('touchstart', primeAudioForIOS, { once: true })

// Qai chat: keep the message list pinned to the bottom while streaming,
// unless the user has scrolled up to read something. Sending re-pins it, and
// so does the list shrinking (keyboard up, composer growing) while pinned.
Hooks.QaiScroll = {
  mounted() {
    this._pinned = true
    this._onScroll = () => {
      const nearBottom =
        this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight < 80
      this._pinned = nearBottom
    }
    this._onPin = () => {
      this._pinned = true
      this._scrollToBottom()
    }
    this.el.addEventListener("scroll", this._onScroll, { passive: true })
    window.addEventListener("qai:pin", this._onPin)
    this._resize = new ResizeObserver(() => {
      if (this._pinned) this._scrollToBottom()
    })
    this._resize.observe(this.el)
    this._scrollToBottom()
  },
  updated() {
    if (this._pinned) this._scrollToBottom()
  },
  destroyed() {
    this.el.removeEventListener("scroll", this._onScroll)
    window.removeEventListener("qai:pin", this._onPin)
    this._resize.disconnect()
  },
  _scrollToBottom() {
    this.el.scrollTop = this.el.scrollHeight
  }
}

// Qai composer: the field grows with its text; Return sends (phone keyboards
// included, labelled by enterkeyhint="send") and Shift+Return adds a new line.
// The field is phx-update="ignore", so it keeps focus and its draft across
// renders, and is cleared only when the server takes the message.
Hooks.QaiComposer = {
  mounted() {
    this._input = this.el.querySelector("textarea")
    this._fit = () => {
      this._input.style.height = "auto"
      this._input.style.height = `${this._input.scrollHeight}px`
    }
    this._onKeydown = (e) => {
      if (e.key !== "Enter" || e.shiftKey || e.isComposing) return
      e.preventDefault()
      if (this.el.dataset.streaming !== "true") this.el.requestSubmit()
    }
    // A tap anywhere on the capsule (send, Stop, its padding) keeps focus in
    // the field, so a phone keyboard doesn't drop between messages.
    this._onMousedown = (e) => {
      if (e.target === this._input) return
      e.preventDefault()
      this._input.focus()
    }
    this._onSubmit = () => window.dispatchEvent(new CustomEvent("qai:pin"))

    this._input.addEventListener("input", this._fit)
    this._input.addEventListener("keydown", this._onKeydown)
    this.el.addEventListener("mousedown", this._onMousedown)
    this.el.addEventListener("submit", this._onSubmit)
    this.handleEvent("qai:composer_reset", () => {
      this._input.value = ""
      this._fit()
    })
  },
  destroyed() {
    this._input.removeEventListener("input", this._fit)
    this._input.removeEventListener("keydown", this._onKeydown)
    this.el.removeEventListener("mousedown", this._onMousedown)
    this.el.removeEventListener("submit", this._onSubmit)
  }
}

// Qai on phones: the on-screen keyboard shrinks the visual viewport but not the
// layout viewport (iOS, and Android Chrome by default), so the 100vh shell
// would leave the composer under the keyboard. While it's up, publish the
// visible area for the html.qai-keyboard-open rules in app.css, which pin the
// shell to it and drop the tab bar. Pinch zoom also shrinks the visual
// viewport, so only an unzoomed shrink counts.
Hooks.QaiKeyboard = {
  mounted() {
    this._vv = window.visualViewport
    if (!this._vv) return

    this._root = document.documentElement
    this._frame = null
    this._sync = () => {
      if (this._frame) return
      this._frame = requestAnimationFrame(() => {
        this._frame = null
        this._apply()
      })
    }
    this._vv.addEventListener("resize", this._sync)
    this._vv.addEventListener("scroll", this._sync)
    this._apply()
  },
  destroyed() {
    if (!this._vv) return
    this._vv.removeEventListener("resize", this._sync)
    this._vv.removeEventListener("scroll", this._sync)
    if (this._frame) cancelAnimationFrame(this._frame)
    this._reset()
  },
  _apply() {
    const vv = this._vv
    const unzoomed = Math.abs(vv.scale - 1) < 0.01
    const open = unzoomed && this._root.clientHeight - vv.height > 120

    if (!open) return this._reset()

    this._root.classList.add("qai-keyboard-open")
    this._root.style.setProperty("--qai-vv-height", `${Math.round(vv.height)}px`)
    this._root.style.setProperty("--qai-vv-top", `${Math.round(vv.offsetTop)}px`)
  },
  _reset() {
    this._root.classList.remove("qai-keyboard-open")
    this._root.style.removeProperty("--qai-vv-height")
    this._root.style.removeProperty("--qai-vv-top")
  }
}

// Phones: the on-screen keyboard shrinks the visual viewport but not the layout
// one, so a fixed control at the bottom (the floating search) ends up behind
// it. While it's up, pin the shell to the visible area via the html.keyboard-open
// rules. Pinch zoom also shrinks the visual viewport, so only an unzoomed
// shrink counts. The shell stays at top: 0; writing --vv-top on every frame
// (and the browser's pan) is what jittered the page.
//
// Publish the height only once it has settled: the same height on two frames
// in a row, or ~100ms after the last resize. Open at 150px covered, close
// below 80px, so a frame in between can't flip the class. When the layout
// viewport already resized with the keyboard (interactive-widget=resizes-content,
// visualViewport.height matching innerHeight), skip the pin; the browser did it.
//
// Focusing the search field also makes the browser scroll the page so the
// input (fixed at the bottom) is "visible", which shoves the first results
// above the screen. Put the page back at the top once on focus and once more
// at 300ms, and only if it isn't already there.
Hooks.KeyboardLift = {
  mounted() {
    this._vv = window.visualViewport
    this._root = document.documentElement
    this._frame = null
    this._settleTimer = null
    this._pendingHeight = null
    this._open = false
    this._userScrolling = false
    this._correcting = false
    this._pinUntil = 0
    this._pinTimers = []
    this._onResize = () => {
      if (this._settleTimer) clearTimeout(this._settleTimer)
      this._settleTimer = setTimeout(() => this._commit(), 100)
      if (this._frame) return
      this._frame = requestAnimationFrame(() => {
        this._frame = null
        if (!this._vv) return
        const height = Math.round(this._vv.height)
        if (height === this._pendingHeight) this._commit()
        this._pendingHeight = height
      })
    }
    if (this._vv) this._vv.addEventListener("resize", this._onResize)
    this._onFocusIn = (event) => {
      if (!this._isSearchField(event.target)) return
      this._userScrolling = false
      this._pinTop()
    }
    this._onTouchStart = (event) => {
      if (this.el.contains(event.target)) return
      this._userScrolling = true
      this._pinUntil = 0
    }
    this._onScroll = () => {
      this._keepResultsAtTop()
    }
    this.el.addEventListener("focusin", this._onFocusIn)
    document.addEventListener("touchstart", this._onTouchStart, { passive: true })
    document.addEventListener("scroll", this._onScroll, true)
    this._commit()
  },
  destroyed() {
    if (this._vv) this._vv.removeEventListener("resize", this._onResize)
    this.el.removeEventListener("focusin", this._onFocusIn)
    document.removeEventListener("touchstart", this._onTouchStart)
    document.removeEventListener("scroll", this._onScroll, true)
    if (this._frame) cancelAnimationFrame(this._frame)
    if (this._settleTimer) clearTimeout(this._settleTimer)
    this._clearPinTimers()
    this._reset()
  },
  _isSearchField(target) {
    return target && target.matches && target.matches("input, textarea")
  },
  _searchFocused() {
    const active = document.activeElement
    return this._isSearchField(active) && this.el.contains(active)
  },
  _pinTop() {
    this._pinUntil = Date.now() + 350
    this._scrollPageToTop()
    this._clearPinTimers()
    this._pinTimers = [setTimeout(() => this._keepResultsAtTop(), 300)]
  },
  _clearPinTimers() {
    this._pinTimers.forEach((id) => clearTimeout(id))
    this._pinTimers = []
  },
  _keepResultsAtTop() {
    if (this._correcting || this._userScrolling || !this._searchFocused()) return
    if (Date.now() >= this._pinUntil) return
    this._scrollPageToTop()
  },
  // Android with interactive-widget=resizes-content shrinks the layout viewport
  // together with the visual one. Pinning on top of that fights the browser.
  _layoutResized() {
    return this._vv && Math.abs(this._vv.height - window.innerHeight) < 1
  },
  _scrollPageToTop() {
    if (this._layoutResized()) return
    this._correcting = true
    document.querySelectorAll(".mobile-shell .panel-scroll").forEach((el) => {
      if (el.scrollTop !== 0) el.scrollTop = 0
    })
    if (window.scrollY !== 0) window.scrollTo(0, 0)
    this._correcting = false
  },
  _commit() {
    if (this._settleTimer) {
      clearTimeout(this._settleTimer)
      this._settleTimer = null
    }
    if (!this._vv) return

    const vv = this._vv
    const unzoomed = Math.abs(vv.scale - 1) < 0.01
    const covered = this._root.clientHeight - vv.height
    const openAt = this._open ? 80 : 150
    const shouldOpen = unzoomed && !this._layoutResized() && covered >= openAt

    if (!shouldOpen) {
      this._open = false
      this._height = null
      return this._reset()
    }

    this._open = true
    this._root.classList.add("keyboard-open")
    const height = `${Math.round(vv.height)}px`
    if (this._height !== height) {
      this._height = height
      this._root.style.setProperty("--vv-height", height)
    }
  },
  _reset() {
    this._root.classList.remove("keyboard-open")
    this._root.style.removeProperty("--vv-height")
    this._root.style.removeProperty("--vv-top")
  }
}

Hooks.CopyToClipboard = {
  mounted() {
    this._confirmationTimeout = null
    this._copiedLabelTimeout = null
    this._originalLabel = null
    this._handleClick = () => this._copy()
    this.el.addEventListener("click", this._handleClick)
    this._cacheCopyLabel()
  },
  updated() {
    if (!this._copiedLabelTimeout) {
      this._cacheCopyLabel()
    }
  },
  destroyed() {
    this.el.removeEventListener("click", this._handleClick)
    this._clearTimers()
  },
  _cacheCopyLabel() {
    const labelEl = this.el.querySelector("[data-copy-label]")
    if (labelEl) {
      this._originalLabel = labelEl.textContent
    }
  },
  _clearTimers() {
    if (this._confirmationTimeout) {
      clearTimeout(this._confirmationTimeout)
      this._confirmationTimeout = null
    }
    if (this._copiedLabelTimeout) {
      clearTimeout(this._copiedLabelTimeout)
      this._copiedLabelTimeout = null
    }
  },
  async _copy() {
    const targetId = this.el.dataset.target
    const targetEl = document.getElementById(targetId)

    if (!targetEl) return

    const text = targetEl.value ?? targetEl.textContent ?? ""
    let successful = false

    try {
      if (navigator.clipboard?.writeText) {
        await navigator.clipboard.writeText(text)
        successful = true
      } else {
        targetEl.select?.()
        targetEl.setSelectionRange?.(0, text.length)
        successful = document.execCommand("copy")
      }
    } catch (err) {
      try {
        targetEl.select?.()
        targetEl.setSelectionRange?.(0, text.length)
        successful = document.execCommand("copy")
      } catch (fallbackErr) {
        console.error("Failed to copy:", fallbackErr)
      }
    }

    if (successful) {
      this._showConfirmation()
      this.pushEvent("copy_success", {})
    }
  },
  _showConfirmation() {
    const confirmationId = this.el.dataset.confirmation

    if (confirmationId) {
      const confirmationEl = document.getElementById(confirmationId)

      if (confirmationEl) {
        confirmationEl.classList.remove("hidden")

        if (this._confirmationTimeout) clearTimeout(this._confirmationTimeout)

        this._confirmationTimeout = setTimeout(() => {
          confirmationEl.classList.add("hidden")
          this._confirmationTimeout = null
        }, 2500)
      }
    }

    const labelEl = this.el.querySelector("[data-copy-label]")

    if (labelEl && this._originalLabel) {
      labelEl.textContent = this.el.dataset.copiedLabel || "Copied!"

      if (this._copiedLabelTimeout) clearTimeout(this._copiedLabelTimeout)

      this._copiedLabelTimeout = setTimeout(() => {
        labelEl.textContent = this._originalLabel
        this._copiedLabelTimeout = null
      }, 2500)
    }
  }
}

// Flash pill (core_components flash/1): it drops in through CSS; after the
// display time, or when tapped, it rises back out (`.is-leaving`) and then
// clears the flash on the server. `data-auto-hide="false"` (the connection
// notices) skips both; those hide with their own phx-click.
Hooks.FlashAutoHide = {
  mounted() {
    if (this.el.dataset.autoHide === "false") return

    this.duration = parseInt(this.el.dataset.duration || "4000", 10)
    this.leave = () => {
      if (this.leaving) return
      this.leaving = true
      clearTimeout(this.timeout)

      const clear = () => {
        if (this.cleared) return
        this.cleared = true
        clearTimeout(this.fallback)
        this.pushEvent("lv:clear-flash", { key: this.el.dataset.kind })
      }

      if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return clear()
      this.el.classList.add("is-leaving")
      this.el.addEventListener("animationend", clear, { once: true })
      this.fallback = setTimeout(clear, 600)
    }

    this.el.addEventListener("click", this.leave)
    this.timeout = setTimeout(this.leave, this.duration)
  },
  // A new message of the same kind while one is showing: give it the full time
  updated() {
    if (!this.leave || this.leaving) return
    clearTimeout(this.timeout)
    this.timeout = setTimeout(this.leave, this.duration)
  },
  destroyed() {
    clearTimeout(this.timeout)
    clearTimeout(this.fallback)
    if (this.leave) this.el.removeEventListener("click", this.leave)
  }
}

// Ref-counted `overflow-hidden` on `document.body` so overlapping overlays
// (e.g. AuthSheet + nested widget modal) don't unlock early. Matches
// `JS.add_class("overflow-hidden", to: "body")` used by `<.modal>`.
Hooks.BodyScrollLock = {
  mounted() {
    this._applied = false
    this._sync()
  },
  updated() {
    this._sync()
  },
  destroyed() {
    this._set(false)
  },
  _wantLock() {
    return this.el.dataset.bodyScrollLock === "true"
  },
  _sync() {
    this._set(this._wantLock())
  },
  _set(want) {
    if (want === this._applied) return
    if (want) {
      window.__qlariusBodyScrollLock =
        (typeof window.__qlariusBodyScrollLock === "number" ? window.__qlariusBodyScrollLock : 0) + 1
      this._applied = true
      if (window.__qlariusBodyScrollLock === 1) {
        document.body.classList.add("overflow-hidden")
      }
    } else if (this._applied) {
      window.__qlariusBodyScrollLock = Math.max(
        0,
        (typeof window.__qlariusBodyScrollLock === "number" ? window.__qlariusBodyScrollLock : 1) - 1
      )
      this._applied = false
      if (window.__qlariusBodyScrollLock === 0) {
        document.body.classList.remove("overflow-hidden")
      }
    }
  }
}

Hooks.PWAInstall = {
  deferredPrompt: null,

  mounted() {
    this.setupInstallPrompt()
    
    setTimeout(() => {
      this.detectPWAState()
      this.setupInstallButton()
    }, 100)
  },

  detectPWAState() {
    const isIOS = /iPad|iPhone|iPod/.test(navigator.userAgent) && !window.MSStream
    const isAndroid = /Android/.test(navigator.userAgent)
    const isPWA = window.matchMedia('(display-mode: standalone)').matches || 
                  window.navigator.standalone === true

    this.pushEvent("check_pwa_state", {
      is_ios: isIOS,
      is_android: isAndroid,
      is_pwa: isPWA
    })

    if (isPWA) {
      this.pushEvent("pwa_installed", {})
    }
  },

  setupInstallPrompt() {
    window.addEventListener('beforeinstallprompt', (e) => {
      e.preventDefault()
      this.deferredPrompt = e
      console.log('PWA install prompt available')
    })

    window.addEventListener('appinstalled', () => {
      console.log('PWA installed')
      this.deferredPrompt = null
      this.pushEvent("pwa_installed", {})
    })
  },

  setupInstallButton() {
    const self = this
    
    document.addEventListener('click', function(e) {
      const button = e.target.closest('#trigger-android-install') || 
                     e.target.closest('#android-install-button')
      
      if (button && self.deferredPrompt) {
        e.preventDefault()
        self.deferredPrompt.prompt()
        
        self.deferredPrompt.userChoice.then((choiceResult) => {
          if (choiceResult.outcome === 'accepted') {
            console.log('User accepted the install prompt')
            self.pushEvent("pwa_installed", {})
          } else {
            console.log('User dismissed the install prompt')
          }
          self.deferredPrompt = null
        })
      }
    })
  },

  updated() {
    this.setupInstallButton()
  }
}

function detectIosPwa() {
  const isIOS = /iPad|iPhone|iPod/.test(navigator.userAgent) && !window.MSStream
  const isPWA = window.matchMedia('(display-mode: standalone)').matches ||
                window.navigator.standalone === true
  return isIOS && isPWA
}

function syncIosPwaLetterbox() {
  if (!detectIosPwa()) {
    document.documentElement.classList.remove('ios-pwa-letterbox')
    return
  }
  const probe = document.createElement('div')
  probe.style.cssText = 'position:fixed;top:0;left:0;visibility:hidden;pointer-events:none;padding-top:env(safe-area-inset-top,0px)'
  document.documentElement.appendChild(probe)
  const inset = parseFloat(window.getComputedStyle(probe).paddingTop) || 0
  probe.remove()
  const covered = window.screen.height - window.innerHeight
  document.documentElement.classList.toggle('ios-pwa-letterbox', inset === 0 && covered >= 20)
}

function applyIosPwaLayoutFix() {
  if (!detectIosPwa()) return
  document.documentElement.classList.add('ios-pwa')
  syncIosPwaLetterbox()
}

Hooks.PWADetect = {
  mounted() {
    applyIosPwaLayoutFix()

    setTimeout(() => {
      const isIOS = /iPad|iPhone|iPod/.test(navigator.userAgent) && !window.MSStream
      const isAndroid = /Android/.test(navigator.userAgent)
      const isPWA = window.matchMedia('(display-mode: standalone)').matches ||
                    window.navigator.standalone === true
      const inIframe = window.self !== window.top

      let deviceType = 'mobile_phone'
      if (isIOS) {
        deviceType = 'ios_phone'
      } else if (isAndroid) {
        deviceType = 'android_phone'
      } else if (!isIOS && !isAndroid) {
        deviceType = 'desktop'
      }

      const isMobile = isIOS || isAndroid

      console.log('[PWA Detection]', {
        isPWA,
        isIOS,
        isAndroid,
        deviceType,
        matchMedia: window.matchMedia('(display-mode: standalone)').matches,
        standalone: window.navigator.standalone,
        safeAreaTop: getComputedStyle(document.documentElement).getPropertyValue('env(safe-area-inset-top)'),
        safeAreaBottom: getComputedStyle(document.documentElement).getPropertyValue('env(safe-area-inset-bottom)')
      })

      // Store PWA status in cookie for server-side access on first render
      // This prevents layout flash by allowing server to read PWA status before mount
      try {
        document.cookie = `is_pwa=${isPWA}; path=/; max-age=31536000; SameSite=Lax`
        console.log('[PWA Detection] Stored in cookie:', { isPWA, deviceType })
      } catch (e) {
        console.warn('[PWA Detection] Could not store in cookie:', e)
      }

      this.pushEvent("pwa_detected", {
        is_pwa: isPWA,
        in_iframe: inIframe,
        is_mobile: isMobile,
        device_type: deviceType
      })
    }, 100)
  },

  applySafeAreaFix() {
    document.documentElement.style.setProperty('--safe-area-inset-bottom-js', '0px')
  },

  applyViewportFix() {
    const setViewportHeight = () => {
      const vh = window.innerHeight
      document.documentElement.style.setProperty('--app-height', `${vh}px`)
      console.log('[Viewport Fix] Set --app-height to', vh)
    }

    setViewportHeight()
    window.addEventListener('resize', setViewportHeight)
    setTimeout(setViewportHeight, 100)
    setTimeout(setViewportHeight, 500)
  }
}

// Persist "continue in browser" on /hi for 7 days, then /hi offers install again.
const MOBILE_BROWSER_OK_COOKIE = 'mobile_browser_ok=true; path=/; max-age=604800; SameSite=Lax'

if (!window.__qlariusMobileBrowserOkListener) {
  window.__qlariusMobileBrowserOkListener = true
  window.addEventListener('qlarius:store-mobile-browser-ok', () => {
    document.cookie = MOBILE_BROWSER_OK_COOKIE
  })
}

// Install sheet's Install pill scrolls to the steps without a URL hash, so
// iOS Add to Home Screen saves a clean URL.
if (!window.__qlariusScrollIntoViewListener) {
  window.__qlariusScrollIntoViewListener = true
  window.addEventListener('qlarius:scroll-into-view', (e) => {
    e.target.scrollIntoView({ behavior: 'smooth', block: 'start' })
  })
}

// Canonical referral storage key. Legacy `qlarius_referral_code` is
// read once and migrated; all writes use `qadabra_referral_code`.
const REFERRAL_STORAGE_KEY = "qadabra_referral_code"
const REFERRAL_STORAGE_KEY_LEGACY = "qlarius_referral_code"
const REFERRAL_ENDPOINT = "/_shared/referral-code"

function referralCookieMap() {
  return document.cookie.split(";").reduce((acc, cookie) => {
    const [key, ...rest] = cookie.trim().split("=")
    if (key && rest.length) acc[key] = decodeURIComponent(rest.join("="))
    return acc
  }, {})
}

function storeReferralCode(code) {
  if (!code || typeof code !== "string") return
  const trimmed = code.trim()
  if (!trimmed) return

  const expires = new Date(Date.now() + 30 * 24 * 60 * 60 * 1000).toUTCString()
  document.cookie = `${REFERRAL_STORAGE_KEY}=${encodeURIComponent(trimmed)}; expires=${expires}; path=/; SameSite=Lax`
  try {
    localStorage.setItem(REFERRAL_STORAGE_KEY, trimmed)
  } catch (_e) {}

  // Drop deprecated storage so registration never reads the old key.
  try {
    localStorage.removeItem(REFERRAL_STORAGE_KEY_LEGACY)
  } catch (_e) {}
  document.cookie = `${REFERRAL_STORAGE_KEY_LEGACY}=; max-age=0; path=/`

  if ("serviceWorker" in navigator) {
    navigator.serviceWorker.ready
      .then(() =>
        fetch(REFERRAL_ENDPOINT, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ referral_code: trimmed })
        })
      )
      .catch(() => {})
  }
}

function getStoredReferralCode() {
  try {
    const lsCode = localStorage.getItem(REFERRAL_STORAGE_KEY)
    if (lsCode) return lsCode
  } catch (_e) {}

  const cookies = referralCookieMap()
  if (cookies[REFERRAL_STORAGE_KEY]) return cookies[REFERRAL_STORAGE_KEY]

  // One-time migrate from deprecated key (pre-rename clients).
  let legacy = null
  try {
    legacy = localStorage.getItem(REFERRAL_STORAGE_KEY_LEGACY)
  } catch (_e) {}
  if (!legacy) legacy = cookies[REFERRAL_STORAGE_KEY_LEGACY] || null
  if (legacy) {
    storeReferralCode(legacy)
    return legacy
  }

  return null
}

window.addEventListener("phx:store-referral-code", (e) => {
  const code = e.detail && e.detail.code
  if (code) storeReferralCode(code)
})

// HiPagePWADetect - extends PWADetect to also capture referral code from URL
Hooks.HiPagePWADetect = {
  mounted() {
    // Capture referral code from URL and store everywhere
    const urlParams = new URLSearchParams(window.location.search)
    const refCodeFromUrl = urlParams.get('ref') || urlParams.get('invite')
    
    if (refCodeFromUrl) {
      storeReferralCode(refCodeFromUrl)
      console.log('🎯 Referral code captured:', refCodeFromUrl)
    }
    
    // Get referral code (from URL or localStorage)
    let refCode = refCodeFromUrl || getStoredReferralCode()
    
    // If we have a code, push to LiveView
    if (refCode) {
      this.pushReferralToLiveView(refCode)
    } else {
      // Try to get from Cache Storage (for iOS PWA case)
      this.tryLoadFromCacheStorage()
    }
    
    // Also listen for the event from root script's Cache Storage load
    window.addEventListener('referral-code-loaded', (e) => {
      if (e.detail && !this.referralPushed) {
        console.log('🎯 Got referral from Cache Storage event:', e.detail)
        this.pushReferralToLiveView(e.detail)
      }
    }, { once: true })
    
    // Run PWA detection
    Hooks.PWADetect.mounted.call(this)
  },
  
  referralPushed: false,
  
  pushReferralToLiveView(code) {
    if (this.referralPushed) return
    this.referralPushed = true
    setTimeout(() => {
      console.log('🎯 Pushing referral code to LiveView:', code)
      this.pushEvent("referral_code_from_storage", { code: code })
    }, 100)
  },
  
  tryLoadFromCacheStorage() {
    if ('serviceWorker' in navigator) {
      navigator.serviceWorker.ready.then(() => {
        fetch(REFERRAL_ENDPOINT).then(r => r.json()).then(data => {
          if (data.referral_code && !this.referralPushed) {
            console.log('🎯 Loaded referral from Cache Storage:', data.referral_code)
            storeReferralCode(data.referral_code)
            this.pushReferralToLiveView(data.referral_code)
          }
        }).catch(() => {})
      })
    }
  },
  
  getStoredReferralCode,
  
  applySafeAreaFix: Hooks.PWADetect.applySafeAreaFix,
  applyViewportFix: Hooks.PWADetect.applyViewportFix
}

Hooks.HiPageSplash = {
  mounted() {
    setTimeout(() => {
      this.pushEvent("splash_complete", {})
    }, 2000)
  }
}

Hooks.CarouselIndicators = {
  mounted() {
    this.bindCarouselIndicators()
  },

  updated() {
    // LiveView re-renders (e.g. manifesto dismiss) reset indicator classes from the template
    this.bindCarouselIndicators()
  },

  destroyed() {
    this.teardownCarouselIndicators?.()
  },

  bindCarouselIndicators() {
    this.teardownCarouselIndicators?.()

    const carousel = this.el.querySelector('.carousel')
    const indicators = this.el.querySelectorAll('.carousel-indicator')

    if (!carousel || indicators.length === 0) return

    // Matches Strong Start / hi carousels (`space-x-4` = 1rem).
    // Include the trailing-gap correction so N cards that visually fit
    // (N*width + (N-1)*gap) count as N per page, not N-1.
    const GAP = 16

    const calculatePagination = () => {
      const carouselWidth = carousel.offsetWidth
      const firstCard = carousel.querySelector('.carousel-item')
      if (!firstCard) return { pages: 1, cardsPerPage: 1 }

      const cardWidth = firstCard.offsetWidth
      const cardsPerPage = Math.max(
        1,
        Math.floor((carouselWidth + GAP) / (cardWidth + GAP))
      )
      const totalCards = carousel.querySelectorAll('.carousel-item').length
      const pages = Math.ceil(totalCards / cardsPerPage)

      return { pages, cardsPerPage, cardWidth, gap: GAP, totalCards }
    }

    const updateIndicators = () => {
      const { pages } = calculatePagination()
      const scrollLeft = carousel.scrollLeft
      const maxScroll = carousel.scrollWidth - carousel.offsetWidth

      // Calculate current page based on scroll position
      let currentPage = 0
      if (maxScroll > 0) {
        const scrollProgress = scrollLeft / maxScroll
        currentPage = Math.min(pages - 1, Math.floor(scrollProgress * pages))
      }

      // Hide entire indicator container if only one page
      const indicatorContainer = indicators[0]?.parentElement
      if (indicatorContainer) {
        if (pages <= 1) {
          indicatorContainer.style.display = 'none'
        } else {
          indicatorContainer.style.display = 'flex'
        }
      }

      // Show/hide individual indicators based on number of pages
      indicators.forEach((indicator, index) => {
        if (index < pages) {
          indicator.style.display = 'block'

          if (index === currentPage) {
            indicator.classList.remove('bg-base-content/30', 'w-3')
            indicator.classList.add('bg-primary', 'w-6')
          } else {
            indicator.classList.remove('bg-primary', 'w-6')
            indicator.classList.add('bg-base-content/30', 'w-3')
          }
        } else {
          indicator.style.display = 'none'
        }
      })
    }

    const scheduleUpdate = () => {
      requestAnimationFrame(() => {
        updateIndicators()
        requestAnimationFrame(updateIndicators)
      })
    }

    // Anchor href="#stepN" would also scroll the page vertically to the
    // target id. Intercept clicks and only move the carousel horizontally.
    const onIndicatorClick = (e) => {
      const indicator = e.target.closest?.('.carousel-indicator')
      if (!indicator || !this.el.contains(indicator)) return

      e.preventDefault()

      const { cardsPerPage } = calculatePagination()
      const pageIndex = Array.prototype.indexOf.call(indicators, indicator)
      if (pageIndex < 0) return

      const cards = carousel.querySelectorAll('.carousel-item')
      const targetCard = cards[pageIndex * cardsPerPage] || cards[pageIndex]
      if (!targetCard) return

      const carouselRect = carousel.getBoundingClientRect()
      const cardRect = targetCard.getBoundingClientRect()
      const left = carousel.scrollLeft + (cardRect.left - carouselRect.left)

      carousel.scrollTo({ left, behavior: 'smooth' })
    }

    this.el.addEventListener('click', onIndicatorClick)
    carousel.addEventListener('scroll', updateIndicators)

    let resizeTimeout
    const onResize = () => {
      clearTimeout(resizeTimeout)
      resizeTimeout = setTimeout(scheduleUpdate, 100)
    }
    window.addEventListener('resize', onResize)

    const resizeObserver = new ResizeObserver(() => scheduleUpdate())
    resizeObserver.observe(carousel)

    scheduleUpdate()
    setTimeout(scheduleUpdate, 100)

    this.teardownCarouselIndicators = () => {
      this.el.removeEventListener('click', onIndicatorClick)
      carousel.removeEventListener('scroll', updateIndicators)
      window.removeEventListener('resize', onResize)
      resizeObserver.disconnect()
      clearTimeout(resizeTimeout)
    }

    this.updateIndicators = updateIndicators
  }
}

// The server opens the section holding the active link. This restores sections
// the user toggled by hand plus scroll. It runs on DOMContentLoaded to cover
// controller pages and the pre-connect render; the nav is phx-update="ignore"
// so the LiveView join patch cannot reset the checkboxes afterwards.
const ADMIN_SIDEBAR_SCROLL_KEY = 'admin_sidebar_scroll'

const initAdminSidebar = (nav) => {
  if (!nav || nav.dataset.sidebarReady) return
  nav.dataset.sidebarReady = 'true'

  nav.querySelectorAll('.collapse > input[type=checkbox]').forEach((checkbox) => {
    const key = `admin_sidebar_${checkbox.id}`
    const holdsActiveLink = checkbox.closest('[data-contains-active]')
    const saved = localStorage.getItem(key)

    if (!holdsActiveLink && saved !== null) checkbox.checked = saved === 'true'
    checkbox.addEventListener('change', () => localStorage.setItem(key, checkbox.checked))
  })

  const scroller = nav.parentElement
  const savedScroll = parseInt(localStorage.getItem(ADMIN_SIDEBAR_SCROLL_KEY), 10)
  if (!Number.isNaN(savedScroll)) scroller.scrollTop = savedScroll

  const active = nav.querySelector('a[aria-current="page"]')
  if (active) {
    const box = scroller.getBoundingClientRect()
    const item = active.getBoundingClientRect()
    if (item.top < box.top || item.bottom > box.bottom) {
      scroller.scrollTop += item.top - box.top - (box.height - item.height) / 2
    }
  }

  let scrollTimeout = null
  scroller.addEventListener(
    'scroll',
    () => {
      clearTimeout(scrollTimeout)
      scrollTimeout = setTimeout(
        () => localStorage.setItem(ADMIN_SIDEBAR_SCROLL_KEY, scroller.scrollTop),
        150
      )
    },
    { passive: true }
  )
}

document.addEventListener('DOMContentLoaded', () =>
  initAdminSidebar(document.getElementById('admin-sidebar-nav'))
)

Hooks.AdminSidebar = {
  mounted() {
    initAdminSidebar(this.el)
  }
}





// A damped spring from 1 to 0, sampled as keyframes. It overshoots once by about
// 6%, then settles.
const GUIDED_SPRING = Array.from({length: 31}, (_, i) => {
  const t = i / 30
  return i === 30 ? 0 : Math.exp(-7 * t) * (Math.cos(8 * t) + (7 / 8) * Math.sin(8 * t))
})

// Guided Builder's row of cards. Swipes use the browser's own scroll snapping.
// Moves the page makes (after a save, from a dot, from a tap on a card at the
// side) jump the scroll position and spring the row into place with a transform,
// so they can overshoot at either end and never fight the snapping.
Hooks.GuidedDeck = {
  mounted() {
    this.scroller = this.el.querySelector(".guided-scroller")
    this.track = this.el.querySelector(".guided-track")
    this.seen = new Set()

    this.scroller.addEventListener("scroll", () => {
      if (this.frame) return
      this.frame = requestAnimationFrame(() => {
        this.frame = null
        this.mark()
      })
    }, {passive: true})

    // Someone already moving around is not pulled to the next card.
    const stay = () => clearTimeout(this.timer)
    this.el.addEventListener("pointerdown", stay)
    this.el.addEventListener("keydown", stay)
    this.el.addEventListener("wheel", (e) => {
      if (Math.abs(e.deltaX) > Math.abs(e.deltaY)) stay()
    }, {passive: true})

    // Capture, so a tap on a card at the side centres it before LiveView can
    // open its editor. Keyboard clicks (detail 0) act on the focused button.
    this.el.addEventListener("click", (e) => {
      const dot = e.target.closest("[data-go]")
      const side = e.detail > 0 && e.target.closest(".guided-card[data-peek]")
      if (!dot && !side) return
      e.preventDefault()
      e.stopPropagation()
      this.goTo(dot ? dot.dataset.go : side.id)
    }, true)

    this.handleEvent("guided_go", ({id, delay, focus}) => {
      clearTimeout(this.timer)
      this.timer = setTimeout(() => this.goTo(id, {focus}), delay)
    })

    this.goTo(this.el.dataset.start, {animate: false})
  },

  // A patch drops the attributes set here.
  updated() {
    this.mark()
  },

  destroyed() {
    clearTimeout(this.timer)
    cancelAnimationFrame(this.frame)
  },

  cards() {
    return Array.from(this.track.children)
  },

  leftFor(card) {
    return card.offsetLeft - (this.scroller.clientWidth - card.offsetWidth) / 2
  },

  goTo(id, {focus = false, animate = true} = {}) {
    const card = this.cards().find((el) => el.id === id)
    if (!card) return

    const shift = new DOMMatrixReadOnly(getComputedStyle(this.track).transform).m41
    const from = this.scroller.scrollLeft - shift
    if (this.motion) this.motion.cancel()

    this.scroller.style.scrollSnapType = "none"
    this.scroller.scrollTo({left: this.leftFor(card), behavior: "instant"})
    const distance = this.scroller.scrollLeft - from
    this.mark()
    if (focus) card.querySelector("[data-focus]")?.focus({preventScroll: true})

    const still = window.matchMedia("(prefers-reduced-motion: reduce)").matches
    if (!animate || still || Math.abs(distance) < 1) {
      this.scroller.style.scrollSnapType = ""
      return
    }

    const motion = this.track.animate(
      GUIDED_SPRING.map((x) => ({transform: `translateX(${x * distance}px)`})),
      {duration: 680, easing: "linear"}
    )
    this.motion = motion
    motion.onfinish = () => {
      this.motion = null
      this.scroller.style.scrollSnapType = ""
    }
  },

  mark() {
    const left = this.scroller.scrollLeft
    const distance = (card) => Math.abs(this.leftFor(card) - left)
    const cards = this.cards()
    const current = cards.reduce((a, b) => (distance(b) < distance(a) ? b : a), cards[0])
    if (!current) return

    cards.forEach((card) => card.toggleAttribute("data-peek", card !== current))
    this.el.querySelectorAll("[data-go]").forEach((dot) => {
      if (dot.dataset.go === current.id) dot.setAttribute("aria-current", "true")
      else dot.removeAttribute("aria-current")
    })

    const id = current.dataset.openId
    if (id && !this.seen.has(id)) {
      this.seen.add(id)
      this.pushEvent("guided_seen", {id})
    }
  }
}

Hooks.AnimateTrait = {
  mounted() {
    this.pendingTimers = []

    this.handleEvent("animate_trait", ({trait_id, delay_ms, value}) => {
      const delay = typeof delay_ms === "number" ? delay_ms : 250
      const timer = setTimeout(() => this.playTraitAnimation(trait_id, value), delay)
      this.pendingTimers.push(timer)
    })
  },

  destroyed() {
    if (this.pendingTimers) {
      this.pendingTimers.forEach((timer) => clearTimeout(timer))
      this.pendingTimers = []
    }
  },

  playTraitAnimation(traitId, value) {
    const durationMs = 950
    const animationClass =
      value === "delete_fade" ? "trait-animate-delete" : "trait-animate-update"

    const findAndAnimate = (attempt = 0) => {
      const el = document.getElementById(`trait-card-${traitId}`)
      if (!el) {
        if (attempt < 16) requestAnimationFrame(() => findAndAnimate(attempt + 1))
        return
      }

      if (el.dataset.traitAnimating === "true") return

      document.documentElement.style.pointerEvents = ""
      document.body.style.pointerEvents = ""

      el.classList.remove("trait-animate-update", "trait-animate-delete")
      void el.offsetWidth

      const cleanup = () => {
        delete el.dataset.traitAnimating
        el.classList.remove("trait-animate-update", "trait-animate-delete")
      }

      el.dataset.traitAnimating = "true"
      el.classList.add(animationClass)

      const doneTimer = setTimeout(cleanup, durationMs + 100)
      this.pendingTimers.push(doneTimer)
    }

    findAndAnimate()
  },
}

function setupCountdown(el, forceReset = false){
  // Always clear existing timer first
  if (el._countdownTimeout) {
    clearTimeout(el._countdownTimeout)
    el._countdownTimeout = null
  }
  
  if (!el) return
  
  // Skip if already initialized and not forcing reset
  if (!forceReset && el.dataset.countdownInitialized === '1') return
  
  const display = el.querySelector('[data-countdown-display]') || el
  const expiresRaw = el.dataset.expiresAt
  const expiresAt = expiresRaw ? Date.parse(expiresRaw) : NaN
  
  if (!display || isNaN(expiresAt)) return

  function update(){
    const now = Date.now()
    const distance = expiresAt - now
    if (distance <= 0){
      display.textContent = 'expired'
      return
    }
    const format = el.dataset.countdownFormat || 'friendly'
    if (format === 'hms') {
      const totalH = Math.floor(distance / (1000 * 60 * 60))
      const m = Math.floor((distance % (1000 * 60 * 60)) / (1000 * 60))
      const s = Math.floor((distance % (1000 * 60)) / 1000)
      display.textContent = [
        String(totalH).padStart(2, '0'),
        String(m).padStart(2, '0'),
        String(s).padStart(2, '0')
      ].join(':')
    } else if (format === 'hm') {
      const totalH = Math.floor(distance / (1000 * 60 * 60))
      const m = Math.floor((distance % (1000 * 60 * 60)) / (1000 * 60))
      display.textContent = `${String(totalH).padStart(2, '0')}:${String(m).padStart(2, '0')}`
    } else if (format === 'hm_prose') {
      const totalH = Math.floor(distance / (1000 * 60 * 60))
      const m = Math.floor((distance % (1000 * 60 * 60)) / (1000 * 60))
      if (totalH > 0 && m > 0) {
        display.textContent = `${totalH} hrs and ${m} min`
      } else if (totalH > 0) {
        display.textContent = `${totalH} ${totalH === 1 ? 'hr' : 'hrs'}`
      } else if (m > 0) {
        display.textContent = `${m} min`
      } else {
        const s = Math.floor((distance % (1000 * 60)) / 1000)
        display.textContent = `${s} ${s === 1 ? 'sec' : 'secs'}`
      }
    } else if (format === 'ms') {
      const totalM = Math.floor(distance / (1000 * 60))
      const s = Math.floor((distance % (1000 * 60)) / 1000)
      display.textContent = `${String(totalM).padStart(2, '0')}:${String(s).padStart(2, '0')}`
    } else {
      const d = Math.floor(distance / (1000*60*60*24))
      const h = Math.floor((distance % (1000*60*60*24)) / (1000*60*60))
      const m = Math.floor((distance % (1000*60*60)) / (1000*60))
      const s = Math.floor((distance % (1000*60)) / 1000)
      const parts = []
      if (d > 0) parts.push(`${d} ${d===1?'day':'days'}`)
      if (h > 0 || d > 0) parts.push(`${h} ${h===1?'hr':'hrs'}`)
      if (d < 1) parts.push(`${m} ${m===1?'min':'mins'}`)
      if (d < 1 && h < 1 && m < 10) parts.push(`${s} ${s===1?'sec':'secs'}`)
      display.textContent = parts.join(', ')
    }
    el._countdownTimeout = setTimeout(update, 1000)
  }

  el.dataset.countdownInitialized = '1'
  update()
}

function initCountdownTimers(){
  document.querySelectorAll('[data-countdown-root]').forEach(setupCountdown)
}

document.addEventListener('DOMContentLoaded', initCountdownTimers)
window.addEventListener('phx:page-loading-stop', initCountdownTimers)

Hooks.TiqitExpirationCountdown = {
  mounted(){
    setupCountdown(this.el)
  },
  updated(){
    // Force a complete reset with new data
    this.el.dataset.countdownInitialized = '0'
    setupCountdown(this.el, true)
  },
  destroyed(){
    if (this.el && this.el._countdownTimeout) {
      clearTimeout(this.el._countdownTimeout)
      this.el._countdownTimeout = null
    }
  }
}

Hooks.InstaTipHook = {
  mounted() {
    // Listen for Alpine.js events from the InstaTip modal
    this.el.addEventListener('initiate-insta-tip', (event) => {
      const amount = event.detail.amount
      // Send the event to the LiveView to show confirmation modal
      this.pushEvent('initiate_insta_tip', { amount: amount })
    })
  }
}

Hooks.TapFeedback = {
  mounted() {
    this.lastPhase = parseInt(this.el.dataset.phase || '0')
    this.phaseChanged = false
    this.minTimeElapsed = true
    this.timer = null
    
    this.handleClick = () => {
      const currentPhase = parseInt(this.el.dataset.phase || '0')
      if (currentPhase < 3) {
        // Prime audio for iOS - must happen during user gesture to unlock audio playback
        // This allows the WalletPulse hook to play sounds when balance updates via WebSocket
        this.primeAudioForIOS()
        
        if (this.timer) {
          clearTimeout(this.timer)
        }
        
        this.el.classList.add('ring-4', 'ring-primary')
        this.phaseChanged = false
        this.minTimeElapsed = false
        
        this.timer = setTimeout(() => {
          this.minTimeElapsed = true
          if (this.phaseChanged) {
            this.el.classList.remove('ring-4', 'ring-primary')
          }
          this.timer = null
        }, 300)
      }
    }
    
    this.el.addEventListener('click', this.handleClick)
  },
  
  primeAudioForIOS() {
    // iOS requires audio to be triggered by user gesture before programmatic playback works
    // We play the sound silently to "unlock" the audio context
    if (!window.walletCoinSound) {
      window.walletCoinSound = new Audio('/sounds/coin-clink.wav')
      window.walletCoinSound.volume = 0.5
    }
    
    // Only prime if not already unlocked this session
    if (!window.walletAudioUnlocked) {
      const sound = window.walletCoinSound
      const originalVolume = sound.volume
      sound.volume = 0
      sound.currentTime = 0
      sound.play().then(() => {
        sound.pause()
        sound.currentTime = 0
        sound.volume = originalVolume
        window.walletAudioUnlocked = true
      }).catch(() => {
        // Ignore errors - audio may already be unlocked or not available
        sound.volume = originalVolume
      })
    }
  },
  
  updated() {
    const newPhase = parseInt(this.el.dataset.phase || '0')
    
    if (newPhase !== this.lastPhase) {
      this.lastPhase = newPhase
      this.phaseChanged = true
    }
    
    if (!this.minTimeElapsed) {
      this.el.classList.add('ring-4', 'ring-primary')
    }
  },
  
  destroyed() {
    if (this.timer) {
      clearTimeout(this.timer)
    }
    if (this.handleClick) {
      this.el.removeEventListener('click', this.handleClick)
    }
  }
}

Hooks.TipDrawerHook = {
  mounted() {
    this.drawerOpen = false
    this.splitAmount = parseInt(this.el.dataset.initialSplit || '50')
    this.currentBalance = parseFloat(this.el.dataset.initialBalance || '0')

    this.drawerEl = document.getElementById('tipjar-drawer')
    this.backdropEl = document.getElementById('tipjar-backdrop')
    this.splitDisplayEl = this.el.querySelector('[data-split-display]')
    this.balanceDisplayEl = this.el.querySelector('[data-balance-display]')
    this.toggleEls = this.el.querySelectorAll('[data-toggle-drawer]')
    this.splitButtons = this.el.querySelectorAll('[data-split]')
    this.instaButtons = this.el.querySelectorAll('[data-instatip]')

    this.toggleDrawer = this.toggleDrawer.bind(this)
    this.recalculatePositions = this.recalculatePositions.bind(this)
    this.applyBottomPosition = this.applyBottomPosition.bind(this)

    document.body.classList.remove('tip-drawer-open')

    this.toggleEls.forEach((el) => el.addEventListener('click', this.toggleDrawer))
    if (this.backdropEl) this.backdropEl.addEventListener('click', this.toggleDrawer)
    this.splitButtons.forEach((btn) => {
      btn.addEventListener('click', () => this.handleSplitClick(parseInt(btn.dataset.split)))
    })
    this.instaButtons.forEach((btn) => {
      btn.addEventListener('click', () => this.handleInstaTipClick(parseFloat(btn.dataset.instatip)))
    })

    window.addEventListener('resize', this.recalculatePositions)
    if (window.ResizeObserver) {
      this.resizeObserver = new ResizeObserver(() => this.recalculatePositions())
      if (this.drawerEl) this.resizeObserver.observe(this.drawerEl)
      const disclaimerEl = document.getElementById('ads-disclaimer-bar')
      if (disclaimerEl) this.resizeObserver.observe(disclaimerEl)
    }

    this.handleEvent('update-balance', ({ balance }) => {
      this.updateBalance(balance)
    })

    this.updateSplitDisplay()
    this.updateSplitClasses()
    this.updateInstaButtons()
    this.recalculatePositions()
  },

  toggleDrawer() {
    this.drawerOpen = !this.drawerOpen
    if (this.drawerOpen) {
      this.pushEvent('split_drawer_opened', {})
    }
    document.body.classList.toggle('tip-drawer-open', this.drawerOpen)
    this.applyBottomPosition()
    if (this.backdropEl) {
      if (this.drawerOpen) {
        this.backdropEl.classList.remove('pointer-events-none')
        requestAnimationFrame(() => {
          requestAnimationFrame(() => {
            this.backdropEl.classList.remove('opacity-0')
            this.backdropEl.classList.add('opacity-100')
          })
        })
      } else {
        this.backdropEl.classList.remove('opacity-100')
        this.backdropEl.classList.add('opacity-0')
        setTimeout(() => { 
          if (!this.drawerOpen) this.backdropEl.classList.add('pointer-events-none')
        }, 300)
      }
    }
  },

  recalculatePositions() {
    if (!this.drawerEl) return
    const drawerHeight = this.drawerEl.offsetHeight
    const disclaimerEl = document.getElementById('ads-disclaimer-bar')
    const offset = disclaimerEl ? disclaimerEl.offsetHeight : 40
    this.openBottom = offset
    this.closeBottom = (drawerHeight * -1) + offset
    this.applyBottomPosition()
  },

  applyBottomPosition() {
    if (!this.drawerEl) return
    const bottom = this.drawerOpen ? this.openBottom : this.closeBottom
    this.drawerEl.style.bottom = `${bottom}px`
  },

  updateSplitDisplay() {
    if (this.splitDisplayEl) this.splitDisplayEl.textContent = this.splitAmount
  },

  updateSplitClasses() {
    this.splitButtons.forEach((btn) => {
      const pct = parseInt(btn.dataset.split)
      const active = pct === this.splitAmount
      btn.className = active
        ? 'flex-1 px-4 py-2 text-sm font-medium text-white bg-primary focus:outline-none cursor-pointer'
        : 'flex-1 px-4 py-2 text-sm font-medium text-base-content/70 bg-base-100 hover:bg-base-200 focus:outline-none cursor-pointer'
    })
  },

  updateInstaButtons() {
    this.instaButtons.forEach((btn) => {
      const amt = parseFloat(btn.dataset.instatip)
      const enabled = this.currentBalance >= amt
      btn.disabled = !enabled
      btn.className = enabled
        ? 'btn btn-circle btn-primary btn-lg font-bold hover:btn-primary-focus p-8'
        : 'btn btn-circle btn-primary text-sm font-medium btn-disabled p-8'
    })
  },

  updateBalance(newBalance) {
    this.currentBalance = parseFloat(newBalance)
    
    if (this.balanceDisplayEl) {
      this.balanceDisplayEl.textContent = this.formatCurrency(this.currentBalance)
    }
    
    this.updateInstaButtons()
  },

  formatCurrency(amount) {
    return new Intl.NumberFormat('en-US', {
      style: 'currency',
      currency: 'USD',
      minimumFractionDigits: 2,
      maximumFractionDigits: 2
    }).format(amount)
  },

  handleSplitClick(percentage) {
    this.splitAmount = percentage
    this.updateSplitDisplay()
    this.updateSplitClasses()
    this.pushEvent('set_split', { split: String(percentage) })
  },

  handleInstaTipClick(amount) {
    this.pushEvent('initiate_insta_tip', { amount: amount.toString() })
  },

  destroyed() {
    window.removeEventListener('resize', this.recalculatePositions)
    if (this.resizeObserver) this.resizeObserver.disconnect()
    this.toggleEls && this.toggleEls.forEach((el) => el.removeEventListener('click', this.toggleDrawer))
    if (this.backdropEl) this.backdropEl.removeEventListener('click', this.toggleDrawer)
    this.splitButtons && this.splitButtons.forEach((btn) => btn.replaceWith(btn.cloneNode(true)))
    this.instaButtons && this.instaButtons.forEach((btn) => btn.replaceWith(btn.cloneNode(true)))
  }
}

/** Qlink Sponster: split settings panel disclaimer peek uses measured bar height (see app.css). */
Hooks.QlinkSplitDisclaimerPeek = {
  mounted() {
    this._resizeObserver = null
    this.syncDisclaimerPeekHeight()
  },

  updated() {
    this.syncDisclaimerPeekHeight()
  },

  destroyed() {
    this.disconnectDisclaimerResizeObserver()
  },

  disconnectDisclaimerResizeObserver() {
    if (this._resizeObserver) {
      this._resizeObserver.disconnect()
      this._resizeObserver = null
    }
  },

  disclaimerSlot() {
    // Scope to this panel so Tiqit + Qlink each measure their own slot.
    return this.el.querySelector('[data-disclaimer-slot]') ||
      document.getElementById('qlink-split-disclaimer-slot')
  },

  syncDisclaimerPeekHeight() {
    const state = this.el.dataset.splitPanelState
    this.disconnectDisclaimerResizeObserver()

    if (state !== 'peek') {
      this.el.style.removeProperty('--qlink-peek-disclaimer-px')
      return
    }

    const apply = () => {
      const slot = this.disclaimerSlot()
      if (!slot) return
      // scrollHeight is the content's natural height, independent of the
      // slot's max-height open/close animation — so it's correct from the
      // first frame and the panel transform animates straight to the right
      // peek position instead of chasing the growing measured box height.
      const h = Math.ceil(slot.scrollHeight)
      if (h > 0) {
        this.el.style.setProperty('--qlink-peek-disclaimer-px', `${h}px`)
      }
    }

    // Measure synchronously (before paint) so the very first open lands at the
    // correct position; previously a 2-frame delay let the panel jump first.
    apply()

    const slot = this.disclaimerSlot()
    if (!slot || typeof ResizeObserver === 'undefined') return
    this._resizeObserver = new ResizeObserver(() => {
      if (this.el.dataset.splitPanelState !== 'peek') return
      apply()
    })
    this._resizeObserver.observe(slot)
  }
}

Hooks.Carousel = {
  mounted() {
    this.intervalMs = parseInt(this.el.dataset.autoplayInterval || '4000')
    this.currentIndex = 1
    this.timer = null
    this.slides = Array.from(this.el.querySelectorAll('[data-slide]'))

    this.showOnly(this.currentIndex)
    this.start()
  },

  updated() {
    this.slides = Array.from(this.el.querySelectorAll('[data-slide]'))
    if (this.currentIndex > this.slides.length) this.currentIndex = 1
    this.showOnly(this.currentIndex)
  },

  destroyed() {
    if (this.timer) clearInterval(this.timer)
  },

  start() {
    if (this.timer) clearInterval(this.timer)
    this.timer = setInterval(() => this.next(), this.intervalMs)
  },

  next() {
    if (this.slides.length === 0) return
    const nextIndex = this.currentIndex < this.slides.length ? this.currentIndex + 1 : 1
    this.fadeTo(nextIndex)
  },

  fadeTo(targetIndex) {
    if (targetIndex === this.currentIndex) return
    const currentEl = this.slides[this.currentIndex - 1]
    const nextEl = this.slides[targetIndex - 1]
    if (!currentEl || !nextEl) return

    currentEl.classList.remove('opacity-100')
    currentEl.classList.add('opacity-0')
    nextEl.classList.remove('opacity-0')
    nextEl.classList.add('opacity-100')
    this.currentIndex = targetIndex
  },

  showOnly(index) {
    this.slides.forEach((el, i) => {
      const active = i === (index - 1)
      el.classList.toggle('opacity-100', active)
      el.classList.toggle('opacity-0', !active)
    })
  }
}

// Tip jar in a host page's iframe: tell the host how tall the card is, so the
// embed snippet can fit the iframe to it, and ask for the full overlay height
// back while a dialog or the sign-in sheet is open (they were sized for the
// old fixed 640px iframe). Does nothing when the page isn't in an iframe.
// Host side: listen for {type: "sponster_tipjar_height", height} from the
// iframe and set its height (see demosite/local_news/index.html).
Hooks.TipjarAutoHeight = {
  mounted() {
    if (window.parent === window) return
    this.overlayHeight = parseInt(this.el.dataset.overlayHeight || "640", 10)
    this.extra = parseInt(this.el.dataset.extraHeight || "0", 10)
    // Measure directly (a timer, not requestAnimationFrame): Chrome pauses
    // animation frames in off-screen cross-origin iframes, and the tip jar
    // usually starts below the fold, so the host would only resize it when
    // scrolled into view.
    this.measure = () => {
      let height = Math.ceil(this.el.getBoundingClientRect().height) + this.extra
      const overlayOpen = [
        ...document.querySelectorAll('[aria-modal="true"], [data-body-scroll-lock]')
      ].some((el) => el.getClientRects().length > 0)
      if (overlayOpen) height = Math.max(height, this.overlayHeight)
      if (height === this.lastHeight) return
      this.lastHeight = height
      window.parent.postMessage({ type: "sponster_tipjar_height", height }, "*")
      // The name every other widget uses; the one above is for existing embeds.
      window.parent.postMessage({ type: "qadabra_widget_height", height }, "*")
    }
    this.post = () => {
      clearTimeout(this.timer)
      this.timer = setTimeout(this.measure, 50)
    }
    this.resizeObserver = new ResizeObserver(this.post)
    this.resizeObserver.observe(this.el)
    // Dialogs and the sheet open by adding nodes or toggling classes
    this.mutationObserver = new MutationObserver(this.post)
    this.mutationObserver.observe(document.body, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ["class"]
    })
    this.measure()
    // Web fonts and the recipient image can change the height after mount
    window.addEventListener("load", this.post)
  },
  destroyed() {
    this.resizeObserver?.disconnect()
    this.mutationObserver?.disconnect()
    window.removeEventListener("load", this.post)
    clearTimeout(this.timer)
  }
}

Hooks.PostMessage = {
  mounted() {
    this.handleEvent("send-post-message", (payload) => {
      if (window.parent && window.parent !== window) {
        window.parent.postMessage(payload, '*')
      }
    })
  }
}

// Bidirectional bridge for the single-iframe Sponster embed (AdsExtLive).
// Outbound: forwards LV resize events to the host page's embed script, and
// reports the viewer-dependent collapsed height (60px authed, 80px anon —
// see data-collapsed-height) so the iframe only reserves promo/coin
// headroom for anonymous visitors.
// Inbound: the embed script relays "open_sponster_drawer" requests from
// sibling widget iframes (e.g. the InstaTip card); push them to the LV so
// the shared surface opens the drawer.
Hooks.SponsterWidgetBridge = {
  mounted() {
    this.handleEvent("send-post-message", (payload) => {
      if (window.parent && window.parent !== window) {
        window.parent.postMessage(payload, '*')
      }
    })
    // Mirror AuthFinalize: clear session in-place, keep the third-party
    // host page, remount this LV anonymous (no iframe navigation).
    this.handleEvent("qadabra:session-logout", ({ csrf_token, token_session }) => {
      this.sessionLogout(csrf_token, token_session)
    })
    this.onMessage = (e) => {
      if (e.data?.type === "open_sponster_drawer") {
        this.pushEvent("open-sponster-drawer", {})
      }
      if (e.data?.type === "sponster_host_interaction") {
        window.dispatchEvent(new CustomEvent("sponster:host-interaction"))
      }
    }
    window.addEventListener("message", this.onMessage)
    this.reportCollapsedHeight()
  },
  updated() {
    // Auth state can flip on remount/patch (e.g. AuthSheet sign-in).
    this.reportCollapsedHeight()
  },
  destroyed() {
    window.removeEventListener("message", this.onMessage)
  },
  reportCollapsedHeight() {
    const height = parseInt(this.el.dataset.collapsedHeight, 10)
    if (!height || window.parent === window) return
    if (height === this.lastReportedCollapsedHeight) return
    this.lastReportedCollapsedHeight = height
    window.parent.postMessage({ type: "sponster_widget_collapsed_height", height }, '*')
  },
  async sessionLogout(csrfTokenOverride, tokenSession = false) {
    try {
      await globalExtensionLogout()
    } catch (_e) {
      // Extension optional; continue clearing the browser session.
    }

    // Cookieless widget: the server already deleted the session token
    // (`WidgetSessionHooks.clear_widget_session/1`). There is no cookie for
    // `/logout` to pass CSRF with, so drop our token and remount anonymous.
    if (tokenSession) {
      clearAuthedTokens()
      broadcastWidgetLogout()
      if (window.parent && window.parent !== window) {
        window.parent.postMessage({ type: "sponster_widget_collapse" }, "*")
      }
      reconnectLiveSocket()
      return
    }

    const csrf =
      csrfTokenOverride ||
      document.querySelector("meta[name='csrf-token']")?.getAttribute("content") ||
      ""

    try {
      await fetch("/logout", {
        method: "POST",
        credentials: "same-origin",
        redirect: "manual",
        headers: {
          "Content-Type": "application/x-www-form-urlencoded",
          "x-csrf-token": csrf,
          Accept: "text/html"
        },
        body: "_method=delete"
      })
    } catch (err) {
      console.warn("[SponsterWidgetBridge] logout fetch failed", err)
      window.location.reload()
      return
    }

    if (window.parent && window.parent !== window) {
      window.parent.postMessage({ type: "sponster_widget_collapse" }, "*")
    }

    reconnectLiveSocket()
  }
}

// Alternates two peeking speech-bubble callouts above the bottom Sponster
// announcer bar during `intro_onboard` mode ("You have funds ready to spend"
// over the wallet pill, then "...and more where that came from." over the
// drawer toggle), jiggling each target as its callout arrives. Repeats until
// the user interacts anywhere on the page (or on the host page in an embed).
Hooks.IntroOnboardAnnouncer = {
  mounted() {
    this.timers = []
    this.paused = false
    this.beatIndex = 0
    this.currentBeat = null
    this.reducedMotion =
      typeof window.matchMedia === "function" &&
      window.matchMedia("(prefers-reduced-motion: reduce)").matches

    this.onInteract = (e) => {
      if (this.paused) return
      // Let direct taps on a peeking pill complete their own phx-click
      // (opening the drawer or dismissing) without unmounting on pointerdown.
      if (e?.target?.closest?.("[data-intro-beat]")) {
        this.clearTimers()
        return
      }
      this.pauseAndDismiss()
    }

    this.onHostInteraction = () => {
      if (!this.paused) this.pauseAndDismiss()
    }

    this.onResize = () => this.positionPills()

    window.addEventListener("pointerdown", this.onInteract, { passive: true, capture: true })
    window.addEventListener("keydown", this.onInteract, { passive: true, capture: true })
    window.addEventListener("sponster:host-interaction", this.onHostInteraction)
    window.addEventListener("resize", this.onResize, { passive: true })

    this.positionPills()
    this.schedule(() => this.runBeat(), 800)
  },

  updated() {
    if (this.paused) return
    this.positionPills()
    if (this.currentBeat) {
      const pill = this.el.querySelector(`[data-intro-beat="${this.currentBeat}"]`)
      if (pill) pill.classList.add("is-peeking")
    }
  },

  destroyed() {
    this.cleanup()
  },

  beats() {
    const list = []
    if (this.el.dataset.hasFunds === "true" && this.el.querySelector('[data-intro-beat="funds"]')) {
      list.push("funds")
    }
    if (this.el.dataset.hasAds === "true" && this.el.querySelector('[data-intro-beat="ads"]')) {
      list.push("ads")
    }
    return list
  },

  targetFor(beat) {
    const prefix = this.el.dataset.idPrefix || "sponster"
    if (beat === "funds") {
      return document.getElementById(`${prefix}-announcer-wallet-balance`)
    }
    if (beat === "ads") {
      return document.getElementById(`${prefix}-sponster-drawer-toggle`)
    }
    return null
  },

  positionPills() {
    const stage = this.el.querySelector(".sponster-intro-stage")
    if (!stage) return
    const stageRect = stage.getBoundingClientRect()
    if (!stageRect.width) return

    for (const beat of ["funds", "ads"]) {
      const pill = this.el.querySelector(`[data-intro-beat="${beat}"]`)
      const target = this.targetFor(beat)
      if (!pill || !target) continue

      const targetRect = target.getBoundingClientRect()
      const pillWidth = pill.offsetWidth
      if (!pillWidth || !targetRect.width) continue

      const targetCenterX = targetRect.left + targetRect.width / 2 - stageRect.left
      const minLeft = 8
      const maxLeft = Math.max(minLeft, stageRect.width - pillWidth - 8)
      const left = Math.min(Math.max(targetCenterX - pillWidth / 2, minLeft), maxLeft)
      const caretLeft = Math.min(Math.max(targetCenterX - left, 18), Math.max(18, pillWidth - 18))

      pill.style.left = `${Math.round(left)}px`
      pill.style.setProperty("--caret-left", `${Math.round(caretLeft)}px`)
    }
  },

  runBeat() {
    if (this.paused) return
    const activeBeats = this.beats()
    if (activeBeats.length === 0) return

    this.positionPills()

    const beat = activeBeats[this.beatIndex % activeBeats.length]
    this.beatIndex = (this.beatIndex + 1) % activeBeats.length

    this.hideAllPills()
    const pill = this.el.querySelector(`[data-intro-beat="${beat}"]`)
    if (!pill) return

    this.currentBeat = beat
    pill.classList.add("is-peeking")

    if (!this.reducedMotion) {
      this.schedule(() => this.jiggleTarget(beat), 140)
    }

    const visibleMs = 3200
    const gapMs = activeBeats.length > 1 ? 450 : 1400

    this.schedule(() => {
      this.currentBeat = null
      pill.classList.remove("is-peeking")
      this.schedule(() => this.runBeat(), gapMs)
    }, visibleMs)
  },

  jiggleTarget(beat) {
    if (this.paused) return
    const target = this.targetFor(beat)
    if (!target) return
    target.classList.remove("sponster-intro-jiggle")
    // Force reflow so subsequent beats re-trigger the keyframe cleanly.
    void target.offsetWidth
    target.classList.add("sponster-intro-jiggle")
    this.schedule(() => {
      target.classList.remove("sponster-intro-jiggle")
    }, 500)
  },

  hideAllPills() {
    this.el.querySelectorAll("[data-intro-beat]").forEach((pill) => {
      pill.classList.remove("is-peeking")
    })
  },

  clearJiggles() {
    for (const beat of ["funds", "ads"]) {
      const target = this.targetFor(beat)
      if (target) target.classList.remove("sponster-intro-jiggle")
    }
  },

  pauseAndDismiss() {
    this.paused = true
    this.cleanup()
    this.pushEvent("pause_intro_onboard", {})
  },

  schedule(fn, delayMs) {
    const id = setTimeout(() => {
      this.timers = this.timers.filter((t) => t !== id)
      fn()
    }, delayMs)
    this.timers.push(id)
    return id
  },

  clearTimers() {
    this.timers.forEach((id) => clearTimeout(id))
    this.timers = []
  },

  cleanup() {
    this.clearTimers()
    this.hideAllPills()
    this.clearJiggles()
    window.removeEventListener("pointerdown", this.onInteract, { capture: true })
    window.removeEventListener("keydown", this.onInteract, { capture: true })
    window.removeEventListener("sponster:host-interaction", this.onHostInteraction)
    window.removeEventListener("resize", this.onResize)
  }
}

// Guards a form whose server-rendered data-dirty is "true": link clicks open a
// save/discard dialog, and reloads or tab closes get the browser's native prompt.
Hooks.UnsavedChanges = {
  mounted() {
    this.dialog = document.getElementById(this.el.dataset.dialog)
    this.isDirty = () => this.el.dataset.dirty === 'true' && !this.bypass && !this.submitting

    this.onClick = (e) => {
      if (!this.isDirty() || e.defaultPrevented || e.button !== 0) return
      if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return
      const link = e.target.closest('a[href]')
      if (!link || link.target === '_blank' || link.getAttribute('href').startsWith('#')) return
      if (this.dialog.contains(link)) return

      e.preventDefault()
      e.stopImmediatePropagation()
      this.pendingLink = link
      this.dialog.showModal()
    }

    this.onDialogClick = (e) => {
      const action = e.target.closest('[data-unsaved-action]')?.dataset.unsavedAction
      if (!action || !this.pendingLink) return
      const link = this.pendingLink
      this.pendingLink = null
      this.dialog.close()

      if (action === 'discard' && link) {
        this.bypass = true
        link.click()
      } else if (action === 'save') {
        this.submitWithReturnTo(link)
      }
    }

    this.onSubmit = () => { this.submitting = true }

    this.onBeforeUnload = (e) => {
      if (!this.isDirty()) return
      e.preventDefault()
      e.returnValue = ''
    }

    window.addEventListener('click', this.onClick, true)
    window.addEventListener('beforeunload', this.onBeforeUnload)
    this.dialog.addEventListener('click', this.onDialogClick)
    this.el.addEventListener('submit', this.onSubmit)
  },

  updated() {
    this.submitting = false
  },

  submitWithReturnTo(link) {
    const input = document.createElement('input')
    input.type = 'hidden'
    input.name = 'return_to'

    if (link && !link.dataset.method) {
      const url = new URL(link.href, window.location.href)
      if (url.origin === window.location.origin) input.value = url.pathname + url.search
    }

    this.el.appendChild(input)
    this.el.requestSubmit()
    input.remove()
  },

  destroyed() {
    window.removeEventListener('click', this.onClick, true)
    window.removeEventListener('beforeunload', this.onBeforeUnload)
    this.dialog.removeEventListener('click', this.onDialogClick)
  }
}

// Flags the 3-tap preview when its fixed-height text box overflows.
Hooks.TextFitCheck = {
  mounted() {
    this.box = this.el.querySelector('[data-fit-box]')
    this.check = () => {
      this.el.toggleAttribute('data-clipped', this.box.scrollHeight > this.box.clientHeight + 1)
    }
    this.observer = new MutationObserver(this.check)
    this.observer.observe(this.box, { childList: true, subtree: true, characterData: true })
    this.check()
  },
  updated() { this.check() },
  destroyed() { this.observer.disconnect() }
}

const MIN_TAG_OPTION_SEARCH_CHARS = 2

Hooks.TagOptionFilter = {
  mounted() {
    this.query = this.input()?.value || ''
    this.onInput = () => {
      this.query = this.input()?.value || ''
      this.apply()
    }
    this.onChange = (event) => {
      if (event.target.closest('[data-tag-option-row]')) this.apply()
    }
    this.input()?.addEventListener('input', this.onInput)
    this.el.addEventListener('change', this.onChange)
    this.apply()
  },
  updated() {
    const input = this.input()
    if (input && this.query && input.value !== this.query) input.value = this.query
    this.apply()
  },
  destroyed() {
    this.input()?.removeEventListener('input', this.onInput)
    this.el.removeEventListener('change', this.onChange)
  },
  input() {
    return this.el.querySelector('[data-tag-option-search]')
  },
  apply() {
    const query = (this.query || '').trim().toLowerCase()
    const searching = query.length >= MIN_TAG_OPTION_SEARCH_CHARS
    const tokens = searching ? query.split(/\s+/).filter(Boolean) : []
    let matches = 0

    this.el.querySelectorAll('[data-tag-option-row]').forEach((row) => {
      const selected = !!row.querySelector(
        'input[type="checkbox"]:checked, input[type="radio"]:checked'
      )
      const pinned = row.hasAttribute('data-tag-option-pinned')
      const text = (row.dataset.tagOptionText || '').toLowerCase()
      const matched = searching && tokens.every((token) => text.includes(token))

      if (matched) matches += 1

      const show = searching ? selected || matched : selected || pinned
      row.classList.toggle('hidden', !show)
    })

    const prompt = this.el.querySelector('[data-tag-option-prompt]')
    const empty = this.el.querySelector('[data-tag-option-empty]')
    if (prompt) prompt.classList.toggle('hidden', searching)
    if (empty) empty.classList.toggle('hidden', !searching || matches > 0)
  }
}

Hooks.ZipSelector = {
  mounted() {
    this.availableSelect = this.el.querySelector('#available-zips')
    this.selectedSelect = this.el.querySelector('#selected-zips')
    
    this.el.querySelectorAll('[data-action]').forEach(btn => {
      btn.addEventListener('click', (e) => {
        const action = e.target.dataset.action || e.target.closest('[data-action]')?.dataset.action
        
        // pushEventTo(this.el) reaches the LiveComponent that rendered the
        // selector, and falls back to the LiveView when there is none.
        if (action === 'add-all') {
          this.pushEventTo(this.el, 'add_all_visible_zips', {})
        } else if (action === 'add-selected') {
          const selectedIds = Array.from(this.availableSelect.selectedOptions)
            .filter(opt => !opt.disabled)
            .map(opt => opt.value)
          if (selectedIds.length > 0) {
            this.pushEventTo(this.el, 'add_selected_zips', { selected_ids: selectedIds })
          }
        } else if (action === 'remove-selected') {
          const selectedIds = Array.from(this.selectedSelect.selectedOptions).map(opt => opt.value)
          if (selectedIds.length > 0) {
            this.pushEventTo(this.el, 'remove_selected_zips', { selected_ids: selectedIds })
          }
        } else if (action === 'clear-all') {
          this.pushEventTo(this.el, 'clear_all_zips', {})
        }
      })
    })
  }
}

Hooks.HideOpenInTabWhenFullscreen = {
  mounted() {
    // "Open in new tab" is for breaking out of embeds. Show whenever we're
    // not already on a dedicated full-tab Arqade group URL in the top window.
    // - Iframe (any URL): always show.
    // - Top-level /widgets/arqade/group/:id or /arqade/group/:id: hide (already full-screen).
    // - Top-level Qlink, etc.: show.
    if (window.self !== window.top) return

    const p = window.location.pathname
    const widgetGroup = /^\/widgets\/arqade\/group\/[^/]+/.test(p)
    const appGroup = /^\/arqade\/group\/[^/]+/.test(p)

    if (widgetGroup || appGroup) this.el.classList.add('hidden')
  }
}

Hooks.ScrollIntoView = {
  mounted() {
    this.el.scrollIntoView({ block: 'start' })
  }
}

Hooks.FadeIn = {
  mounted() {
    // Set up transition
    this.el.style.transition = 'opacity 0.5s ease-in-out'
    
    // Trigger fade-in after a brief delay to ensure DOM is ready
    setTimeout(() => {
      this.el.style.opacity = '1'
    }, 100)
  }
  // No updated() callback - fade only happens once on mount
}

Hooks.VideoThumbnail = {
  mounted() {
    this.video = this.el
    this.thumbnailId = this.el.dataset.thumbnailId
    
    if (!this.thumbnailId) return
    
    this.posterEl = document.getElementById(`${this.thumbnailId}-poster`)
    this.videoContainer = document.getElementById(`${this.thumbnailId}-video`)
    
    this.playHandler = () => {
      this.video.play().catch(err => {
        console.log('Autoplay prevented:', err)
      })
    }
    
    this.video.addEventListener('video-thumbnail-play', this.playHandler)
    
    this.endedHandler = () => {
      if (this.posterEl && this.videoContainer) {
        this.video.pause()
        this.video.currentTime = 0
        
        this.videoContainer.classList.add('hidden')
        this.videoContainer.style.display = 'none'
        
        this.posterEl.classList.remove('hidden')
        this.posterEl.style.display = ''
      }
    }
    
    this.video.addEventListener('ended', this.endedHandler)
  },
  
  destroyed() {
    if (this.playHandler) {
      this.video.removeEventListener('video-thumbnail-play', this.playHandler)
    }
    if (this.endedHandler) {
      this.video.removeEventListener('ended', this.endedHandler)
    }
  }
}

Hooks.EpisodeSearchField = {
  mounted() {
    this._onInput = () => this.syncClear()
    this.input()?.addEventListener('input', this._onInput)
    this.syncClear()
  },
  updated() {
    this.syncClear()
  },
  destroyed() {
    this.input()?.removeEventListener('input', this._onInput)
  },
  input() {
    return this.el.querySelector('[data-episode-search-input]')
  },
  clearBtn() {
    return this.el.querySelector('[data-episode-search-clear]')
  },
  syncClear() {
    const input = this.input()
    const btn = this.clearBtn()
    if (!input || !btn) return
    const show = input.value.length > 0
    btn.classList.toggle('hidden', !show)
    btn.classList.toggle('inline-flex', show)
  }
}

Hooks.ArqadeEpisodesScroll = {
  mounted() {
    this._pendingPieceId = null
    this._gesture = null
    this._onPointerDown = (event) => this.beginEpisodeGesture(event)
    this._onPointerMove = (event) => this.trackEpisodeGesture(event)
    this._onPointerUp = (event) => this.endEpisodeGesture(event)
    this._onPointerCancel = (event) => this.cancelEpisodeGesture(event)
    this._onScroll = () => this.cancelEpisodeGesture()
    this.el.addEventListener('pointerdown', this._onPointerDown)
    this.el.addEventListener('pointermove', this._onPointerMove, { passive: true })
    this.el.addEventListener('pointerup', this._onPointerUp)
    this.el.addEventListener('pointercancel', this._onPointerCancel)
    this.el.addEventListener('scroll', this._onScroll, { passive: true })
    this.handleEvent('scroll_arqade_episode_into_view', ({ piece_id: pieceId }) => {
      this._pendingPieceId = pieceId
      this.scrollToPiece(pieceId)
    })
  },
  updated() {
    if (this._pendingPieceId != null) {
      this.scrollToPiece(this._pendingPieceId)
      this._pendingPieceId = null
    }
  },
  destroyed() {
    if (this._onPointerDown) this.el.removeEventListener('pointerdown', this._onPointerDown)
    if (this._onPointerMove) this.el.removeEventListener('pointermove', this._onPointerMove)
    if (this._onPointerUp) this.el.removeEventListener('pointerup', this._onPointerUp)
    if (this._onPointerCancel) this.el.removeEventListener('pointercancel', this._onPointerCancel)
    if (this._onScroll) this.el.removeEventListener('scroll', this._onScroll)
  },
  beginEpisodeGesture(event) {
    if (event.pointerType === 'mouse' && event.button !== 0) return
    const row = event.target.closest('[data-arqade-piece-id]')
    if (!row || !this.el.contains(row)) return

    // Mouse is a click, not a drag-to-scroll. Touch/pen wait for lift
    // so a scroll start does not paint a selection.
    if (event.pointerType === 'mouse') {
      this.previewSelected(row)
      return
    }

    this._gesture = {
      pointerId: event.pointerId,
      row,
      x: event.clientX,
      y: event.clientY,
      scrolling: false
    }
  },
  trackEpisodeGesture(event) {
    const gesture = this._gesture
    if (!gesture || gesture.pointerId !== event.pointerId || gesture.scrolling) return
    const dx = event.clientX - gesture.x
    const dy = event.clientY - gesture.y
    if (dx * dx + dy * dy > 100) gesture.scrolling = true
  },
  endEpisodeGesture(event) {
    const gesture = this._gesture
    this._gesture = null
    if (!gesture || gesture.pointerId !== event.pointerId || gesture.scrolling) return
    if (!this.el.contains(gesture.row)) return
    this.previewSelected(gesture.row)
  },
  cancelEpisodeGesture(event) {
    if (event && this._gesture && this._gesture.pointerId !== event.pointerId) return
    this._gesture = null
  },
  previewSelected(row) {
    if (row.getAttribute('data-arqade-selected') === 'true') return

    this.el.querySelectorAll('[data-arqade-piece-id]').forEach((el) => {
      el.setAttribute('data-arqade-selected', el === row ? 'true' : 'false')
    })

    const root = this.el.closest('[data-arqade-group-root]') || document
    const title = row.dataset.arqadeTitle
    const image = row.dataset.arqadeImage
    const duration = row.dataset.arqadeDuration
    if (title) {
      root.querySelectorAll('[data-arqade-selected-title]').forEach((el) => {
        el.textContent = title
      })
    }
    if (image) {
      root.querySelectorAll('[data-arqade-selected-image]').forEach((el) => {
        el.src = image
        el.alt = title || el.alt
      })
    }
    if (duration) {
      root.querySelectorAll('[data-arqade-selected-duration]').forEach((el) => {
        el.textContent = duration
      })
    }
    const episode = row.dataset.arqadeEpisode || ''
    root.querySelectorAll('[data-arqade-selected-episode]').forEach((el) => {
      el.textContent = episode
      el.classList.toggle('hidden', episode === '')
    })

    const rowDesc = row.querySelector('[data-arqade-row-description]')
    root.querySelectorAll('[data-arqade-selected-description]').forEach((el) => {
      el.textContent = rowDesc ? rowDesc.textContent : ''
    })

    const skeleton = root.querySelector('[data-arqade-cta-skeleton]')
    const ready = root.querySelector('[data-arqade-cta-ready]')
    if (skeleton && ready) {
      skeleton.classList.remove('hidden')
      ready.classList.add('hidden')
    }
  },
  scrollToPiece(pieceId) {
    if (pieceId == null || pieceId === '') return
    requestAnimationFrame(() => {
      const row = this.el.querySelector(`[data-arqade-piece-id="${pieceId}"]`)
      if (row) {
        row.scrollIntoView({ block: 'center', behavior: 'smooth' })
      }
    })
  }
}

Hooks.YouTubePoster = {
  mounted() {
    const youtubeId = this.el.dataset.youtubeId
    const iframe =
      this.el.parentElement.querySelector('iframe.tiqit-yt-embed') ||
      this.el.parentElement.querySelector('iframe')
    if (!iframe || !youtubeId) return

    this.el.addEventListener('click', () => {
      this.el.classList.add('hidden')
      iframe.classList.remove('hidden')
      iframe.src = `https://www.youtube.com/embed/${youtubeId}?autoplay=1`
    })
  }
}

const playbackSaveUrl = '/playback_positions'

function bindPlaybackResume(audio, push) {
  if (audio.dataset.playbackBound === 'true') return () => {}
  audio.dataset.playbackBound = 'true'

  const token = audio.dataset.playbackToken
  const startAt = Number(audio.dataset.positionSeconds || 0)
  let lastSent = Number.isFinite(startAt) ? startAt : 0
  let lastSentAt = 0
  let restarting = false

  const root = audio.parentElement
  const cue = root && root.querySelector('[data-playback-cue]')
  const restart = root && root.querySelector('[data-playback-restart]')

  function bodyFor(reason) {
    const duration = Number.isFinite(audio.duration) ? Math.floor(audio.duration) : 0
    const position = restarting ? 0 : Math.floor(audio.currentTime || 0)
    return {
      token,
      tiqit_id: audio.dataset.tiqitId,
      content_piece_id: audio.dataset.pieceId,
      position_seconds: position,
      duration_seconds: duration,
      reason
    }
  }

  function send(reason, useBeacon) {
    if (!token) return
    const body = bodyFor(reason)
    if (reason === 'tick') {
      const now = Date.now()
      if (now - lastSentAt < 10000) return
      if (Math.abs(body.position_seconds - lastSent) < 10) return
    }
    lastSent = body.position_seconds
    lastSentAt = Date.now()

    if (useBeacon && navigator.sendBeacon) {
      const params = new URLSearchParams()
      Object.entries(body).forEach(([key, value]) => params.append(key, String(value)))
      navigator.sendBeacon(playbackSaveUrl, params)
      return
    }

    if (push) {
      push(body)
      return
    }

    fetch(playbackSaveUrl, {
      method: 'POST',
      headers: {'content-type': 'application/json', accept: 'application/json'},
      body: JSON.stringify(body),
      credentials: 'same-origin',
      keepalive: true
    }).catch(() => {})
  }

  function seekToResume() {
    if (restarting) {
      audio.currentTime = 0
      return
    }
    if (startAt >= 5) audio.currentTime = startAt
  }

  function onTime() {
    send('tick', false)
  }

  function onPause() {
    if (!audio.ended) send('pause', false)
  }

  function onEnded() {
    send('ended', false)
  }

  function onHide() {
    send('hide', true)
  }

  function onRestart(event) {
    event.preventDefault()
    restarting = true
    if (Number.isFinite(audio.duration)) audio.currentTime = 0
    if (cue) cue.remove()
    send('restart', false)
  }

  audio.addEventListener('loadedmetadata', seekToResume)
  audio.addEventListener('timeupdate', onTime)
  audio.addEventListener('pause', onPause)
  audio.addEventListener('ended', onEnded)
  window.addEventListener('pagehide', onHide)
  if (restart) restart.addEventListener('click', onRestart)
  if (audio.readyState >= 1) seekToResume()

  return function cleanup() {
    audio.removeEventListener('loadedmetadata', seekToResume)
    audio.removeEventListener('timeupdate', onTime)
    audio.removeEventListener('pause', onPause)
    audio.removeEventListener('ended', onEnded)
    window.removeEventListener('pagehide', onHide)
    if (restart) restart.removeEventListener('click', onRestart)
    send('hide', !push)
  }
}

Hooks.PlaybackResume = {
  mounted() {
    this._playbackCleanup = bindPlaybackResume(this.el, (body) => {
      this.pushEvent('save_playback_position', body)
    })
  },
  destroyed() {
    if (this._playbackCleanup) this._playbackCleanup()
  }
}

function bindStandalonePlayback() {
  if (document.querySelector('[data-phx-session], [data-phx-main]')) return
  document.querySelectorAll('audio[data-playback-token]').forEach((audio) => {
    bindPlaybackResume(audio, null)
  })
}

Hooks.Popover = {
  mounted() {
    this.triggerEl = this.el.querySelector("[data-popover-trigger]")
    this.contentEl = this.el.querySelector("[data-popover-content]")
    this.arrowEl = this.el.querySelector("[data-popover-arrow]")
    if (!this.triggerEl || !this.contentEl) return

    this.placement = this.el.dataset.placement || "bottom"
    this.triggerType = this.el.dataset.trigger || "click"
    this.offsetPx = parseInt(this.el.dataset.offset || "8", 10)
    this.shiftPadding = parseInt(this.el.getAttribute("data-shift-padding") || "8", 10) || 8
    this.positionStrategy = this.el.dataset.positionStrategy || "absolute"
    this.arrowAlign = (this.el.dataset.popoverArrowAlign || "reference").toLowerCase()
    this.flipEnabled = this.el.getAttribute("data-flip") !== "false"
    this.useFloatingSize = this.el.getAttribute("data-popover-use-floating-size") !== "false"
    this.isOpen = false
    this.cleanupAutoUpdate = null
    this._portaled = false

    this._runPosition = () => {
      return computePosition(this.triggerEl, this.contentEl, {
        strategy: this.positionStrategy,
        placement: this.placement,
        middleware: this._buildMiddleware()
      }).then(({ x, y, placement, middlewareData }) => {
        Object.assign(this.contentEl.style, { left: `${x}px`, top: `${y}px` })
        this._positionArrow(placement, middlewareData)
      })
    }

    this.show = this.show.bind(this)
    this.hide = this.hide.bind(this)
    this.toggle = this.toggle.bind(this)
    this.onClickOutside = this.onClickOutside.bind(this)
    this.onKeyDown = this.onKeyDown.bind(this)
    this._portalMarker = null

    this._onExternalCloseRequest = (ev) => {
      if (!ev.detail || ev.detail.id !== this.el.id) return
      this.hide()
    }
    window.addEventListener("qlarius:close-popover", this._onExternalCloseRequest)

    if (this.triggerType === "click") {
      this.triggerEl.addEventListener("click", this.toggle)
    } else if (this.triggerType === "hover") {
      this.triggerEl.addEventListener("mouseenter", this.show)
      this.triggerEl.addEventListener("mouseleave", this.hide)
      this.contentEl.addEventListener("mouseenter", this.show)
      this.contentEl.addEventListener("mouseleave", this.hide)
      this.triggerEl.addEventListener("focus", this.show)
      this.triggerEl.addEventListener("blur", this.hide)
    } else if (this.triggerType === "focus") {
      this.triggerEl.addEventListener("focus", this.show)
      this.triggerEl.addEventListener("blur", this.hide)
    }
  },

  /**
   * Portal fixed panels only while open. Porting on `mounted` duplicates IDs when
   * LiveView patches the hook (new DOM + old node still in `document.body`).
   */
  _portalFixedToBody() {
    if (this.positionStrategy !== "fixed" || this._portaled || !this.contentEl?.parentNode) return
    this._portalMarker = document.createComment("popover-fixed-anchor")
    this.contentEl.parentNode.insertBefore(this._portalMarker, this.contentEl)
    document.body.appendChild(this.contentEl)
    this._portaled = true
    this._syncPortaledTheme()
  },

  _resolveDataTheme(el) {
    if (!el?.closest) {
      return document.documentElement.getAttribute("data-theme") || "light"
    }
    const themed = el.closest("[data-theme]")
    return (
      themed?.getAttribute("data-theme") ||
      document.documentElement.getAttribute("data-theme") ||
      "light"
    )
  },

  _syncPortaledTheme() {
    if (!this.contentEl || !this._portaled) return
    const theme = this._resolveDataTheme(this.triggerEl)
    this.contentEl.setAttribute("data-theme", theme)
    if (this.arrowEl) this.arrowEl.setAttribute("data-theme", theme)
  },

  _restoreFixedPortal() {
    if (!this._portaled || !this.contentEl) return
    if (this._portalMarker?.parentNode) {
      this._portalMarker.parentNode.insertBefore(this.contentEl, this._portalMarker)
    }
    this._portalMarker?.remove()
    this._portalMarker = null
    this._portaled = false
  },

  _syncToggleLabels() {
    if (!this.triggerEl) return
    const a = this.triggerEl.querySelector('[data-popover-toggle-label="show"]')
    const b = this.triggerEl.querySelector('[data-popover-toggle-label="hide"]')
    if (!a || !b) return
    a.classList.toggle("hidden", this.isOpen)
    b.classList.toggle("hidden", !this.isOpen)
  },

  _buildMiddleware() {
    const p = this.shiftPadding
    // shift+size share this padding; extra top for top*+fixed. size: always maxHeight; h=0 uses small fallback
    const padding = { top: p + 32, right: p, bottom: p, left: p }
    const mw = [offset(this.offsetPx)]
    if (this.flipEnabled) mw.push(flip())
    mw.push(shift({ padding, rootBoundary: "viewport" }))
    if (this.useFloatingSize) {
      mw.push(
        size({
          apply: ({ availableWidth, availableHeight, elements }) => {
            let w = Math.max(0, availableWidth)
            const fr = this.el.getAttribute("data-floating-width-cap-frac-md")
            if (
              fr != null &&
              fr !== "" &&
              typeof window !== "undefined" &&
              window.matchMedia("(min-width: 768px)").matches
            ) {
              const frac = parseFloat(fr, 10)
              if (Number.isFinite(frac) && frac > 0) {
                // half-column cap: 80px inset from column split (tune in one place)
                const cap = Math.max(0, window.innerWidth * frac - 80)
                w = Math.min(w, cap)
              }
            }
            let h = Math.max(0, availableHeight)
            if (h === 0 && typeof window !== "undefined") {
              h = Math.max(0, Math.min(240, window.innerHeight * 0.35 - 8))
            }
            const heightCap = parseInt(this.el.dataset.floatingHeightCap, 10)
            if (heightCap > 0) h = Math.min(h, heightCap)
            if (w > 0) elements.floating.style.maxWidth = `${w}px`
            else elements.floating.style.removeProperty("max-width")
            elements.floating.style.maxHeight = `${h}px`
          },
          padding
        })
      )
    }
    if (this.arrowEl) {
      const pl = this.placement || ""
      const isTopOrBottom = /^(top|bottom)(-|$)/.test(pl)
      if (this.arrowAlign !== "end" || !isTopOrBottom) {
        mw.push(arrow({ element: this.arrowEl, padding: 4 }))
      }
    }
    return mw
  },

  _positionArrow(placement, middlewareData) {
    if (!this.arrowEl) return
    const mainSide = placement.split("-")[0]
    if (this.arrowAlign === "end" && (mainSide === "top" || mainSide === "bottom")) {
      this.arrowEl.style.top = "auto"
      this.arrowEl.style.left = "auto"
      this.arrowEl.style.right = "0.75rem"
      if (mainSide === "top") {
        this.arrowEl.style.bottom = "-4px"
        this.arrowEl.dataset.side = "bottom"
      } else {
        this.arrowEl.style.bottom = "auto"
        this.arrowEl.style.top = "-4px"
        this.arrowEl.dataset.side = "top"
      }
      return
    }
    const { x: ax, y: ay } = middlewareData.arrow || {}
    const staticSide = { top: "bottom", right: "left", bottom: "top", left: "right" }[mainSide]
    if (!staticSide) return
    Object.assign(this.arrowEl.style, {
      left: ax != null ? `${ax}px` : "",
      top: ay != null ? `${ay}px` : "",
      right: "",
      bottom: "",
      [staticSide]: "-4px"
    })
    this.arrowEl.dataset.side = staticSide
  },

  show() {
    if (this.isOpen) return
    this._portalFixedToBody()
    this.isOpen = true

    this.contentEl.classList.remove("hidden")
    requestAnimationFrame(() => {
      if (!this.isOpen) return
      this.contentEl.classList.remove("opacity-0")
      this.cleanupAutoUpdate = autoUpdate(this.triggerEl, this.contentEl, this._runPosition) // first measure after unhide
    })
    this.triggerEl.setAttribute("aria-expanded", "true")
    this._syncToggleLabels()

    if (this.triggerType === "click") {
      document.addEventListener("click", this.onClickOutside, true)
    }
    document.addEventListener("keydown", this.onKeyDown)
  },

  hide() {
    if (!this.isOpen) return
    this.isOpen = false

    this.contentEl.classList.add("opacity-0")
    this.triggerEl.setAttribute("aria-expanded", "false")
    this._syncToggleLabels()

    const duration = 150
    setTimeout(() => {
      if (!this.isOpen) {
        this.contentEl.classList.add("hidden")
        // clear only after display:none; during fade, dropped max-* reflows full height and flashes
        this.contentEl.style.removeProperty("max-width")
        this.contentEl.style.removeProperty("max-height")
        this._restoreFixedPortal()
      }
    }, duration)

    if (this.cleanupAutoUpdate) {
      this.cleanupAutoUpdate()
      this.cleanupAutoUpdate = null
    }

    document.removeEventListener("click", this.onClickOutside, true)
    document.removeEventListener("keydown", this.onKeyDown)
  },

  toggle() {
    this.isOpen ? this.hide() : this.show()
  },

  onClickOutside(e) {
    const inTriggerTree = this.el.contains(e.target)
    const inPanel = this.contentEl && this.contentEl.contains(e.target)
    if (!inTriggerTree && !inPanel) {
      this.hide()
    }
  },

  onKeyDown(e) {
    if (e.key === "Escape") {
      this.hide()
      this.triggerEl.focus()
    }
  },

  /**
   * Put a portaled panel back under the hook so LiveView patches it in place
   * (otherwise the open panel in body keeps stale content, e.g. an enabled
   * Daily gift row after the claim). Server markup also resets the open
   * classes and inline position, so keep them for `updated`.
   */
  beforeUpdate() {
    if (!this.isOpen || !this.contentEl) return
    this._openStyle = {
      content: this.contentEl.getAttribute("style"),
      arrow: this.arrowEl?.getAttribute("style") || null
    }
    this._restoreFixedPortal()
  },

  _reapplyOpenState() {
    const saved = this._openStyle
    this._openStyle = null
    if (saved?.content) this.contentEl.setAttribute("style", saved.content)
    if (saved?.arrow && this.arrowEl) this.arrowEl.setAttribute("style", saved.arrow)
    this._portalFixedToBody()
    this.contentEl.classList.remove("hidden", "opacity-0")
  },

  updated() {
    const nextContent = this.el.querySelector("[data-popover-content]")
    const nextArrow = this.el.querySelector("[data-popover-arrow]")
    if (nextContent === this.contentEl && this.isOpen) {
      this.arrowEl = nextArrow || null
      this._reapplyOpenState()
    }
    if (nextContent && nextContent !== this.contentEl) {
      if (this.cleanupAutoUpdate) {
        this.cleanupAutoUpdate()
        this.cleanupAutoUpdate = null
      }
      if (this.contentEl?.parentNode === document.body) {
        this.contentEl.remove()
      }
      this.contentEl = nextContent
      this.arrowEl = nextArrow || null
      this._portaled = false
      this._portalMarker = null
      if (this.isOpen) {
        this._portalFixedToBody()
        this.contentEl.classList.remove("hidden", "opacity-0")
        requestAnimationFrame(() => {
          if (this.isOpen) {
            this.cleanupAutoUpdate = autoUpdate(this.triggerEl, this.contentEl, this._runPosition)
          }
        })
        return
      }
    }
    if (!this.isOpen || !this.cleanupAutoUpdate) return
    this.cleanupAutoUpdate()
    requestAnimationFrame(() => {
      if (this.isOpen) {
        this.cleanupAutoUpdate = autoUpdate(this.triggerEl, this.contentEl, this._runPosition)
      }
    })
  },

  destroyed() {
    if (this._onExternalCloseRequest) {
      window.removeEventListener("qlarius:close-popover", this._onExternalCloseRequest)
      this._onExternalCloseRequest = null
    }
    if (this.cleanupAutoUpdate) {
      this.cleanupAutoUpdate()
      this.cleanupAutoUpdate = null
    }
    document.removeEventListener("click", this.onClickOutside, true)
    document.removeEventListener("keydown", this.onKeyDown)
    this._restoreFixedPortal()
    if (this.triggerType === "click") {
      this.triggerEl.removeEventListener("click", this.toggle)
    } else if (this.triggerType === "hover") {
      this.triggerEl.removeEventListener("mouseenter", this.show)
      this.triggerEl.removeEventListener("mouseleave", this.hide)
      this.contentEl.removeEventListener("mouseenter", this.show)
      this.contentEl.removeEventListener("mouseleave", this.hide)
      this.triggerEl.removeEventListener("focus", this.show)
      this.triggerEl.removeEventListener("blur", this.hide)
    } else if (this.triggerType === "focus") {
      this.triggerEl.removeEventListener("focus", this.show)
      this.triggerEl.removeEventListener("blur", this.hide)
    }
  }
}

/**
 * Wallet top-up → Sponster: fade the popover out first (Popover hook listens for
 * qlarius:close-popover), then push open-sponster-drawer so the drawer animates after.
 */
Hooks.WalletTopupOpenSponster = {
  mounted() {
    this._onClick = (e) => {
      e.stopPropagation()
      const popoverId = this.el.dataset.popoverId
      if (popoverId) {
        window.dispatchEvent(new CustomEvent("qlarius:close-popover", { detail: { id: popoverId } }))
      }
      const ms = parseInt(this.el.dataset.drawerDelayMs || "280", 10)
      this._timer = window.setTimeout(() => {
        this._timer = null
        const parentPhxId = this.el.dataset.parentPhxId
        if (parentPhxId) {
          this.pushEventTo(`#${parentPhxId}`, "open-sponster-drawer", {})
        } else {
          this.pushEvent("open-sponster-drawer", {})
        }
      }, ms)
    }
    this.el.addEventListener("click", this._onClick)
  },
  destroyed() {
    this.el.removeEventListener("click", this._onClick)
    if (this._timer) {
      window.clearTimeout(this._timer)
    }
  }
}

Hooks.VideoPlayer = {
  mounted() {
    this.video = this.el
    this.watched = false
    this.paymentCollected = this.el.dataset.paymentCollected === 'true'
    this.isReplay = this.el.dataset.isReplay === 'true'
    this.watchedOnce = this.paymentCollected
    this.lastValidTime = 0
    this.isFirstPlay = true
    
    const isPWA = window.matchMedia('(display-mode: standalone)').matches || 
                  window.navigator.standalone === true

    // Countdown stays inline. iOS draws its own play button above the page
    // whenever controls are on, so those stay off until playback.
    this.keepInline()
    this.suppressNativePlayButton()
    
    // Prevent seeking forward only on initial unpaid viewing (before first completion)
    if (!this.paymentCollected) {
      this.video.addEventListener('timeupdate', () => {
        if (!this.watchedOnce && this.video.currentTime > this.lastValidTime + 0.5) {
          this.video.currentTime = this.lastValidTime
        } else if (this.video.currentTime <= this.lastValidTime + 0.5) {
          this.lastValidTime = this.video.currentTime
        }
      })
      
      this.video.addEventListener('seeking', () => {
        if (!this.watchedOnce && this.video.currentTime > this.lastValidTime + 0.5) {
          this.video.currentTime = this.lastValidTime
        }
      })
    }
    
    // Installed app (iOS or Android): fullscreen each time playback starts,
    // including replay. Completion leaves it and returns to the page.
    if (isPWA) {
      this._enterFullscreenOnPlay = () => this.enterPlaybackFullscreen()
      this.video.addEventListener('play', this._enterFullscreenOnPlay)
    }
    
    // Countdown starts once the poster is painted, so the slide-over
    // does not count down over an empty frame.
    if (!this.isReplay) {
      this.whenPosterReady(() => this.startCountdown())
    } else {
      this.whenPosterReady(() => this.showPlayIcon())
    }
    
    this.video.addEventListener('ended', () => {
      if (!this.watched) {
        this.watched = true
        this.watchedOnce = true
        this.pushEvent('video_watched_complete', {})
      }
      
      this.exitPlaybackFullscreen()
      this.showPosterWithPlayIcon()
    })

    // Leaving fullscreen (the system player on iOS, or the element on Android)
    // can land on the last frame. Put the poster back if the ad has finished.
    this._onFullscreenExit = () => {
      if (this.inPlaybackFullscreen()) return
      if (this.video.ended || this._posterAfterExit) this.showPosterWithPlayIcon()
    }
    this.video.addEventListener('webkitendfullscreen', this._onFullscreenExit)
    document.addEventListener('fullscreenchange', this._onFullscreenExit)
    
    this.handleEvent('replay-video', () => {
      this.video.currentTime = 0
      this.watched = false
      this.hidePosterAndPlay()
    })
  },
  
  posterImage() {
    return document.getElementById('video-poster-image')
  },

  whenPosterReady(callback) {
    const img = this.posterImage()
    const badge = document.getElementById('video-countdown-display')

    const reveal = () => {
      if (this._posterSettled) return
      this._posterSettled = true
      if (badge) badge.classList.remove('opacity-0')
      callback()
    }

    // No poster, or it has already settled. `complete` with a zero width
    // is a failed image — still reveal, or the number stays invisible.
    // The iOS app can also mark a cached poster complete without a load event.
    if (!img || img.complete) {
      reveal()
      return
    }

    if (badge) badge.classList.add('opacity-0')

    img.addEventListener('load', reveal, { once: true })
    img.addEventListener('error', reveal, { once: true })

    const started = performance.now()
    const watch = () => {
      if (this._posterSettled) return
      if (img.complete || performance.now() - started > 800) {
        reveal()
        return
      }
      requestAnimationFrame(watch)
    }
    requestAnimationFrame(watch)
  },

  suppressNativePlayButton() {
    const poster = document.getElementById('video-poster-overlay')
    if (poster && poster.style.display !== 'none') this.video.controls = false
  },

  keepInline() {
    this.video.playsInline = true
    this.video.setAttribute('playsinline', '')
    this.video.setAttribute('webkit-playsinline', '')
  },

  inPlaybackFullscreen() {
    const video = this.video
    return !!(video.webkitDisplayingFullscreen || document.fullscreenElement || document.webkitFullscreenElement)
  },

  enterPlaybackFullscreen() {
    const video = this.video
    // Reloading to bring the poster back can emit a play event. That is not
    // the ad starting again.
    if (this._posterRestored) return
    if (this.inPlaybackFullscreen()) return
    if (detectIosPwa()) this.enterIosFullscreen()
    else this.enterElementFullscreen()
  },

  enterIosFullscreen() {
    const video = this.video
    if (typeof video.webkitEnterFullscreen === 'function') {
      try {
        video.webkitEnterFullscreen()
      } catch (_e) {}
      return
    }
    this.enterElementFullscreen()
  },

  enterElementFullscreen() {
    const video = this.video
    const request = video.requestFullscreen || video.webkitRequestFullscreen
    if (typeof request === 'function') request.call(video).catch(() => {})
  },

  exitPlaybackFullscreen() {
    const video = this.video
    const leave = () => {
      if (video.webkitDisplayingFullscreen && typeof video.webkitExitFullscreen === 'function') {
        video.webkitExitFullscreen()
      } else if (document.fullscreenElement && document.exitFullscreen) {
        document.exitFullscreen().catch(() => {})
      } else if (document.webkitFullscreenElement && document.webkitExitFullscreen) {
        document.webkitExitFullscreen()
      }
    }
    leave()
    requestAnimationFrame(leave)
  },

  startCountdown() {
    const countdownNumber = document.getElementById('video-countdown-number')
    const playIcon = document.getElementById('video-play-icon')
    
    if (!countdownNumber) {
      this.hidePosterAndPlay()
      return
    }
    
    let count = 3
    countdownNumber.textContent = count
    countdownNumber.classList.remove('hidden')
    if (playIcon) {
      playIcon.classList.add('hidden')
    }
    
    this.countdownInterval = setInterval(() => {
      count--
      if (count > 0) {
        countdownNumber.textContent = count
      } else {
        clearInterval(this.countdownInterval)
        this.countdownInterval = null
        this.hidePosterAndPlay()
      }
    }, 1000)
  },
  
  hidePosterAndPlay() {
    this._posterRestored = false
    this._posterAfterExit = false
    const posterOverlay = document.getElementById('video-poster-overlay')
    if (posterOverlay) {
      posterOverlay.style.display = 'none'
      posterOverlay.classList.add('pointer-events-none')
    }
    
    this.video.controls = true
    // Without playsinline, iPhone opens the system player as play() starts.
    if (detectIosPwa()) {
      this.video.playsInline = false
      this.video.removeAttribute('playsinline')
      this.video.removeAttribute('webkit-playsinline')
    }
    this.video.play().catch(() => {})
  },
  
  showPosterWithPlayIcon() {
    const posterOverlay = document.getElementById('video-poster-overlay')
    if (posterOverlay) {
      posterOverlay.style.display = ''
      posterOverlay.classList.remove('pointer-events-none')
    }
    this.showPlayIcon()
    // Flipping playsinline or reloading while the system player is up cancels
    // the exit and leaves the finished ad full screen.
    if (this.inPlaybackFullscreen()) {
      this._posterAfterExit = true
      return
    }
    this.keepInline()
    this.video.controls = false
    this.restorePosterFrame()
  },

  // The poster attribute is only shown until the first play. Reloading the
  // element puts that frame back, under the overlay, instead of the last
  // frame of the ad.
  restorePosterFrame() {
    const video = this.video
    if (!video || this._posterRestored) return
    // Wait until the system player has closed. Reloading while it is up
    // leaves the last frame in place.
    if (this.inPlaybackFullscreen()) return
    this._posterRestored = true
    try { video.pause() } catch (_e) {}
    video.load()
  },
  
  showPlayIcon() {
    const countdownNumber = document.getElementById('video-countdown-number')
    const playIcon = document.getElementById('video-play-icon')
    
    if (countdownNumber) {
      countdownNumber.classList.add('hidden')
      countdownNumber.textContent = ''
    }
    if (playIcon) {
      playIcon.classList.remove('hidden')
    }
  },
  
  updated() {
    this.paymentCollected = this.el.dataset.paymentCollected === 'true'
    this.isReplay = this.el.dataset.isReplay === 'true'
    // A re-render puts `controls` back on the tag and the iOS play button
    // covers the number again. Once the ad has finished, keep the poster up
    // across that patch.
    if (this.inPlaybackFullscreen()) return
    if (this.video.ended || this._posterRestored || this._posterAfterExit) this.showPosterWithPlayIcon()
    else this.suppressNativePlayButton()
  },
  
  destroyed() {
    this._posterSettled = true
    if (this._enterFullscreenOnPlay) {
      this.video.removeEventListener('play', this._enterFullscreenOnPlay)
    }
    if (this._onFullscreenExit) {
      this.video.removeEventListener('webkitendfullscreen', this._onFullscreenExit)
      document.removeEventListener('fullscreenchange', this._onFullscreenExit)
    }
    if (this.countdownInterval) {
      clearInterval(this.countdownInterval)
    }
  }
}

Hooks.SlideToCollect = {
  mounted() {
    console.log('=== SLIDE TO COLLECT MOUNTED ===')
    this.offerId = this.el.dataset.offerId
    this.amount = this.el.dataset.amount
    console.log('Offer ID:', this.offerId)
    console.log('Amount:', this.amount)
    
    this.countdown = 7
    this.countdownTimer = null
    this.isDragging = false
    this.startX = 0
    this.currentX = 0
    this.completed = false
    
    this.handle = document.getElementById(`${this.el.id}-handle`)
    this.slider = document.getElementById(`${this.el.id}-slider`)
    this.countdownEl = document.getElementById(`${this.el.id}-countdown`)
    this.progressBar = document.getElementById(`${this.el.id}-progress`)
    this.checkmark = document.getElementById(`${this.el.id}-checkmark`)
    this.handleArrow = document.getElementById(`${this.el.id}-handle-arrow`)
    this.handleAmount = document.getElementById(`${this.el.id}-handle-amount`)
    this.destination = document.getElementById(`${this.el.id}-destination`)
    this.message = document.getElementById(`${this.el.id}-message`)
    
    console.log('Elements found:', {
      handle: !!this.handle,
      slider: !!this.slider,
      countdownEl: !!this.countdownEl,
      progressBar: !!this.progressBar,
      checkmark: !!this.checkmark,
      handleArrow: !!this.handleArrow,
      handleAmount: !!this.handleAmount,
      destination: !!this.destination,
      message: !!this.message
    })
    
    if (!this.handle || !this.slider) {
      console.error('Missing required elements!')
      return
    }
    
    this.sliderWidth = this.slider.offsetWidth
    this.handleWidth = this.handle.offsetWidth
    this.maxDistance = this.sliderWidth - this.handleWidth - 16
    
    console.log('Slider dimensions:', {
      sliderWidth: this.sliderWidth,
      handleWidth: this.handleWidth,
      maxDistance: this.maxDistance
    })
    
    // Initialize progress bar to 100% before countdown starts
    if (this.progressBar) {
      this.progressBar.style.height = '100%'
    }
    
    this.startCountdown()
    this.setupDrag()
  },
  
  startCountdown() {
    this.countdownTimer = setInterval(() => {
      if (this.completed) {
        clearInterval(this.countdownTimer)
        return
      }
      
      this.countdown--
      if (this.countdownEl) {
        // Format as :XX (e.g., :07, :06, :05)
        const formatted = this.countdown < 10 ? `:0${this.countdown}` : `:${this.countdown}`
        this.countdownEl.textContent = formatted
      }
      
      // Progress bar goes from 100% to 0% over 6 seconds (one second faster than countdown)
      // This ensures it reaches 0% when countdown shows :00
      const progressPercent = Math.max(0, ((this.countdown - 1) / 6) * 100)
      if (this.progressBar) {
        this.progressBar.style.height = `${progressPercent}%`
      }
      
      if (this.countdown <= 0) {
        clearInterval(this.countdownTimer)
        this.handle.classList.remove('wiggle')
        this.handle.classList.add('disabled')
        this.completed = true // Prevent further dragging
        
        // Wait 1 second before starting fade animations
        setTimeout(() => {
          // Fade out the entire slider section before sending timeout event
          const sliderSection = document.getElementById('video-slider-section')
          if (sliderSection) {
            sliderSection.classList.remove('animate-fade-in')
            sliderSection.classList.add('animate-fade-out')
          }
          
          // Wait for fade-out animation to complete (500ms) before triggering timeout
          setTimeout(() => {
            this.pushEvent('video_collect_timeout', {})
          }, 500)
        }, 1000)
      }
    }, 1000)
  },
  
  setupDrag() {
    const handleMouseDown = (e) => {
      if (this.completed) return // Don't allow dragging if completed/disabled
      
      this.isDragging = true
      this.startX = e.type === 'mousedown' ? e.clientX : e.touches[0].clientX
      this.handle.style.transition = 'none'
      this.handle.classList.remove('wiggle')
      e.preventDefault()
    }
    
    const handleMouseMove = (e) => {
      if (!this.isDragging || this.completed) return
      
      const clientX = e.type === 'mousemove' ? e.clientX : e.touches[0].clientX
      const deltaX = clientX - this.startX
      this.currentX = Math.max(0, Math.min(deltaX, this.maxDistance))
      
      this.handle.style.transform = `translateX(${this.currentX}px) translateY(-50%)`
      
      if (this.currentX >= this.maxDistance * 0.9) {
        this.completeSlide()
      }
    }
    
    const handleMouseUp = () => {
      if (!this.isDragging) return
      
      this.isDragging = false
      
      // Don't reset position if slide was completed successfully
      if (!this.completed) {
        this.handle.style.transition = 'transform 0.3s ease'
        this.handle.style.transform = 'translateX(0) translateY(-50%)'
        this.handle.classList.add('wiggle')
        this.currentX = 0
      }
    }
    
    this.handle.addEventListener('mousedown', handleMouseDown)
    this.handle.addEventListener('touchstart', handleMouseDown, { passive: false })
    document.addEventListener('mousemove', handleMouseMove)
    document.addEventListener('touchmove', handleMouseMove, { passive: false })
    document.addEventListener('mouseup', handleMouseUp)
    document.addEventListener('touchend', handleMouseUp)
    
    this.cleanupListeners = () => {
      this.handle.removeEventListener('mousedown', handleMouseDown)
      this.handle.removeEventListener('touchstart', handleMouseDown)
      document.removeEventListener('mousemove', handleMouseMove)
      document.removeEventListener('touchmove', handleMouseMove)
      document.removeEventListener('mouseup', handleMouseUp)
      document.removeEventListener('touchend', handleMouseUp)
    }
  },
  
  completeSlide() {
    if (this.completed) {
      console.log('Already completed, skipping...')
      return
    }
    
    console.log('=== SLIDE COMPLETED ===')
    console.log('Offer ID:', this.offerId)
    
    this.completed = true
    this.handle.classList.remove('wiggle')
    
    if (this.countdownTimer) {
      clearInterval(this.countdownTimer)
    }
    
    // Add success styling - keep handle in final position, turn green, pulse
    this.handle.classList.add('success')
    this.slider.classList.add('success')
    if (this.progressBar) {
      this.progressBar.classList.add('success')
    }
    if (this.countdownEl) {
      this.countdownEl.classList.add('success')
    }
    if (this.checkmark) {
      this.checkmark.classList.add('success')
    }
    if (this.handleArrow) {
      this.handleArrow.classList.add('success')
    }
    if (this.handleAmount) {
      this.handleAmount.classList.add('success')
    }
    if (this.destination) {
      this.destination.classList.add('success')
    }
    if (this.message) {
      this.message.textContent = 'Amount collected to wallet.'
      this.message.classList.remove('text-base-content/60')
      this.message.classList.add('text-success')
    }
    
    // Lock the handle in final position (disable dragging)
    this.handle.style.transition = 'none'
    this.handle.style.transform = `translateX(${this.maxDistance}px) translateY(-50%)`
    
    // Send event immediately (no delay)
    console.log('Pushing collect_video_payment event...')
    this.pushEvent('collect_video_payment', { offer_id: this.offerId })
  },
  
  destroyed() {
    if (this.countdownTimer) {
      clearInterval(this.countdownTimer)
    }
    if (this.cleanupListeners) {
      this.cleanupListeners()
    }
  }
}

// Handle focus events from LiveView
window.addEventListener("phx:focus", (e) => {
  const el = document.getElementById(e.detail.id)
  if (el) {
    // Small delay to ensure DOM is updated. A search field is fixed at the
    // bottom; letting the browser scroll it into view shoves the first
    // results above the screen.
    setTimeout(() => {
      const search = el.getAttribute("role") === "searchbox"
      el.focus(search ? { preventScroll: true } : undefined)
      el.select?.()
    }, 100)
  }
})

// Handle scroll-to-top for tag list modal
window.addEventListener("phx:scroll-tag-list-to-top", () => {
  const container = document.getElementById("tag-list-scroll-container")
  if (container) {
    container.scrollTop = 0
  }
})

// Centre a tag option (one ticked from a Qai suggestion) in the modal's list.
// Scrolls the list itself, not the page, once the modal has laid out.
window.addEventListener("phx:scroll-tag-option-into-view", (event) => {
  requestAnimationFrame(() => {
    const container = document.getElementById("tag-list-scroll-container")
    const input = document.getElementById(event.detail.id)
    const row = input && input.closest("label")
    if (!container || !row) return

    const containerRect = container.getBoundingClientRect()
    const rowRect = row.getBoundingClientRect()
    container.scrollTop +=
      rowRect.top - containerRect.top - (containerRect.height - rowRect.height) / 2
  })
})

// Filtered MeFile results should start at the top. The focused search field is
// fixed at the bottom, and the browser scrolls it into view after the results
// render, which hides them. Scroll once the patch is painted, then once more
// after that browser scroll. A touch on the list cancels the follow-up.
Hooks.MeFilePanelScroll = {
  mounted() {
    this._timers = []
    this._onTouchStart = (event) => {
      if (event.target.closest && event.target.closest("#mefile-floating-toolbar")) return
      this._clearTimers()
    }
    document.addEventListener("touchstart", this._onTouchStart, { passive: true })
    this.handleEvent("scroll-mefile-tags-to-top", () => {
      this._clearTimers()
      this._scrollPanelToTop()
      requestAnimationFrame(() => this._scrollPanelToTop())
      this._timers = [100, 300].map((ms) => setTimeout(() => this._scrollPanelToTop(), ms))
    })
  },
  destroyed() {
    document.removeEventListener("touchstart", this._onTouchStart)
    this._clearTimers()
  },
  _clearTimers() {
    this._timers.forEach((id) => clearTimeout(id))
    this._timers = []
  },
  _scrollPanelToTop() {
    let el = document.getElementById("mefile-tags-display")
    while (el) {
      if (el.scrollTop !== 0) el.scrollTop = 0
      el = el.parentElement
    }
    if (window.scrollY !== 0) window.scrollTo(0, 0)
  },
}

// Extension detection for logging/debugging
const urlParams = new URLSearchParams(window.location.search)
const isExtension = urlParams.get('extension') === 'true'

if (isExtension) {
  console.log('🔌 Extension context')

  window.addEventListener("sponster:close-ext-drawer", () => {
    window.parent.postMessage("close_widget", "*")
  })
}

// Widget embeds (`<meta name="widget-socket">`) connect to `/widgets/live`,
// where `QlariusWeb.WidgetSocket` accepts a signed `widget_token` in place
// of the session cookie that cookie-blocking browsers withhold. Every other
// page keeps `/live` untouched.
const liveSocket = new LiveSocket(widgetSocketPath(), Socket, {
  longPollFallbackMs: 2500,
  params: () => {
    const params = {
      _csrf_token: csrfToken,
      extension: isExtension ? 'true' : null
    }

    if (isWidgetDocument()) {
      params.widget_token = widgetToken()
      // A stored session token carries an older page's sync id; the
      // server swaps in this page's so sibling widgets share one topic.
      const syncId = pageSyncId()
      if (syncId) params.sync_id = syncId
    }

    const bg = readPwaBackgroundPending()
    if (bg) {
      params.pwa_bg_pending = "1"
      if (bg.at != null) params.pwa_bg_at = bg.at
    }

    return params
  },
  colocatedHooks: colocatedHooks,
  hooks: Hooks
})

// Show progress bar on live navigation and form submits (skip in extension iframe - can cause reload loop)
if (!isExtension) {
  topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, 0.3)"})
  window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
  window.addEventListener("phx:page-loading-stop", _info => topbar.hide())
}

if (isExtension) {
  window.addEventListener("phx:error", (e) => console.warn('[Ext] phx:error', e.detail))
}

// Handle modal close events from server
window.addEventListener("phx:close-modal", (e) => {
  const modalId = e.detail.id
  const modal = document.getElementById(modalId)
  if (modal) {
    const event = new Event("phx-remove", { bubbles: true })
    modal.dispatchEvent(event)
  }
})

// Widget iframes: cap automatic reloads, keep the renewable session token
// the server pushes after a token-backed authed mount, and treat the host
// page's extension hint as a reason to re-probe.
installReloadGuard(liveSocket)
listenForSessionTokens(liveSocket)
listenForRefusedStoredToken()
reportWidgetHeight()
listenForParentExtensionHint(({authed}) => {
  if (authed) syncExtensionWithSessionDebounced({reset: true})
})

// connect if there are any LiveViews on the page
liveSocket.connect()
if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', bindStandalonePlayback)
} else {
  bindStandalonePlayback()
}
installPwaBackgroundTracker(liveSocket, {isExtension})

// Extension SSO: silent exchange / vault mint on Qadabra-origin loads. Runs
// alongside the anonymous connect above; a successful exchange upgrades the
// socket in place via `reconnectLiveSocket`.
startExtensionAuthBridge()

function attachLiveViewDebugLogging() {
  if (process.env.NODE_ENV !== "development") return

  const tabId = (() => {
    const key = "qlarius_lv_debug_tab_id"
    let id = sessionStorage.getItem(key)
    if (!id) {
      id = crypto.randomUUID?.() || `tab-${Date.now()}`
      sessionStorage.setItem(key, id)
    }
    return id
  })()

  window.__qlariusLvDebugTabId = tabId

  const lvDebugClient = (type, detail = {}) => {
    const payload = {
      type,
      tab_id: tabId,
      url: window.location.pathname + window.location.search,
      detail
    }

    console.info(`[LV debug] client ${type}`, detail)

    fetch("/dev/lv-debug", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-CSRF-Token": csrfToken
      },
      body: JSON.stringify(payload),
      keepalive: true
    }).catch(() => {})
  }

  window.__qlariusLvDebugClient = lvDebugClient

  lvDebugClient("tab_ready", { userAgent: navigator.userAgent.slice(0, 80) })

  window.addEventListener("phx:page-loading-start", (e) =>
    lvDebugClient("page_loading_start", e.detail || {})
  )
  window.addEventListener("phx:page-loading-stop", (e) =>
    lvDebugClient("page_loading_stop", e.detail || {})
  )
  window.addEventListener("phx:navigate", (e) => lvDebugClient("navigate", e.detail || {}))

  window.addEventListener("phx:live_reload:attached", () => lvDebugClient("live_reload", {}))

  const hookSocket = () => {
    const socket = liveSocket.socket
    if (!socket || socket.__qlariusLvDebugHooked) return
    socket.__qlariusLvDebugHooked = true

    socket.onOpen(() => lvDebugClient("socket_open", {}))
    socket.onClose((event) =>
      lvDebugClient("socket_close", {
        code: event?.code,
        reason: event?.reason,
        wasClean: event?.wasClean
      })
    )
    socket.onError((error) => lvDebugClient("socket_error", { error: String(error) }))
  }

  hookSocket()
  setTimeout(hookSocket, 0)
  setTimeout(hookSocket, 500)

  document.addEventListener("visibilitychange", () => {
    lvDebugClient("visibility", { state: document.visibilityState })
  })

  window.addEventListener("focus", () => lvDebugClient("window_focus", {}))
}

attachLiveViewDebugLogging()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// SessionSyncHooks → push_event("qadabra:reconnect-socket") when auth
// changes in another same-session LiveView (sibling widget iframes).
window.addEventListener("phx:qadabra:reconnect-socket", () => scheduleSessionSyncReconnect())

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}

import "../vendor/nexus.js"

Hooks.PushNotifications = {
  mounted() {
    this.checkCurrentDeviceSubscription()
    
    this.handleEvent("request-push-permission", async () => {
      console.log("📢 Request push permission event received")
      await this.requestPermission()
    })
    
    this.handleEvent("request-push-unsubscribe", async () => {
      console.log("📢 Request push unsubscribe event received")
      await this.unsubscribeFromPush()
    })
  },

  async checkCurrentDeviceSubscription() {
    if (!("Notification" in window) || !("serviceWorker" in navigator) || !("PushManager" in window)) {
      console.log("Push notifications not supported on this device")
      this.pushEvent("device_not_subscribed", { supported: false })
      return
    }

    try {
      const registration = await navigator.serviceWorker.ready
      const subscription = await registration.pushManager.getSubscription()
      
      const permission = Notification.permission
      console.log("Current notification permission:", permission)
      console.log("Current device subscription:", subscription ? "EXISTS" : "NONE")
      
      if (subscription && permission === "granted") {
        console.log("✅ This device is subscribed to push notifications")
        this.pushEvent("device_subscribed", { 
          endpoint: subscription.endpoint,
          subscribed: true 
        })
      } else {
        console.log("❌ This device is NOT subscribed to push notifications")
        this.pushEvent("device_not_subscribed", { 
          supported: true,
          permission: permission 
        })
      }
    } catch (error) {
      console.error("Error checking subscription:", error)
      this.pushEvent("device_not_subscribed", { supported: true })
    }
  },

  async requestPermission() {
    console.log("🔔 Requesting notification permission...")
    const permission = await Notification.requestPermission()
    console.log("📢 Permission result:", permission)
    
    if (permission === "granted") {
      console.log("✅ Permission granted, subscribing to push...")
      await this.subscribeToPush()
      this.pushEvent("permission_granted", {})
    } else {
      console.log("❌ Permission denied")
      this.pushEvent("permission_denied", {})
    }
  },

  async subscribeToPush() {
    try {
      console.log("🔄 Starting push subscription...")
      const registration = await navigator.serviceWorker.ready
      console.log("✅ Service worker ready")
      
      console.log("🔑 Fetching VAPID public key...")
      const response = await fetch("/api/push/vapid-public-key", {
        headers: {
          "x-csrf-token": document.querySelector("meta[name='csrf-token']").content
        }
      })
      const { publicKey } = await response.json()
      console.log("✅ Got VAPID public key:", publicKey.substring(0, 20) + "...")
      
      console.log("📝 Subscribing to push manager...")
      const subscription = await registration.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: this.urlBase64ToUint8Array(publicKey)
      })
      console.log("✅ Push manager subscription successful!")

      const saveResponse = await fetch("/api/push/subscribe", {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "x-csrf-token": document.querySelector("meta[name='csrf-token']").content
        },
        body: JSON.stringify({
          subscription: subscription.toJSON(),
          device_type: this.detectBrowser(),
          user_agent: navigator.userAgent
        })
      })

      console.log("💾 Subscription object:", subscription)

      if (saveResponse.ok) {
        console.log("✅ Subscribed to push notifications")
        this.pushEvent("device_subscribed", { 
          endpoint: subscription.endpoint,
          subscribed: true 
        })
      } else {
        const errorText = await saveResponse.text()
        console.error("❌ Failed to save subscription to server:", errorText)
        this.pushEvent("subscription_failed", { error: `Server error: ${errorText}` })
      }
    } catch (error) {
      console.error("❌ Failed to subscribe to push:", error)
      console.error("Error name:", error.name)
      console.error("Error message:", error.message)
      console.error("Error stack:", error.stack)
      this.pushEvent("subscription_failed", { error: error.message || error.toString() })
    }
  },

  urlBase64ToUint8Array(base64String) {
    const padding = "=".repeat((4 - base64String.length % 4) % 4)
    const base64 = (base64String + padding)
      .replace(/\-/g, "+")
      .replace(/_/g, "/")

    const rawData = window.atob(base64)
    const outputArray = new Uint8Array(rawData.length)

    for (let i = 0; i < rawData.length; ++i) {
      outputArray[i] = rawData.charCodeAt(i)
    }
    return outputArray
  },

  detectBrowser() {
    const userAgent = navigator.userAgent
    if (userAgent.includes("Firefox")) return "firefox"
    if (userAgent.includes("Chrome")) return "chrome"
    if (userAgent.includes("Safari")) return "safari"
    if (userAgent.includes("Edge")) return "edge"
    return "other"
  },

  async unsubscribeFromPush() {
    try {
      console.log("🔄 Starting push unsubscription...")
      const registration = await navigator.serviceWorker.ready
      console.log("Service worker ready")
      const subscription = await registration.pushManager.getSubscription()
      console.log("Current subscription:", subscription)
      
      if (!subscription) {
        console.log("❌ No subscription found to unsubscribe")
        this.pushEvent("unsubscribe_failed", { error: "No active subscription" })
        return
      }
      
      const endpoint = subscription.endpoint
      console.log("📝 Full endpoint:", endpoint)
      console.log("📝 Unsubscribing from endpoint:", endpoint.substring(0, 50) + "...")
      
      // Unsubscribe from the push service
      const result = await subscription.unsubscribe()
      console.log("Unsubscribe result:", result)
      
      if (result) {
        console.log("✅ Successfully unsubscribed from push service")
        console.log("✅ Sending device_unsubscribed event with endpoint:", endpoint)
        // Notify server to mark subscription as inactive
        this.pushEvent("device_unsubscribed", { endpoint: endpoint })
      } else {
        console.log("❌ Failed to unsubscribe from push service")
        this.pushEvent("unsubscribe_failed", { error: "Unsubscribe returned false" })
      }
    } catch (error) {
      console.error("❌ Failed to unsubscribe from push:", error)
      this.pushEvent("unsubscribe_failed", { error: error.message || error.toString() })
    }
  }
}

window.addEventListener("push-request-permission", () => {
  const hook = Hooks.PushNotifications
  if (hook && hook.requestPermission) {
    hook.requestPermission()
  }
})

// AuthSheet: detects whether the sheet is running inside an iframe and
// reports it to the LiveComponent so it can swap to the link-out
// interstitial instead of attempting in-place auth (which can't set
// top-frame cookies reliably). See docs/qlink_auth_refactor_plan.md §5.2.
Hooks.IframeDetect = {
  mounted() {
    // `self !== top` is true in some in-app shells (e.g. Reddit) even when
    // this document is the user's navigated page, not our embed — which
    // incorrectly forced the "open in new tab" auth interstitial.
    // `frameElement` is non-null only when this document is actually
    // loaded inside an HTML iframe.
    const inIframe = window.frameElement != null
    // Round-trip through the component so server-side rendering stays
    // authoritative — client is a hint, not a source of truth.
    this.pushEventTo(this.el, "iframe-status", { in_iframe: inIframe })
  }
}

const IAB_ESCAPE_SHOW_DELAY_MS = 1000
const IAB_ESCAPE_CLOSE_MS = 300

Hooks.InAppEscapePopover = {
  mounted() {
    try {
      if (localStorage.getItem("qlarius_iab_escape_dismissed") === "1") {
        this.pushEvent("iab_escape_client_dismissed", {})
        return
      }
    } catch (_e) {}

    this.handleEvent("iab_escape_store_dismiss", () => {
      try {
        localStorage.setItem("qlarius_iab_escape_dismissed", "1")
      } catch (_e) {}
    })

    this.backdrop = this.el.querySelector("[data-iab-escape-backdrop]")
    this.onBackdropClick = () => this.dismiss()

    if (this.backdrop) {
      this.backdrop.addEventListener("click", this.onBackdropClick)
    }

    this.dismissButtons = this.el.querySelectorAll("[data-iab-escape-dismiss]")
    this.onDismissClick = (e) => {
      e.preventDefault()
      this.dismiss()
    }
    this.dismissButtons.forEach((btn) =>
      btn.addEventListener("click", this.onDismissClick)
    )

    this.showTimer = setTimeout(() => {
      this.el.classList.add("iab-escape-popover-active")
      this.el.setAttribute("aria-hidden", "false")
      const panel = this.el.querySelector("[data-iab-escape-panel]")
      panel?.setAttribute("aria-hidden", "false")
    }, IAB_ESCAPE_SHOW_DELAY_MS)
  },

  dismiss() {
    if (this.dismissing) return
    this.dismissing = true
    clearTimeout(this.showTimer)
    this.el.classList.remove("iab-escape-popover-active")
    this.el.classList.add("iab-escape-popover-leaving")

    setTimeout(() => {
      this.pushEvent("iab_escape_dismiss", {})
    }, IAB_ESCAPE_CLOSE_MS)
  },

  destroyed() {
    clearTimeout(this.showTimer)
    if (this.backdrop && this.onBackdropClick) {
      this.backdrop.removeEventListener("click", this.onBackdropClick)
    }
    if (this.dismissButtons && this.onDismissClick) {
      this.dismissButtons.forEach((btn) =>
        btn.removeEventListener("click", this.onDismissClick)
      )
    }
  }
}

// Kept for any cached markup still referencing the old hook name.
Hooks.InAppEscapeDismissPersist = Hooks.InAppEscapePopover

// Multi-attempt iOS handoff to Safari. Meta's webviews on iOS 26.x+
// block single-shot `x-safari-https://` redirects, so we fire several
// variants in quick succession and watch the Page Visibility API. If
// the app still hasn't backgrounded after ~1500 ms we surface an
// inline hint that points the user at the webview's own "⋯ → Open in
// Browser" menu — the only 100%-reliable path on current Instagram.
//
// Android is intentionally NOT handled here; the server-side
// `intent://…;package=com.android.chrome;…` redirect still works
// reliably and doesn't need the multi-try dance.
Hooks.IabEscapeIos = {
  mounted() {
    this.clickHandler = (e) => {
      e.preventDefault()
      this.attempt()
    }
    this.el.addEventListener("click", this.clickHandler)
  },

  destroyed() {
    if (this.clickHandler) {
      this.el.removeEventListener("click", this.clickHandler)
    }
    this.cleanupVisibility()
    this.clearTimers()
  },

  attempt() {
    const url = this.el.dataset.canonicalUrl
    if (!url) return

    const stripped = url.replace(/^https?:\/\//, "")
    const xSafari = "x-safari-https://" + stripped
    const legacy = "com-apple-mobilesafari-tab:" + url

    this.escaped = false
    this.onVisibility = () => {
      if (document.hidden) this.escaped = true
    }
    document.addEventListener("visibilitychange", this.onVisibility)

    // Attempt 1 (t=0): direct href swap. Still works in older IG/FB,
    // Messenger, Threads, LinkedIn webviews.
    try { window.location.href = xSafari } catch (_e) {}

    // Attempt 2 (t=300): `window.open` variant. This briefly worked
    // around Meta's block around IG 418; some users on older app
    // versions will still land in Safari via this path.
    this.t2 = setTimeout(() => {
      if (this.escaped) return
      try { window.open(xSafari, "_blank") } catch (_e) {}
    }, 300)

    // Attempt 3 (t=700): legacy scheme for pre-iOS 17 devices.
    this.t3 = setTimeout(() => {
      if (this.escaped) return
      try { window.location.href = legacy } catch (_e) {}
    }, 700)

    // t=1500: give up and surface the manual "⋯ menu" hint. If the
    // app actually did background we skip this (user will come back
    // to the Qlink page already in Safari, no hint needed).
    this.tFail = setTimeout(() => {
      this.cleanupVisibility()
      if (this.escaped) return
      this.showFailHint()
    }, 1500)
  },

  showFailHint() {
    const id = this.el.dataset.failHintId
    if (!id) return
    const hint = document.getElementById(id)
    if (hint) hint.classList.remove("hidden")
  },

  cleanupVisibility() {
    if (this.onVisibility) {
      document.removeEventListener("visibilitychange", this.onVisibility)
      this.onVisibility = null
    }
  },

  clearTimers() {
    [this.t2, this.t3, this.tFail].forEach((t) => { if (t) clearTimeout(t) })
    this.t2 = this.t3 = this.tFail = null
  }
}

// AuthSheet: orchestrates the in-place auth completion handshake.
//
//   1. Receives `qadabra:finalize-auth` from the server with the signed
//      exchange token + CSRF token.
//   2. POSTs to /auth/finalize_session; the controller sets the session
//      cookie and returns 204.
//   3. On success, disconnects and reconnects the LiveSocket so the
//      re-mounted LV picks up `current_scope.user` and the modal
//      disappears by render condition.
//   4. 5-second watchdog: if the socket doesn't re-establish in time,
//      fall back to a full reload — graceful degradation lands the user
//      authed at the top of the page.
//
// US display `###-###-####` while typing. Server also formats, but
// LiveView will not overwrite a focused input's value on patch — this
// hook applies the mask immediately and keeps assigns in sync via
// `update_mobile` (same handler as before).
function formatUsPhoneDigits(digits) {
  const d = digits.replace(/\D/g, '').slice(0, 10)
  const len = d.length
  if (len === 0) return ''
  if (len <= 3) return d
  if (len <= 6) return d.slice(0, 3) + '-' + d.slice(3)
  return d.slice(0, 3) + '-' + d.slice(3, 6) + '-' + d.slice(6)
}

// AuthSheet code step: hold "Resend code" for a few seconds after each send so
// people don't run into the send limit. The server re-keys the button id on
// every send, so the hook remounts and the count restarts. `updated` reapplies
// the state because LiveView patches restore the server-rendered label.
Hooks.ResendCountdown = {
  mounted() {
    this.label = this.el.dataset.label || this.el.textContent.trim()
    this.left = parseInt(this.el.dataset.seconds || "30", 10)
    this.render()
    this.timer = setInterval(() => {
      this.left -= 1
      this.render()
      if (this.left <= 0) clearInterval(this.timer)
    }, 1000)
  },

  updated() {
    this.render()
  },

  render() {
    const waiting = this.left > 0
    this.el.disabled = waiting
    this.el.textContent = waiting ? `Resend in ${this.left}s` : this.label
  },

  destroyed() {
    clearInterval(this.timer)
  }
}

Hooks.AuthSheetPhone = {
  mounted() {
    this.onInput = (e) => {
      const el = e.target
      const formatted = formatUsPhoneDigits(el.value)
      if (el.value !== formatted) el.value = formatted
      const root = el.closest('[data-phx-component]')
      if (root && typeof this.pushEventTo === 'function') {
        this.pushEventTo(root, 'update_mobile', { value: formatted })
      } else {
        this.pushEvent('update_mobile', { value: formatted })
      }
    }
    this.el.addEventListener('input', this.onInput)
  },

  updated() {
    const attr = this.el.getAttribute('value')
    if (this.el !== document.activeElement && attr != null && this.el.value !== attr) {
      this.el.value = attr
    }
  },

  destroyed() {
    this.el.removeEventListener('input', this.onInput)
  }
}

// OAuth-style popup auth for iframe AuthSheet. Opens sync on click;
// blocked popups fall back to same-tab navigation. On success the popup
// posts `qadabra:auth:popup-done` and the opener reconnects LiveView
// (cookie already set on the shared Qadabra host). In a widget iframe the
// popup is told our origin so `/auth/popup_done` can also hand back a
// one-shot `widget_token` for browsers that withhold the cookie.
Hooks.AuthPopup = {
  mounted() {
    this.onClick = (e) => {
      e.preventDefault()
      let url = this.el.dataset.authUrl
      const fallback = this.el.dataset.fallbackUrl || url
      if (!url) return

      if (isWidgetDocument()) {
        try {
          const u = new URL(url, window.location.href)
          u.searchParams.set("opener_origin", window.location.origin)
          const syncId = pageSyncId()
          if (syncId) u.searchParams.set("sync_id", syncId)
          // Trusted publisher page from the tipjar embed script (`host_url`),
          // not the internal /widgets/... iframe path.
          if (!u.searchParams.get("origin_url")) {
            const hostUrl = new URLSearchParams(window.location.search).get("host_url")
            if (hostUrl) u.searchParams.set("origin_url", hostUrl)
          }
          url = u.toString()
        } catch (_e) {}
        // Still inside the click gesture: a granted Storage Access lets the
        // next reconnect carry the real cookie. Not awaited — `window.open`
        // must stay synchronous with the gesture.
        requestStorageAccess().catch(() => {})
      }

      // Do not set noopener — popup_done needs window.opener.
      const popup = window.open(url, "qadabra_auth", "popup=yes,width=480,height=720")

      if (!popup) {
        window.top ? (window.top.location.href = fallback) : (window.location.href = fallback)
        return
      }

      const onMessage = (event) => {
        if (event.data?.type !== "qadabra:auth:popup-done") return
        // Popup may be apex while the widget iframe is a subdomain.
        try {
          const host = new URL(event.origin).hostname
          const ok =
            host === "localhost" ||
            host === "qadabra.app" ||
            host.endsWith(".qadabra.app") ||
            host.endsWith(".gigalixirapp.com")
          if (!ok) return
        } catch (_e) {
          return
        }
        window.removeEventListener("message", onMessage)
        try {
          popup.close()
        } catch (_e) {}
        if (event.data.widget_token) setUpgradeToken(event.data.widget_token)
        mintTokenIntoExtension({ force: true }).finally(() => {
          reconnectLiveSocket()
        })
      }

      window.addEventListener("message", onMessage)

      const poll = setInterval(() => {
        if (!popup.closed) return
        clearInterval(poll)
        window.removeEventListener("message", onMessage)
      }, 400)
    }

    this.el.addEventListener("click", this.onClick)
  },

  destroyed() {
    this.el.removeEventListener("click", this.onClick)
  }
}

// See docs/qlink_auth_refactor_plan.md §5.9.
Hooks.ConnectPage = {
  mounted() {
    // A widget popup arrives with `opener_origin` (+ `sync_id`). Keep them
    // in this window so `/auth/popup_done` can hand the opener a
    // widget_token even after OAuth / magic-link round trips.
    try {
      const q = new URLSearchParams(window.location.search)
      const openerOrigin = q.get("opener_origin")
      if (openerOrigin) {
        sessionStorage.setItem(
          "qadabra:popup-opener",
          JSON.stringify({opener_origin: openerOrigin, sync_id: q.get("sync_id")})
        )
      }
    } catch (_e) {}

    this.handleEvent("qadabra:close-popup", () => {
      try {
        window.close()
      } catch (_e) {}
    })

    this.handleEvent("qadabra:clear-signup-intent", ({ id }) => {
      if (!id) return
      const csrf =
        document.querySelector("meta[name='csrf-token']")?.getAttribute("content") || ""
      fetch("/auth/signup_intent/cancel", {
        method: "POST",
        credentials: "same-origin",
        keepalive: true,
        headers: {
          "Content-Type": "application/x-www-form-urlencoded",
          "x-csrf-token": csrf
        },
        body: new URLSearchParams({ id })
      }).catch(() => {})
    })
  }
}

function popupDoneUrl() {
  try {
    const raw = sessionStorage.getItem("qadabra:popup-opener")
    if (!raw) return "/auth/popup_done"
    const {opener_origin, sync_id} = JSON.parse(raw)
    if (!opener_origin) return "/auth/popup_done"
    sessionStorage.removeItem("qadabra:popup-opener")
    const q = new URLSearchParams({opener_origin})
    if (sync_id) q.set("sync_id", sync_id)
    return `/auth/popup_done?${q.toString()}`
  } catch (_e) {
    return "/auth/popup_done"
  }
}

Hooks.AuthFinalize = {
  mounted() {
    this.finalizePromise = null
    this.finalizedOk = false

    this.handleEvent("qadabra:finalize-auth", ({ token, csrf_token, defer_reconnect }) => {
      const defer = Boolean(defer_reconnect)
      // Set before the fetch. The session-sync reconnect can arrive while
      // /auth/finalize_session is still in flight.
      if (defer) holdAuthReconnect()
      this.finalizePromise = this.finalize(token, csrf_token, defer)
    })

    this.handleEvent("qadabra:complete-auth-reconnect", async ({ navigate_to } = {}) => {
      if (this.finalizePromise) {
        await this.finalizePromise
      }
      if (!this.finalizedOk) return
      this.finishReconnect(navigate_to)
    })

    // Content-signup welcome: open the configured Qadabra app in a new tab,
    // then finish reconnect on this page so the origin content stays put.
    // Do not rely on tab focus. Blocked opens report back for a fallback link.
    this.handleEvent("qadabra:content-welcome-handoff", async ({ url, action } = {}) => {
      if (this.finalizePromise) {
        await this.finalizePromise
      }

      let opened = null
      if (typeof url === "string" && url.length > 0) {
        try {
          // Do not pass noopener/noreferrer as window features: browsers then
          // return null even when the tab opened, which falsely triggers the
          // blocked-open fallback. Sever opener after a successful open instead.
          opened = window.open(url, "_blank")
          if (opened) {
            try {
              opened.opener = null
            } catch (_e) {}
          }
        } catch (_e) {
          opened = null
        }
      }

      const blocked = !opened || opened.closed
      if (blocked) {
        this.pushEventTo(this.el, "welcome_handoff_blocked", { action: action || "content" })
        return
      }

      this.pushEventTo(this.el, "welcome_handoff_done", {})
    })
  },

  finishReconnect(navigateTo) {
    releaseAuthReconnect()
    if (this.el.dataset.authPopup === "true") {
      window.location.href = popupDoneUrl()
      return
    }
    if (navigateTo && typeof navigateTo === "string" && navigateTo.startsWith("/")) {
      window.location.href = navigateTo
      return
    }
    reconnectLiveSocket()
  },

  async finalize(token, csrfTokenOverride, deferReconnect = false) {
    const csrf =
      csrfTokenOverride ||
      document.querySelector("meta[name='csrf-token']")?.getAttribute("content") ||
      ""

    // Widget iframes pass the host page's shared sync id so the sign-in
    // broadcast reaches sibling widgets that never received a cookie.
    const body = { token }
    if (isWidgetDocument()) {
      const syncId = pageSyncId()
      if (syncId) body.sync_id = syncId
    }

    try {
      const res = await fetch("/auth/finalize_session", {
        method: "POST",
        credentials: "same-origin",
        headers: {
          "Content-Type": "application/json",
          "x-csrf-token": csrf,
          Accept: "application/json"
        },
        body: JSON.stringify(body)
      })

      if (res.status === 200 || res.status === 204) {
        this.finalizedOk = true
        // Cookie-blocking browsers drop the Set-Cookie inside a third-party
        // iframe; the response's one-shot widget_token carries the session
        // into the next socket connect instead.
        try {
          const payload = await res.json()
          if (payload?.widget_token) setUpgradeToken(payload.widget_token)
        } catch (_e) {
          // 204 or non-JSON body: cookie path only.
        }
        // Echo identity into the browser extension vault when present.
        try {
          await mintTokenIntoExtension({ force: true })
        } catch (_e) {
          // Extension optional; session finalize already succeeded.
        }
        if (deferReconnect) {
          return
        }
        this.finishReconnect(null)
      } else {
        let reason = res.status === 403 ? "forbidden" : "unknown"
        try {
          const body = await res.json()
          reason = body.error || reason
        } catch (_e) {
          // non-JSON body; ignore
        }
        releaseAuthReconnect()
        this.pushEventTo(this.el, "auth:finalize_failed", { reason })
      }
    } catch (err) {
      console.warn("[AuthFinalize] fetch failed", err)
      releaseAuthReconnect()
      this.pushEventTo(this.el, "auth:finalize_failed", { reason: "network" })
    }
  }
}

Hooks.QaiMessagesLink = {
  mounted() {
    this.syncHref()
  },
  updated() {
    this.syncHref()
  },
  syncHref() {
    const isAndroid = /Android/i.test(navigator.userAgent || "")
    const target = isAndroid ? this.el.dataset.androidUri : this.el.dataset.appleUri
    if (target) this.el.setAttribute("href", target)
  }
}

Hooks.QaiCopyNumber = {
  mounted() {
    this.el.addEventListener("click", async () => {
      const phone = this.el.dataset.phone || ""
      if (!phone) return
      try {
        await navigator.clipboard.writeText(phone)
        const label = this.el.querySelector("[data-copy-label]")
        if (label) {
          const prev = label.textContent
          label.textContent = "Copied!"
          window.setTimeout(() => {
            label.textContent = prev
          }, 1800)
        }
      } catch (_err) {
        // Clipboard unavailable; ignore gracefully.
      }
    })
  }
}

Hooks.TimezoneDetector = {
  mounted() {
    const timezone = Intl.DateTimeFormat().resolvedOptions().timeZone
    console.log("🌍 Detected timezone:", timezone)
    this.pushEvent("timezone_detected", { timezone })
  }
}

Hooks.MobileWalletSync = {
  mounted() {
    this.sync = () => this.pushEvent("sync_wallet_balance", {})

    this.onVisible = () => {
      if (document.visibilityState === "visible") this.sync()
    }

    this.onMessage = (event) => {
      if (event.origin !== window.location.origin) return
      if (event.data?.type === "qlarius:wallet-sync") this.sync()
    }

    document.addEventListener("visibilitychange", this.onVisible)
    window.addEventListener("focus", this.sync)
    window.addEventListener("message", this.onMessage)
  },

  destroyed() {
    if (this.onVisible) {
      document.removeEventListener("visibilitychange", this.onVisible)
    }
    window.removeEventListener("focus", this.sync)
    window.removeEventListener("message", this.onMessage)
  }
}

Hooks.WalletPulse = {
  mounted() {
    // The installed app already opens Wallet from the shell. A pill link is for
    // a browser tab or an embedded widget.
    if (this.el.tagName === "A" && this.inInstalledApp()) {
      this.el.removeAttribute("href")
      this.el.removeAttribute("target")
    }

    this.lastBalance = this.el.innerText.trim()
    this.lastBalanceNum = this.parseBalance(this.lastBalance)
    
    // Preload the coin sound (shared across all instances)
    if (!window.walletCoinSound) {
      window.walletCoinSound = new Audio('/sounds/coin-clink.wav')
      window.walletCoinSound.volume = 0.5
    }
    this.coinSound = window.walletCoinSound
  },
  
  inInstalledApp() {
    return window.matchMedia("(display-mode: standalone)").matches ||
      window.navigator.standalone === true
  },

  parseBalance(text) {
    // Strip $ and commas, convert to float
    const cleaned = text.replace(/[$,]/g, '')
    return parseFloat(cleaned) || 0
  },
  
  isSoundEnabled() {
    // Default to true if not set
    const setting = localStorage.getItem('qlarius_wallet_credit_sounds')
    return setting === null ? true : setting === 'true'
  },
  
  updated() {
    const newBalance = this.el.innerText.trim()
    const newBalanceNum = this.parseBalance(newBalance)
    
    if (newBalance !== this.lastBalance) {
      // Anon READY pill uses infinite bg pulse; `.wallet-pulse` sets `animation` and would
      // replace that shorthand after LiveView patches if we applied it here.
      const anonStrobe = this.el.classList.contains('wallet-strip-anon-focus')
      if (!anonStrobe) {
        this.el.classList.remove('wallet-pulse')
        void this.el.offsetWidth
        this.el.classList.add('wallet-pulse')
      }

      // Play coin sound only when balance increases, sounds enabled, and not recently played
      // Use a global debounce to prevent multiple components from playing simultaneously
      const now = Date.now()
      const lastPlayed = window.walletSoundLastPlayed || 0
      
      if (
        !anonStrobe &&
        newBalanceNum > this.lastBalanceNum &&
        this.isSoundEnabled() &&
        now - lastPlayed > 500
      ) {
        window.walletSoundLastPlayed = now
        this.coinSound.currentTime = 0
        this.coinSound.play().catch(() => {
          // Ignore errors (sound file missing, autoplay blocked, etc.)
        })
      }
      
      this.lastBalance = newBalance
      this.lastBalanceNum = newBalanceNum
    }
  }
}

// Generic localStorage toggle hook - works with <.local_toggle /> component
Hooks.LocalStorageToggle = {
  mounted() {
    this.storageKey = 'qlarius_' + this.el.dataset.storageKey
    this.defaultValue = this.el.dataset.default !== 'false'
    this.knob = this.el.querySelector('.toggle-knob')
    
    // Load current setting
    const stored = localStorage.getItem(this.storageKey)
    const isEnabled = stored === null ? this.defaultValue : stored === 'true'
    this.setVisualState(isEnabled)
    
    // Handle clicks
    this.el.addEventListener('click', () => {
      const newState = !this.isEnabled
      this.setVisualState(newState)
      localStorage.setItem(this.storageKey, newState)
    })
  },
  
  setVisualState(enabled) {
    this.isEnabled = enabled
    this.el.classList.toggle('bg-success', enabled)
    this.el.classList.toggle('bg-primary', !enabled)
    this.el.setAttribute('aria-checked', enabled)
    if (this.knob) {
      this.knob.classList.toggle('translate-x-6', enabled)
    }
  }
}

// Legacy hook - keep for backwards compatibility, now delegates to LocalStorageToggle pattern
Hooks.AudioAlertSettings = {
  mounted() {
    // The toggle now uses LocalStorageToggle hook directly, this is just a container
    console.log('AudioAlertSettings mounted - toggle uses LocalStorageToggle hook')
  }
}

// Registration Referral Code - reads from localStorage/cookie/CacheStorage and pushes to LiveView
Hooks.RegistrationReferralCode = {
  mounted() {
    console.log('🎯 RegistrationReferralCode hook mounted')
    this.referralPushed = false
    
    const storedCode = getStoredReferralCode()
    console.log('🎯 Checking storage for referral code:', storedCode || '(none found)')
    
    if (storedCode) {
      this.pushReferralToLiveView(storedCode)
    } else {
      // Try Cache Storage (shared on iOS between Safari and PWA)
      this.tryLoadFromCacheStorage()
    }
    
    // Also listen for the event from root script's Cache Storage load
    window.addEventListener('referral-code-loaded', (e) => {
      if (e.detail && !this.referralPushed) {
        console.log('🎯 Got referral from Cache Storage event:', e.detail)
        this.pushReferralToLiveView(e.detail)
      }
    }, { once: true })
  },
  
  pushReferralToLiveView(code) {
    if (this.referralPushed) return
    this.referralPushed = true
    setTimeout(() => {
      console.log('🎯 Pushing referral code to LiveView:', code)
      this.pushEvent("referral_code_from_storage", { code: code })
    }, 100)
  },
  
  tryLoadFromCacheStorage() {
    if ('serviceWorker' in navigator) {
      navigator.serviceWorker.ready.then(() => {
        fetch(REFERRAL_ENDPOINT).then(r => r.json()).then(data => {
          if (data.referral_code && !this.referralPushed) {
            console.log('🎯 Loaded referral from Cache Storage:', data.referral_code)
            storeReferralCode(data.referral_code)
            this.pushReferralToLiveView(data.referral_code)
          }
        }).catch(() => {})
      })
    }
  },
  
  getStoredReferralCode
}

// Date Input - 3-field MM/DD/YYYY with auto-advance and validation
Hooks.DateInput = {
  mounted() {
    this.fields = this.el.querySelectorAll('.date-field')
    this.monthField = this.el.querySelector('[data-field="month"]')
    this.dayField = this.el.querySelector('[data-field="day"]')
    this.yearField = this.el.querySelector('[data-field="year"]')
    this.updateEvent = this.el.dataset.updateEvent || 'update_birthdate'
    this.minAge = parseInt(this.el.dataset.minAge) || 16
    
    // Field order for navigation
    this.fieldOrder = [this.monthField, this.dayField, this.yearField]
    this.fieldLengths = { month: 2, day: 2, year: 4 }
    
    this.fields.forEach((field, index) => {
      const fieldName = field.dataset.field
      const maxLen = this.fieldLengths[fieldName]
      
      // Handle input
      field.addEventListener('input', (e) => {
        let value = e.target.value.replace(/\D/g, '')
        
        // Validate first digit based on field
        if (value.length >= 1) {
          const firstDigit = parseInt(value[0])
          if (fieldName === 'month' && firstDigit > 1) {
            value = ''
          } else if (fieldName === 'day' && firstDigit > 3) {
            value = ''
          } else if (fieldName === 'year' && firstDigit !== 1 && firstDigit !== 2) {
            value = ''
          }
        }
        
        // Validate second digit for month (01-12)
        if (fieldName === 'month' && value.length >= 2) {
          const monthNum = parseInt(value.slice(0, 2))
          if (monthNum < 1 || monthNum > 12) {
            value = value[0] // Keep first digit, remove invalid second
          }
        }
        
        // Validate second digit for day (01-31)
        if (fieldName === 'day' && value.length >= 2) {
          const dayNum = parseInt(value.slice(0, 2))
          if (dayNum < 1 || dayNum > 31) {
            value = value[0]
          }
        }
        
        // Truncate to max length
        value = value.slice(0, maxLen)
        e.target.value = value
        
        // Auto-advance when field is complete
        if (value.length === maxLen && index < this.fieldOrder.length - 1) {
          this.fieldOrder[index + 1].focus()
        }
        
        this.pushUpdate()
      })
      
      // Handle backspace navigation
      field.addEventListener('keydown', (e) => {
        if (e.key === 'Backspace' && e.target.value === '' && index > 0) {
          e.preventDefault()
          const prevField = this.fieldOrder[index - 1]
          prevField.focus()
          // Select the content so next backspace clears it
          prevField.select()
        }
      })
      
      // Select all on focus
      field.addEventListener('focus', (e) => {
        if (e.target.value) {
          e.target.select()
        }
      })
    })
    
    // Focus month field on mount
    this.monthField.focus()
  },
  
  pushUpdate() {
    const month = this.monthField.value
    const day = this.dayField.value
    const year = this.yearField.value

    this.pushTargeted(this.updateEvent, {
      month: month,
      day: day,
      year: year
    })
  },

  // Route to the nearest LiveComponent if embedded in one; otherwise
  // fall through to the root LiveView. Mirrors OTPInput so this hook
  // can be reused from AuthSheet (component) without a parent forward.
  pushTargeted(event, payload) {
    const component = this.el.closest('[data-phx-component]')
    if (component) {
      this.pushEventTo(component, event, payload)
    } else {
      this.pushEvent(event, payload)
    }
  },
  
  // Sync with server state
  updated() {
    // Fields are already bound to server values via value attribute
  }
}

// OTP Input - Single input with visual slots (inspired by input-otp library)
// Uses one real input for reliability - handles paste, autofill, keyboard naturally
Hooks.OTPInput = {
  mounted() {
    this.input = this.el.querySelector('.otp-input')
    this.slots = this.el.querySelectorAll('.otp-slot')
    this.length = parseInt(this.el.dataset.length, 10) || 6
    this.widgetTheme = this.el.dataset.widgetTheme === 'true'
    this.ringActive = this.widgetTheme ? 'ring-widget-700' : 'ring-primary'

    // Get configurable event names from data attributes
    this.verifyEvent = this.el.dataset.verifyEvent || 'verify_code'
    this.updateEvent = this.el.dataset.updateEvent || 'update_verification_code'
    
    // Handle input changes
    this.input.addEventListener('input', (e) => {
      // Strip non-digits and limit to the slot count
      let value = e.target.value.replace(/\D/g, '').slice(0, this.length)
      e.target.value = value
      
      // Update visual slots
      this.updateSlots(value)
      
      // Route to the nearest LiveComponent if embedded in one; otherwise
      // fall through to the root LiveView. Lets this hook be reused from
      // AuthSheet (component) without forcing the parent LV to forward.
      this.pushTargeted(this.updateEvent, { verification_code: value })
      
      // Auto-submit when complete
      if (value.length === this.length) {
        this.pushTargeted(this.verifyEvent, { code: value })
      }
    })
    
    // Handle focus - highlight active slot
    this.input.addEventListener('focus', () => {
      this.updateActiveSlot()
    })
    
    this.input.addEventListener('blur', () => {
      this.clearSlotRings()
    })
    
    // Update active slot on selection change
    this.input.addEventListener('keyup', () => this.updateActiveSlot())
    this.input.addEventListener('click', () => this.updateActiveSlot())
    
    // No auto-focus by default - user tap triggers SMS autofill reliably, and
    // the pulsing first slot draws attention to tap. Opt-in callers (gift
    // Claim PIN) focus after the modal's own focus_first has run.
    if (this.el.dataset.autofocus === 'true') {
      setTimeout(() => {
        if (this.el.isConnected) this.input.focus({ preventScroll: true })
      }, 50)
    }
  },
  
  pushTargeted(event, payload) {
    const component = this.el.closest('[data-phx-component]')
    if (component) {
      this.pushEventTo(component, event, payload)
    } else {
      this.pushEvent(event, payload)
    }
  },

  updateSlots(value) {
    const chars = value.split('')
    this.slots.forEach((slot, i) => {
      slot.textContent = chars[i] || ''
    })
    this.updateActiveSlot()
  },
  
  clearSlotRings() {
    this.slots.forEach(slot =>
      slot.classList.remove('ring-2', 'ring-primary', 'ring-widget-700')
    )
  },

  updateActiveSlot() {
    const pos = Math.min(this.input.value.length, this.length - 1)
    this.slots.forEach((slot, i) => {
      if (i === pos && document.activeElement === this.input) {
        slot.classList.add('ring-2', this.ringActive)
      } else {
        slot.classList.remove('ring-2', 'ring-primary', 'ring-widget-700')
      }
    })
  },
  
  // Handle server-side updates (e.g., clear on error)
  updated() {
    this.widgetTheme = this.el.dataset.widgetTheme === 'true'
    this.ringActive = this.widgetTheme ? 'ring-widget-700' : 'ring-primary'

    const serverValue = this.el.dataset.value || ''
    if (this.input.value !== serverValue) {
      this.input.value = serverValue
      this.updateSlots(serverValue)
      if (serverValue === '') {
        this.input.focus()
      }
    }
  }
}

// Register service worker for PWA — never for third-party widget embeds.
// Safari third-party iframes often fall back to LiveView longpoll; a
// controlling SW that mediates those fetches causes mount/reconnect loops.
// NOTE (2026-05-28): We intentionally avoid forced SW takeover/reload here.
// The previous flow (auto skipWaiting + controllerchange -> reload + eager update checks)
// caused periodic LiveView remounts without user interaction.
const isWidgetEmbedPath = window.location.pathname.startsWith("/widgets/")
const isEmbeddedIframe = (() => {
  try {
    return window.self !== window.top
  } catch (_e) {
    // Cross-origin parent access can throw; treat as embedded.
    return true
  }
})()

if (
  "serviceWorker" in navigator &&
  !isExtension &&
  !isEmbeddedIframe &&
  !isWidgetEmbedPath
) {
  const registerPwaServiceWorker = () => {
    navigator.serviceWorker.register("/service-worker.js")
      .then((registration) => {
        console.log("✅ Service Worker registered:", registration.scope)
      })
      .catch((error) => {
        console.error("❌ Service Worker registration failed:", error)
      })
  }

  window.addEventListener("load", registerPwaServiceWorker)
} else if (isExtension) {
  console.log("🚫 Service Worker disabled in extension context (skip register; do NOT unregister - unregister can trigger reload loop)")
} else if (isEmbeddedIframe || isWidgetEmbedPath) {
  console.log("🚫 Service Worker skipped for widget / iframe embed")
} else {
  console.warn("❌ Service Worker not supported in this browser")
}

