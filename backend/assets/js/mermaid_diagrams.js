// Mermaid renders SVG styles from its own palette, so we map the Window's `data-theme`
// ("dark" / "light") onto Mermaid's built-in "dark" and "default" themes.
const MERMAID_BASE_CONFIG = {
  startOnLoad: false,
  securityLevel: "strict",
  suppressErrorRendering: true,
  dompurifyConfig: {
    FORBID_TAGS: ["style", "img", "image", "audio", "video", "source", "track"],
  },
}

let renderSequence = 0
let mermaidLoadPromise = null

function activeTheme() {
  return document.documentElement.getAttribute("data-theme") === "dark" ? "dark" : "default"
}

function mermaidScriptSrc() {
  const meta = document.querySelector("meta[name='mermaid-src']")
  return (meta && meta.getAttribute("content")) || "/assets/js/mermaid.min.js"
}

function loadMermaid() {
  if (globalThis.mermaid) return Promise.resolve(globalThis.mermaid)
  if (mermaidLoadPromise) return mermaidLoadPromise

  mermaidLoadPromise = new Promise((resolve, reject) => {
    const script = document.createElement("script")
    script.src = mermaidScriptSrc()
    script.async = true
    script.onload = () => {
      if (globalThis.mermaid) {
        resolve(globalThis.mermaid)
      } else {
        mermaidLoadPromise = null
        reject(new Error("Mermaid bundle loaded without exposing globalThis.mermaid"))
      }
    }
    script.onerror = () => {
      mermaidLoadPromise = null
      reject(new Error(`Failed to load Mermaid bundle from ${script.src}`))
    }
    document.head.append(script)
  })

  return mermaidLoadPromise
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
  errorText.className = "font-mono break-words"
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
      this._diagrams.push(buildDiagramFrame(code.parentElement, code))
    }
  },

  async _renderAll() {
    const generation = ++this._generation

    let mermaid
    try {
      mermaid = await loadMermaid()
    } catch (err) {
      if (this._destroyed || generation !== this._generation) return
      for (const item of this._diagrams) applyError(item, err)
      return
    }

    if (this._destroyed || generation !== this._generation) return

    mermaid.initialize({...MERMAID_BASE_CONFIG, theme: activeTheme()})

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
        if (this._destroyed || generation !== this._generation) return

        applyError(item, err)
      }
    }
  },
}
