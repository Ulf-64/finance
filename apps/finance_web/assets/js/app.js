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
import {hooks as colocatedHooks} from "phoenix-colocated/finance_web"
import topbar from "../vendor/topbar"

// Screen lock: after a period of inactivity, or when the tab stayed hidden
// (minimized window, screen saver, system lock) for a while, the session is
// marked as locked and the browser opens the lock page. The flag lives in the
// session, so every further request is answered with the lock page.
const sessionLockActivityEvents = ["mousemove", "mousedown", "keydown", "wheel", "touchstart", "scroll"]
const sessionLockHiddenGraceMs = 30_000

const Hooks = {
  // SmartPaste on the transfer form: the button reads the clipboard and sends
  // the text to the server, which extracts recipient, IBAN, BIC, amount and
  // remittance. Where the browser denies clipboard access, ⌘V/Ctrl+V outside
  // a text field does the same via the paste event.
  SmartPaste: {
    mounted() {
      this.el.addEventListener("click", () => {
        if (!navigator.clipboard?.readText) return this.pushEvent("smart-paste-denied", {})
        navigator.clipboard.readText()
          .then(text => this.pushEvent("smart-paste", {text}))
          .catch(() => this.pushEvent("smart-paste-denied", {}))
      })

      this.onPaste = (event) => {
        if (event.target.closest("input, textarea, select, [contenteditable]")) return
        const text = event.clipboardData?.getData("text/plain")
        if (!text) return
        event.preventDefault()
        this.pushEvent("smart-paste", {text})
      }
      document.addEventListener("paste", this.onPaste)
    },
    destroyed() {
      document.removeEventListener("paste", this.onPaste)
    }
  },

  // Global keyboard shortcuts, read from the rows (`data-hotkey`, alternatives
  // separated by "|") of the help dialog in `Layouts.app`. Ignored while
  // typing, with modifier keys and while another dialog is open. Actions
  // targeting another page (`data-path`) navigate there first and run once the
  // new page's hook has mounted. `data-list` rows drive the transaction list
  // and its details column and only act on /transactions.
  Hotkeys: {
    mounted() {
      this.prefix = null
      const pending = sessionStorage.getItem("finance:hotkey")
      sessionStorage.removeItem("finance:hotkey")
      const entry = pending && this.find(combos => combos.includes(pending))
      if (entry) this.run(entry)

      this.onKeyDown = (event) => {
        if (event.defaultPrevented || event.metaKey || event.ctrlKey || event.altKey) return
        if (event.target.closest("input, textarea, select, [contenteditable]")) return
        if (document.querySelector("dialog[open]:not(#hotkeys)")) return

        const combo = this.prefix ? `${this.prefix} ${event.key}` : event.key
        this.prefix = null
        clearTimeout(this.prefixTimer)

        const entry = this.find(combos => combos.includes(combo))
        if (entry) {
          // Unhandled keys (e.g. arrows outside the list) keep their default.
          if (this.run(entry) !== false) event.preventDefault()
        } else if (this.find(combos => combos.some(c => c.startsWith(`${combo} `)))) {
          this.prefix = combo
          this.prefixTimer = setTimeout(() => this.prefix = null, 1500)
        }
      }
      window.addEventListener("keydown", this.onKeyDown)
    },
    destroyed() {
      window.removeEventListener("keydown", this.onKeyDown)
      clearTimeout(this.prefixTimer)
    },
    find(test) {
      return [...this.el.querySelectorAll("[data-hotkey]")]
        .find(entry => test(entry.dataset.hotkey.split("|")))
    },
    run(entry) {
      const {navigate, path, focus, click, push, help, list, hotkey} = entry.dataset
      if (help) return this.el.open ? this.el.close() : this.el.showModal()
      if (list) return this.listAction(list)
      if (this.el.open) this.el.close()
      if (navigate) return this.js().navigate(navigate)
      if (push) return this.pushEvent(push, {})

      const target = document.getElementById(focus || click)
      if (target) return focus ? target.focus() : target.click()
      if (path && window.location.pathname !== path) {
        sessionStorage.setItem("finance:hotkey", hotkey)
        this.js().navigate(path)
      }
    },
    // Returns false when the action does not apply, so the key keeps its
    // default (arrows scroll other pages).
    listAction(action) {
      const list = document.getElementById("transactions")
      if (!list || this.el.open) return false
      const id = document.getElementById("transaction-details")?.dataset.id

      if (action === "next" || action === "prev") {
        const rows = [...list.querySelectorAll(":scope > [data-id]")]
        const index = rows.findIndex(row => row.dataset.id === id)
        const step = action === "next" ? 1 : -1
        const row = index < 0 ? rows[0] : rows[Math.min(Math.max(index + step, 0), rows.length - 1)]
        if (!row) return false

        const button = document.getElementById(`open-${row.dataset.id}`)
        // The focused row button reopens the details with Enter after Escape.
        button.focus({preventScroll: true})
        row.scrollIntoView({block: "nearest"})
        if (row.dataset.id !== id) button.click()
        return true
      }

      const ids = {
        category: ["group-select"],
        tags: ["edit-tags"],
        note: ["add-note", "edit-note"],
        split: ["split"]
      }[action] || []
      const target = id && ids.map(prefix => document.getElementById(`${prefix}-${id}`)).find(Boolean)
      if (!target) return false

      if (target.tagName === "SELECT") {
        // Leave the select after a choice so j/k move on right away.
        target.addEventListener("change", () => target.blur(), {once: true})
        target.focus()
        try { target.showPicker() } catch (_error) { /* not supported: focus only */ }
      } else {
        target.click()
      }
      return true
    }
  },

  // Marks the first row of every booking day in a stream (`data-day` on each
  // row) with `data-day-start`, which reveals that row's day heading. Done in
  // the browser because only the DOM knows the order across "load more"
  // pages and live inserts; rows keep the attribute across patches via
  // `JS.ignore_attributes`.
  DayHeaders: {
    mounted() {
      this.mark()
      this.observer = new MutationObserver(() => this.mark())
      this.observer.observe(this.el, {childList: true})
    },
    updated() { this.mark() },
    destroyed() { this.observer.disconnect() },
    mark() {
      let previous = null
      for (const row of this.el.querySelectorAll(":scope > [data-day]")) {
        row.toggleAttribute("data-day-start", row.dataset.day !== previous)
        previous = row.dataset.day
      }
    }
  },

  // Keeps a scroll container pinned to its end (newest log lines) on load
  // and after every server update.
  ScrollToBottom: {
    mounted() { this.el.scrollTop = this.el.scrollHeight },
    updated() { this.el.scrollTop = this.el.scrollHeight }
  },

  SessionLock: {
    mounted() {
      const timeout = Number(this.el.dataset.timeout)
      this.timeoutMs = Number.isFinite(timeout) && timeout > 0 ? timeout : null
      // Both switches live in the user settings; the server omits the element
      // entirely when both are off.
      this.lockOnHidden = this.el.dataset.lockOnHidden !== "false"
      this.lastActivityAt = Date.now()
      this.awaySince = null
      this.locking = false

      this.markActivity = () => { this.lastActivityAt = Date.now() }

      // "Away" covers a hidden tab (minimized window, mobile background) and an
      // unfocused window (another app, screen saver, system lock). Browsers do
      // not expose screen saver or system lock directly; both show up as one of
      // these signals.
      this.isAway = () => this.lockOnHidden && (document.hidden || !document.hasFocus())

      this.onAwayChange = () => {
        if (this.isAway()) {
          this.awaySince = this.awaySince || Date.now()
        } else if (this.awaySince) {
          const awayFor = Date.now() - this.awaySince
          this.awaySince = null
          this.lastActivityAt = Date.now()
          if (awayFor >= sessionLockHiddenGraceMs) this.lock()
        }
      }

      sessionLockActivityEvents.forEach((event) =>
        window.addEventListener(event, this.markActivity, {passive: true})
      )
      document.addEventListener("visibilitychange", this.onAwayChange)
      window.addEventListener("blur", this.onAwayChange)
      window.addEventListener("focus", this.onAwayChange)

      // Poll instead of scheduling a timeout: browsers throttle timers while a
      // tab is hidden, so the event handlers above are the primary trigger.
      this.interval = window.setInterval(() => {
        if (this.isAway()) {
          this.awaySince = this.awaySince || Date.now()
          if (Date.now() - this.awaySince >= sessionLockHiddenGraceMs) this.lock()
        } else if (this.timeoutMs && Date.now() - this.lastActivityAt >= this.timeoutMs) {
          this.lock()
        }
      }, 1000)
    },

    destroyed() {
      window.clearInterval(this.interval)
      sessionLockActivityEvents.forEach((event) =>
        window.removeEventListener(event, this.markActivity)
      )
      document.removeEventListener("visibilitychange", this.onAwayChange)
      window.removeEventListener("blur", this.onAwayChange)
      window.removeEventListener("focus", this.onAwayChange)
    },

    lock() {
      if (this.locking) return
      this.locking = true

      const returnTo = window.location.pathname + window.location.search
      const body = new URLSearchParams({return_to: returnTo})

      fetch("/users/session-lock", {
        method: "POST",
        headers: {
          "content-type": "application/x-www-form-urlencoded",
          "x-csrf-token": csrfToken
        },
        body,
        credentials: "same-origin"
      })
        .then((response) => {
          if (response.ok) {
            // Blank the page first, so a back/forward cache snapshot of it
            // shows no data.
            document.documentElement.style.visibility = "hidden"
            window.location.assign("/users/locked")
          } else {
            this.locking = false
          }
        })
        .catch(() => { this.locking = false })
    }
  },

  // Groups an entered IBAN into blocks of four while typing. Digits only (a
  // BLZ) are left as they are. The caret keeps its position relative to the
  // characters, not to the inserted spaces.
  IbanFormat: {
    mounted() {
      this.el.addEventListener("input", () => {
        const caret = this.el.selectionStart
        const charsBeforeCaret = this.el.value.slice(0, caret).replace(/\s/g, "").length
        const cleaned = this.el.value.replace(/\s/g, "").toUpperCase()

        if (!/^[A-Z]/.test(cleaned)) {
          this.el.value = cleaned
          return
        }

        this.el.value = cleaned.replace(/(.{4})/g, "$1 ").trimEnd()

        let seen = 0
        let position = this.el.value.length

        for (let i = 0; i < this.el.value.length; i++) {
          if (seen === charsBeforeCaret) {
            position = i
            break
          }
          if (this.el.value[i] !== " ") seen++
        }

        this.el.setSelectionRange(position, position)
      })
    }
  },

  // Right-click menu for the rows (data-id) of the list named in data-target.
  // The server renders the menu (#tx-context-menu) into this element; the
  // hook reports the row and pointer position, keeps the menu on screen and
  // closes it on outside clicks, Escape, scrolling and resizing.
  RowContextMenu: {
    mounted() {
      this.onContextMenu = (event) => {
        const list = document.getElementById(this.el.dataset.target)
        const row = event.target.closest("[data-id]")
        if (!list || !row || !list.contains(row)) return this.close()

        event.preventDefault()
        this.pushEvent("open_context_menu", {id: row.dataset.id, x: event.clientX, y: event.clientY})
      }
      this.onPointerDown = (event) => {
        // Right-clicks are handled by onContextMenu and reopen the menu.
        if (event.button !== 2 && !this.el.contains(event.target)) this.close()
      }
      // Captured on window so Escape does not also close the details column.
      this.onKeyDown = (event) => {
        if (event.key === "Escape" && this.menu()) {
          event.stopPropagation()
          this.close()
        }
      }
      this.onScroll = (event) => { if (!this.el.contains(event.target)) this.close() }
      this.onResize = () => this.close()
      this.onToggle = () => this.fit()

      document.addEventListener("contextmenu", this.onContextMenu)
      document.addEventListener("pointerdown", this.onPointerDown)
      window.addEventListener("keydown", this.onKeyDown, true)
      window.addEventListener("scroll", this.onScroll, true)
      window.addEventListener("resize", this.onResize)
      // Opening a submenu (<details>) makes the menu taller.
      this.el.addEventListener("toggle", this.onToggle, true)
    },
    updated() { this.fit() },
    destroyed() {
      document.removeEventListener("contextmenu", this.onContextMenu)
      document.removeEventListener("pointerdown", this.onPointerDown)
      window.removeEventListener("keydown", this.onKeyDown, true)
      window.removeEventListener("scroll", this.onScroll, true)
      window.removeEventListener("resize", this.onResize)
    },
    menu() { return this.el.querySelector("#tx-context-menu") },
    close() { if (this.menu()) this.pushEvent("close_context_menu", {}) },
    // Moves the menu back inside the viewport near the right and bottom edges.
    fit() {
      const menu = this.menu()
      if (!menu) return
      const {left, top, width, height} = menu.getBoundingClientRect()
      menu.style.left = `${Math.max(8, Math.min(left, window.innerWidth - width - 8))}px`
      menu.style.top = `${Math.max(8, Math.min(top, window.innerHeight - height - 8))}px`
    }
  },

  // LiveView has no native dblclick binding. The element names the event to
  // push and carries the record id in data-id.
  DoubleClick: {
    mounted() {
      this.el.addEventListener("dblclick", (event) => {
        if (event.target.closest("a, button")) return
        this.pushEvent(this.el.dataset.event || "double-click", {id: this.el.dataset.id})
      })
    }
  }
}

