defmodule AkshuallyWeb.MermaidDiagramsHookTest do
  # Exercises the `MermaidDiagrams` LiveView hook directly in Node against minimal DOM stubs.
  use ExUnit.Case, async: true

  defp hook_path do
    Path.expand("../../../assets/js/mermaid_diagrams.js", __DIR__)
  end

  defp run_node!(body) do
    script = dom_harness() <> "\n" <> body

    {output, status} =
      System.cmd("node", ["--input-type=module", "-e", script],
        env: [{"HOOK_PATH", hook_path()}],
        stderr_to_stdout: true
      )

    assert status == 0, "node exited with #{status}:\n#{output}"
    output
  end

  defp dom_harness do
    ~S"""
    import assert from "node:assert/strict"
    import { pathToFileURL } from "node:url"

    const { MermaidDiagrams } = await import(pathToFileURL(process.env.HOOK_PATH).href)

    function makeClassList(el) {
      const set = new Set()
      return {
        add(...names) { for (const n of names) if (n) set.add(n) },
        remove(...names) { for (const n of names) set.delete(n) },
        contains(name) { return set.has(name) },
        toggle(name, force) {
          const on = force === undefined ? !set.has(name) : Boolean(force)
          if (on) set.add(name); else set.delete(name)
          return on
        },
        reset(str) {
          set.clear()
          for (const n of String(str || "").split(/\s+/)) if (n) set.add(n)
        },
        toString() { return [...set].join(" ") },
      }
    }

    function makeEl(tag, { className = "", textContent = "", attrs = {} } = {}) {
      const listeners = new Map()
      const attributes = { ...attrs }
      const classList = makeClassList()
      classList.reset(className)

      const el = {
        tagName: tag.toUpperCase(),
        parentElement: null,
        children: [],
        dataset: {},
        textContent,
        innerHTML: "",
        classList,
        get className() { return classList.toString() },
        set className(v) { classList.reset(v) },
        getAttribute(k) { return attributes[k] ?? null },
        setAttribute(k, v) { attributes[k] = String(v) },
        append(...nodes) {
          for (const child of nodes) {
            if (child.parentElement) {
              child.parentElement.children = child.parentElement.children.filter((c) => c !== child)
            }
            child.parentElement = el
            el.children.push(child)
          }
        },
        replaceWith(replacement) {
          const parent = el.parentElement
          if (!parent) return
          const idx = parent.children.indexOf(el)
          if (idx >= 0) {
            parent.children[idx] = replacement
            replacement.parentElement = parent
            el.parentElement = null
          }
        },
        addEventListener(type, fn) {
          if (!listeners.has(type)) listeners.set(type, [])
          listeners.get(type).push(fn)
        },
        click() {
          for (const fn of [...(listeners.get("click") || [])]) fn({ target: el })
        },
        querySelectorAll(sel) {
          if (sel === "pre > code.language-mermaid") {
            const out = []
            const walk = (node) => {
              for (const child of node.children) {
                if (
                  node.tagName === "PRE" &&
                  child.tagName === "CODE" &&
                  child.classList.contains("language-mermaid")
                ) {
                  out.push(child)
                }
                walk(child)
              }
            }
            walk(el)
            return out
          }
          return []
        },
      }
      return el
    }

    function setupDom({ theme = "light", mermaidSrc = "/assets/js/mermaid.min-abc.js", onScript } = {}) {
      let currentTheme = theme
      const appendedScripts = []
      const observers = []

      const head = {
        append(node) {
          appendedScripts.push(node)
          if (onScript) onScript(node)
        },
      }

      const meta = mermaidSrc ? makeEl("meta", { attrs: { name: "mermaid-src", content: mermaidSrc } }) : null

      globalThis.document = {
        head,
        documentElement: {
          getAttribute(name) { return name === "data-theme" ? currentTheme : null },
          setTheme(next) {
            currentTheme = next
            for (const obs of observers) if (!obs.disconnected) obs.cb()
          },
        },
        createElement(tag) { return makeEl(tag) },
        querySelector(sel) {
          if (sel === "meta[name='mermaid-src']") return meta
          return null
        },
      }

      globalThis.MutationObserver = class {
        constructor(cb) {
          this.cb = cb
          this.disconnected = false
          observers.push(this)
        }
        observe() {}
        disconnect() { this.disconnected = true }
      }

      return { appendedScripts, observers }
    }

    function mountHook(el) {
      const instance = Object.assign(Object.create(MermaidDiagrams), { el })
      instance.mounted()
      return instance
    }

    const flush = () => new Promise((r) => setTimeout(r, 0))
    """
  end

  test "does not load Mermaid when a Step body contains no mermaid code blocks" do
    run_node!(~S"""
    const { appendedScripts, observers } = setupDom()
    const body = makeEl("div")
    const pre = makeEl("pre")
    pre.append(makeEl("code", { className: "language-elixir", textContent: "1 + 1" }))
    body.append(pre)

    const hook = mountHook(body)
    await flush()

    assert.equal(appendedScripts.length, 0)
    assert.equal(observers.length, 0)
    hook.destroyed()
    """)
  end

  test "lazy-loads Mermaid, renders with strict DOMPurify config, and toggles Source and Diagram" do
    run_node!(~S"""
    const initCalls = []
    const renderCalls = []
    const { appendedScripts } = setupDom({
      theme: "dark",
      mermaidSrc: "/assets/js/mermaid.min-deadbeef.js",
      onScript(script) {
        globalThis.mermaid = {
          initialize(cfg) { initCalls.push(cfg) },
          async render(id, src) {
            renderCalls.push({ id, src })
            return { svg: `<svg data-src="${src}"></svg>` }
          },
        }
        script.onload()
      },
    })

    const body = makeEl("div")
    const pre = makeEl("pre")
    pre.append(makeEl("code", { className: "language-mermaid", textContent: "graph TD\n  A --> B\n" }))
    body.append(pre)

    const hook = mountHook(body)
    await flush()

    assert.equal(appendedScripts.length, 1)
    assert.equal(appendedScripts[0].src, "/assets/js/mermaid.min-deadbeef.js")
    assert.equal(initCalls.length, 1)
    assert.equal(initCalls[0].securityLevel, "strict")
    assert.equal(initCalls[0].suppressErrorRendering, true)
    assert.equal(initCalls[0].theme, "dark")
    assert.deepEqual(initCalls[0].dompurifyConfig.FORBID_TAGS, [
      "style", "img", "image", "audio", "video", "source", "track",
    ])

    const [item] = hook._diagrams
    assert.equal(item.viewport.innerHTML, `<svg data-src="graph TD\n  A --> B"></svg>`)
    assert.equal(item.frame.dataset.mermaidState, "diagram")
    assert.equal(item.toggleBtn.textContent, "Source")

    item.toggleBtn.click()
    assert.equal(item.frame.dataset.mermaidState, "source")
    assert.equal(item.toggleBtn.textContent, "Diagram")
    assert.equal(item.toggleBtn.getAttribute("aria-pressed"), "true")
    assert.equal(item.viewport.classList.contains("hidden"), true)
    assert.equal(item.sourceContainer.classList.contains("hidden"), false)

    item.toggleBtn.click()
    assert.equal(item.frame.dataset.mermaidState, "diagram")
    assert.equal(item.toggleBtn.textContent, "Source")
    assert.equal(item.viewport.classList.contains("hidden"), false)
    assert.equal(item.sourceContainer.classList.contains("hidden"), true)

    hook.destroyed()
    """)
  end

  test "re-renders diagrams when data-theme changes" do
    run_node!(~S"""
    const themes = []
    globalThis.mermaid = {
      initialize(cfg) { themes.push(cfg.theme) },
      async render(_id, _src) { return { svg: "<svg />" } },
    }

    const { observers } = setupDom({ theme: "light" })
    const body = makeEl("div")
    const pre = makeEl("pre")
    pre.append(makeEl("code", { className: "language-mermaid", textContent: "graph LR\n  A --> B" }))
    body.append(pre)

    const hook = mountHook(body)
    await flush()
    assert.deepEqual(themes, ["default"])

    document.documentElement.setTheme("dark")
    await flush()
    assert.deepEqual(themes, ["default", "dark"])

    hook.destroyed()
    assert.equal(observers[0].disconnected, true)
    """)
  end

  test "shows an inline error alert without text-xs and falls back to raw source on render failure" do
    run_node!(~S"""
    globalThis.mermaid = {
      initialize() {},
      async render() { throw new Error("Parse error on line 1") },
    }

    setupDom({ theme: "light" })
    const body = makeEl("div")
    const pre = makeEl("pre")
    pre.append(makeEl("code", { className: "language-mermaid", textContent: "not valid" }))
    body.append(pre)

    const hook = mountHook(body)
    await flush()

    const [item] = hook._diagrams
    assert.equal(item.frame.dataset.mermaidState, "error")
    assert.equal(item.errorBanner.classList.contains("hidden"), false)
    assert.equal(item.errorText.textContent, "Parse error on line 1")
    assert.equal(item.errorText.classList.contains("text-xs"), false)
    assert.equal(item.toggleBtn.classList.contains("hidden"), true)
    assert.equal(item.sourceContainer.classList.contains("hidden"), false)

    hook.destroyed()
    """)
  end

  test "ignores stale in-flight render results after destroyed()" do
    run_node!(~S"""
    let resolveRender
    globalThis.mermaid = {
      initialize() {},
      render() {
        return new Promise((resolve) => { resolveRender = resolve })
      },
    }

    setupDom({ theme: "light" })
    const body = makeEl("div")
    const pre = makeEl("pre")
    pre.append(makeEl("code", { className: "language-mermaid", textContent: "graph TD\n  A --> B" }))
    body.append(pre)

    const hook = mountHook(body)
    await flush()
    hook.destroyed()
    resolveRender({ svg: "<svg>late</svg>" })
    await flush()

    assert.equal(hook._diagrams[0].viewport.innerHTML, "")
    """)
  end
end
