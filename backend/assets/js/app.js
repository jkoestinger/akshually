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
import {hooks as colocatedHooks} from "phoenix-colocated/akshually"
import {MermaidDiagrams} from "./mermaid_diagrams"
import topbar from "../vendor/topbar"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, MermaidDiagrams},
  // A click on a line says whether Shift was held, which extends the picked range.
  metadata: {click: (event, _element) => ({shiftKey: event.shiftKey})},
})

// Show the Loading bar on live navigation and form submits, in the theme's primary colour and
// with no shadow. topbar paints on a canvas, which can't resolve var(), so the colour is read
// from the active theme, and each time the bar is shown: the theme follows the OS, which can
// change while the Window is open.
topbar.config({shadowBlur: 0})
window.addEventListener("phx:page-loading-start", _info => {
  const primary = getComputedStyle(document.documentElement).getPropertyValue("--color-primary").trim()
  topbar.config({barColors: {0: primary}})
  topbar.show(300)
})
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// A link in a Rendered view or in a Comment (drawn from markdown, and Forge comments are
// untrusted) is shown, not followed: it would take the whole Window away from the Session.
// (Opening it in the browser is the shell's job.)
document.addEventListener("click", event => {
  if (event.target.closest && event.target.closest(".rendered a, .markdown a")) event.preventDefault()
})

// Jumping from a Walkthrough diff pointer switches to the Diff view and scrolls to the target file or line.
window.addEventListener("phx:scroll_to_diff", ({detail: {path, side, line}}) => {
  requestAnimationFrame(() => {
    const section = [...document.querySelectorAll("[data-file]")].find(el => el.dataset.file === path)
    if (!section) return
    const target = section.querySelector(`[data-side="${side}"][data-line="${line}"]`) || section
    target.scrollIntoView({block: "center"})
  })
})

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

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
    window.addEventListener("keyup", _e => keyDown = null)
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