// A page restored from the back/forward cache (browser back button) skips the
// server, so a locked session would show stale data. Reload it instead; the
// server then answers with the lock page.
window.addEventListener("pageshow", (event) => {
  if (event.persisted && document.getElementById("session-lock")) {
    document.documentElement.style.visibility = "hidden"
    window.location.reload()
  }
})

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, ...Hooks},
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// Print buttons (`<.print_button>`) dispatch this event. iOS silently ignores
// window.print() in home-screen web apps (`navigator.standalone`), so there
// the button's hint dialog offers to open the page in Safari instead.
// Context-menu "… kopieren" entries: <button phx-click={JS.dispatch("finance:copy", detail: %{text: …})}>.
window.addEventListener("finance:copy", event => {
  navigator.clipboard.writeText(event.detail.text)
})

window.addEventListener("finance:print", event => {
  const hint = navigator.standalone && document.getElementById(`${event.target.id}-hint`)

  if (hint) {
    hint.querySelector("a").href = window.location.href
    hint.showModal()
  } else {
    window.print()
  }
})

// Always print on the light theme: dark surfaces waste toner and browsers
// drop background colors anyway, which would leave light text on white.
let themeBeforePrint = null
window.addEventListener("beforeprint", () => {
  themeBeforePrint = document.documentElement.getAttribute("data-theme")
  document.documentElement.setAttribute("data-theme", "light")
})
window.addEventListener("afterprint", () => {
  if (themeBeforePrint) {
    document.documentElement.setAttribute("data-theme", themeBeforePrint)
  } else {
    document.documentElement.removeAttribute("data-theme")
  }
})

// Register the service worker so the app is installable as a PWA.
if ("serviceWorker" in navigator) {
  window.addEventListener("load", () => navigator.serviceWorker.register("/sw.js"))
}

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

