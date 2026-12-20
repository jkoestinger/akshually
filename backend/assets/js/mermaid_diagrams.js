import "mermaid"

// Disable auto-rendering on DOMContentLoaded: Mermaid diagrams are rendered explicitly
// by the MermaidDiagrams LiveView hook inside Walkthrough Step bodies only.
if (globalThis.mermaid) {
  globalThis.mermaid.initialize({startOnLoad: false, securityLevel: "strict"})
}

let renderSequence = 0

function activeTheme() {
  return document.documentElement.getAttribute("data-theme") === "dark" ? "dark" : "default"
}

function buildDiagramFrame(pre, code) {
  const source = code.textContent || ""

  const frame = document.createElement("div")
  frame.className = "mermaid-diagram rounded-box border border-base-300 bg-base-200"
  frame.dataset.mermaidDiagram = ""
  frame.dataset.mermaidState = "diagram"

  const header = document.createElement("div")
  header.className = "flex items-center justify-between gap-2 border-b border-base-300 px-3 py-1"

  const label = document.createElement("span")
  label.className = "text-xs font-semibold text-base-content/70"
  label.textContent = "Mermaid"

  const toggleBtn = document.createElement("button")
  toggleBtn.type = "button"
  toggleBtn.className = "btn btn-ghost btn-xs"
  toggleBtn.dataset.mermaidToggle = ""
  toggleBtn.setAttribute("aria-pressed", "false")
  toggleBtn.textContent = "Source"

  header.append(label, toggleBtn)

  const errorBanner = document.createElement("div")
  errorBanner.setAttribute("role", "alert")
  errorBanner.className = "alert alert-error hidden rounded-none border-b border-base-300"
  errorBanner.dataset.mermaidError = ""

  const errorText = document.createElement("span")
  errorText.className = "font-mono text-xs break-words"
  errorBanner.append(errorText)

  const viewport = document.createElement("div")
  viewport.className = "mermaid-viewport overflow-x-auto bg-base-100 p-3 rounded-b-box"
  viewport.dataset.mermaidOutput = ""

  const sourceContainer = document.createElement("div")
  sourceContainer.className = "mermaid-source hidden p-2"
  sourceContainer.dataset.mermaidSource = ""

  pre.replaceWith(frame)
  sourceContainer.append(pre)
  frame.append(header, errorBanner, viewport, sourceContainer)

  const item = {
    source,
    mode: "diagram",
    frame,
    toggleBtn,
    errorBanner,
    errorText,
    viewport,
    sourceContainer,
  }

  toggleBtn.addEventListener("click", () => {
    item.mode = item.mode === "diagram" ? "source" : "diagram"
    applyMode(item)
  })

  return item
}

function applyMode(item) {
  const showSource = item.mode === "source"
  item.viewport.classList.toggle("hidden", showSource)
  item.sourceContainer.classList.toggle("hidden", !showSource)
  item.toggleBtn.textContent = showSource ? "Diagram" : "Source"
  item.toggleBtn.setAttribute("aria-pressed", String(showSource))
  item.frame.dataset.mermaidState = item.mode
}

function applyError(item, err) {
  item.viewport.innerHTML = ""
  item.viewport.classList.add("hidden")
  item.errorText.textContent = err && err.message ? err.message : String(err)
  item.errorBanner.classList.remove("hidden")
  item.toggleBtn.classList.add("hidden")
  item.sourceContainer.classList.remove("hidden")
  item.frame.dataset.mermaidState = "error"
}

export const MermaidDiagrams = {
  mounted() {
    this._destroyed = false
    this._generation = 0
    this._diagrams = []
    this._lastTheme = activeTheme()
    this._observer = null

    this._collectBlocks()
    if (this._diagrams.length === 0) return

    this._observer = new MutationObserver(() => {
      const nextTheme = activeTheme()
      if (nextTheme === this._lastTheme) return
      this._lastTheme = nextTheme
      this._renderAll()
    })
    this._observer.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ["data-theme"],
    })

    this._renderAll()
  },

  updated() {
    const before = this._diagrams.length
    this._collectBlocks()
    if (this._diagrams.length > before) {
      this._renderAll()
    }
  },

  destroyed() {
    this._destroyed = true
    this._generation += 1
    if (this._observer) {
      this._observer.disconnect()
      this._observer = null
    }
  },

  _collectBlocks() {
    const blocks = this.el.querySelectorAll("pre > code.language-mermaid")
    for (const code of blocks) {
      const pre = code.parentElement
      if (!pre || pre.closest("[data-mermaid-diagram]")) continue
      this._diagrams.push(buildDiagramFrame(pre, code))
    }
  },

  async _renderAll() {
    const mermaid = globalThis.mermaid
    if (!mermaid) return

    const generation = ++this._generation
    const theme = activeTheme()

    mermaid.initialize({
      startOnLoad: false,
      securityLevel: "strict",
      theme,
    })

    for (const item of this._diagrams) {
      if (this._destroyed || generation !== this._generation) return

      const renderId = `mermaid-diagram-${++renderSequence}`
      try {
        const {svg} = await mermaid.render(renderId, item.source.trim())
        if (this._destroyed || generation !== this._generation) return

        item.viewport.innerHTML = svg
        item.errorBanner.classList.add("hidden")
        item.toggleBtn.classList.remove("hidden")
        applyMode(item)
      } catch (err) {
        // Mermaid v11 may leave a temporary error container attached to document.body on syntax errors.
        const stray = document.getElementById(`d${renderId}`)
        if (stray) stray.remove()
        if (this._destroyed || generation !== this._generation) return

        applyError(item, err)
      }
    }
  },
}
