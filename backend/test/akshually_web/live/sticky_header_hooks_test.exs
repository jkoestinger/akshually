defmodule AkshuallyWeb.StickyHeaderHooksTest do
  # Exercises the compiled colocated JS hooks that coordinate sticky File headers
  # (`SearchBarHeight`, `ReadingKeys`, `KeepPlace`) directly in Node against minimal DOM stubs.
  use ExUnit.Case, async: true

  defp hooks_index_path do
    Path.join([Mix.Project.build_path(), "phoenix-colocated", "akshually", "index.js"])
  end

  defp run_node!(body) do
    script = dom_harness() <> "\n" <> body

    {output, status} =
      System.cmd("node", ["--input-type=module", "-e", script],
        env: [{"HOOKS_PATH", hooks_index_path()}],
        stderr_to_stdout: true
      )

    assert status == 0, "node exited with #{status}:\n#{output}"
    output
  end

  defp dom_harness do
    ~S"""
    import assert from "node:assert/strict"
    import { pathToFileURL } from "node:url"

    const { hooks } = await import(pathToFileURL(process.env.HOOKS_PATH).href)

    function makeStyle() {
      const props = new Map()
      return {
        set scrollMarginTop(v) { props.set("scroll-margin-top", v) },
        get scrollMarginTop() { return props.get("scroll-margin-top") ?? "" },
        setProperty(k, v) { props.set(k, v) },
        getPropertyValue(k) { return props.get(k) ?? "" },
        removeProperty(k) { props.delete(k) },
      }
    }

    function matchesSimple(el, sel) {
      sel = sel.trim()
      if (sel.includes(",")) return sel.split(",").some((part) => matchesSimple(el, part))
      const parts = sel.split(/\s+/).filter(Boolean)
      if (parts.length > 1) {
        if (!matchesCompound(el, parts[parts.length - 1])) return false
        let cur = el.parent
        let idx = parts.length - 2
        while (cur && idx >= 0) {
          if (matchesCompound(cur, parts[idx])) idx -= 1
          cur = cur.parent
        }
        return idx < 0
      }
      return matchesCompound(el, parts[0])
    }

    function matchesCompound(el, compound) {
      let rest = compound
      const idMatch = rest.match(/^#([\w-]+)/)
      if (idMatch) {
        if (el.id !== idMatch[1]) return false
        rest = rest.slice(idMatch[0].length)
      }
      const tagMatch = rest.match(/^([a-zA-Z][\w-]*)/)
      if (tagMatch) {
        if (el.tagName !== tagMatch[1].toUpperCase()) return false
        rest = rest.slice(tagMatch[0].length)
      }
      const attrRegex = /\[([^\]=^]+)(?:(\^?=)"?([^"\]]*)"?)?\]/g
      let m
      while ((m = attrRegex.exec(rest)) !== null) {
        const [, name, op, val] = m
        const actual = name === "id" ? (el.id || undefined) : el.attrs[name]
        if (actual === undefined || actual === null || actual === false) return false
        if (op === "=" && String(actual) !== val) return false
        if (op === "^=" && !String(actual).startsWith(val)) return false
      }
      return true
    }

    function makeEl({ tag = "div", id = "", attrs = {}, rect = {}, checked = false, children = [] } = {}) {
      const listeners = new Map()
      const dataset = {}
      for (const [k, v] of Object.entries(attrs)) {
        if (k.startsWith("data-")) {
          const camel = k.slice(5).replace(/-([a-z])/g, (_, c) => c.toUpperCase())
          dataset[camel] = String(v)
        }
      }
      const style = makeStyle()
      const scrolls = []
      const el = {
        tagName: tag.toUpperCase(),
        id,
        attrs,
        dataset,
        checked,
        style,
        parent: null,
        children: [],
        scrolls,
        focused: false,
        getBoundingClientRect() {
          const top = rect.top ?? 0
          const height = rect.height ?? 0
          const bottom = rect.bottom ?? top + height
          return { top, bottom, height }
        },
        setRect(next) { rect = { ...rect, ...next } },
        matches(sel) { return matchesSimple(el, sel) },
        closest(sel) {
          let cur = el
          while (cur) {
            if (cur.matches(sel)) return cur
            cur = cur.parent
          }
          return null
        },
        querySelectorAll(sel) {
          const out = []
          const walk = (node) => {
            for (const child of node.children) {
              if (child.matches(sel)) out.push(child)
              walk(child)
            }
          }
          walk(el)
          return out
        },
        querySelector(sel) { return el.querySelectorAll(sel)[0] ?? null },
        scrollIntoView(opts) {
          scrolls.push({ opts, marginTop: style.getPropertyValue("scroll-margin-top") })
        },
        focus() { el.focused = true },
        addEventListener(type, fn) {
          if (!listeners.has(type)) listeners.set(type, [])
          listeners.get(type).push(fn)
        },
        removeEventListener(type, fn) {
          const list = listeners.get(type) || []
          listeners.set(type, list.filter((f) => f !== fn))
        },
        dispatch(type, event) {
          for (const fn of [...(listeners.get(type) || [])]) fn(event)
        },
        append(child) {
          child.parent = el
          el.children.push(child)
          return child
        },
      }
      for (const c of children) el.append(c)
      return el
    }

    function setupGlobals(root) {
      const winListeners = new Map()
      const docListeners = new Map()
      const rootStyle = makeStyle()
      const doc = {
        documentElement: { style: rootStyle },
        getElementById(id) { return root.querySelector(`#${id}`) },
        querySelector(sel) { return root.querySelector(sel) },
        querySelectorAll(sel) { return root.querySelectorAll(sel) },
        addEventListener(type, fn) {
          if (!docListeners.has(type)) docListeners.set(type, [])
          docListeners.get(type).push(fn)
        },
        removeEventListener(type, fn) {
          const list = docListeners.get(type) || []
          docListeners.set(type, list.filter((f) => f !== fn))
        },
        dispatch(type, event) {
          for (const fn of [...(docListeners.get(type) || [])]) fn(event)
        },
      }
      const win = {
        innerHeight: 800,
        scrollByCalls: [],
        scrollBy(x, y) { win.scrollByCalls.push({ x, y }) },
        getSelection() { return "" },
        addEventListener(type, fn) {
          if (!winListeners.has(type)) winListeners.set(type, [])
          winListeners.get(type).push(fn)
        },
        removeEventListener(type, fn) {
          const list = winListeners.get(type) || []
          winListeners.set(type, list.filter((f) => f !== fn))
        },
        dispatch(type, event) {
          for (const fn of [...(winListeners.get(type) || [])]) fn(event)
        },
      }
      globalThis.document = doc
      globalThis.window = win
      return { doc, win, rootStyle }
    }

    function mountHook(hookDef, el) {
      const pushed = []
      const handlers = {}
      const instance = Object.assign(Object.create(hookDef), {
        el,
        pushed,
        pushEvent(name, payload) { pushed.push({ name, payload }) },
        handleEvent(name, fn) { handlers[name] = fn },
        triggerEvent(name, payload) { handlers[name](payload) },
      })
      instance.mounted()
      return instance
    }
    """
  end

  describe "SearchBarHeight" do
    test "sets --search-bar-height on mount, updates on resize, and removes on destroy" do
      run_node!(~S"""
      const root = makeEl()
      const bar = root.append(makeEl({ id: "search-bar", rect: { height: 44 } }))
      const { rootStyle } = setupGlobals(root)

      let observerCb = null
      let disconnected = false
      globalThis.ResizeObserver = class {
        constructor(cb) { observerCb = cb }
        observe() {}
        disconnect() { disconnected = true }
      }

      const hook = mountHook(hooks["AkshuallyWeb.SessionLive.SearchBar.SearchBarHeight"], bar)
      assert.equal(rootStyle.getPropertyValue("--search-bar-height"), "44px")

      bar.setRect({ height: 52 })
      observerCb()
      assert.equal(rootStyle.getPropertyValue("--search-bar-height"), "52px")

      hook.destroyed()
      assert.equal(disconnected, true)
      assert.equal(rootStyle.getPropertyValue("--search-bar-height"), "")
      """)
    end
  end

  describe "ReadingKeys" do
    test "jumps files to the Search bar offset and hunks to the Search bar plus header offset" do
      run_node!(~S"""
      const root = makeEl()
      root.append(makeEl({ id: "search-bar", rect: { top: 0, height: 48 } }))

      const file1 = root.append(makeEl({
        tag: "section",
        attrs: { "data-file": "a.ex" },
        rect: { top: 48, height: 300 },
        children: [
          makeEl({ tag: "h2", attrs: { "data-file-header": "" }, rect: { top: 48, height: 36 } }),
          makeEl({ attrs: { "data-kind": "hunk" }, rect: { top: 84, height: 20 } }),
          makeEl({ attrs: { "data-kind": "hunk" }, rect: { top: 200, height: 20 } }),
        ],
      }))
      const file2 = root.append(makeEl({
        tag: "section",
        attrs: { "data-file": "b.ex" },
        rect: { top: 400, height: 300 },
        children: [
          makeEl({ tag: "h2", attrs: { "data-file-header": "" }, rect: { top: 400, height: 40 } }),
          makeEl({ attrs: { "data-kind": "hunk" }, rect: { top: 440, height: 20 } }),
        ],
      }))

      const aidsEl = root.append(makeEl({ id: "reading-aids" }))
      const { win } = setupGlobals(root)
      const hook = mountHook(hooks["AkshuallyWeb.SessionLive.ReadingAids.ReadingKeys"], aidsEl)

      const keyEvent = (key) => ({ key, target: aidsEl, preventDefault() {} })

      win.dispatch("keydown", keyEvent("]"))
      assert.equal(file2.scrolls.length, 1)
      assert.equal(file2.scrolls[0].marginTop, "48px")

      const hunk2 = file1.children[2]
      win.dispatch("keydown", keyEvent("j"))
      assert.equal(hunk2.scrolls.length, 1)
      assert.equal(hunk2.scrolls[0].marginTop, "84px")

      file1.setRect({ top: -100 })
      win.dispatch("keydown", keyEvent("["))
      assert.equal(file1.scrolls.length, 1)
      assert.equal(file1.scrolls[0].marginTop, "48px")

      const hunk1 = file1.children[1]
      hunk1.setRect({ top: 10 })
      win.dispatch("keydown", keyEvent("k"))
      assert.equal(hunk1.scrolls.length, 1)
      assert.equal(hunk1.scrolls[0].marginTop, "84px")

      hook.destroyed()
      """)
    end

    test "firstInView and land account for both Search bar and file header heights" do
      run_node!(~S"""
      const root = makeEl()
      root.append(makeEl({ id: "search-bar", rect: { top: 0, height: 48 } }))

      const hiddenThread = makeEl({
        tag: "article",
        id: "thread-1",
        rect: { top: 60, height: 30 },
      })
      const visibleThread = makeEl({
        tag: "article",
        id: "thread-2",
        rect: { top: 90, height: 30 },
      })
      const file = makeEl({
        tag: "section",
        attrs: { "data-file": "a.ex", "data-state": "shown" },
        rect: { top: -20, height: 400 },
        children: [
          makeEl({ tag: "h2", attrs: { "data-file-header": "" }, rect: { top: 48, height: 36 } }),
          hiddenThread,
          visibleThread,
        ],
      })
      root.append(makeEl({ id: "diffs", children: [file] }))
      const aidsEl = root.append(makeEl({ id: "reading-aids" }))
      setupGlobals(root)

      const hook = mountHook(hooks["AkshuallyWeb.SessionLive.ReadingAids.ReadingKeys"], aidsEl)

      assert.equal(hook.firstInView(), "thread-2")

      hook.triggerEvent("visit_thread", { id: "thread-2" })
      assert.equal(visibleThread.scrolls.length, 1)
      assert.equal(visibleThread.scrolls[0].marginTop, "84px")
      assert.equal(visibleThread.focused, true)

      hook.destroyed()
      """)
    end

    test "snaps stuck header controls to file top, ignores unstuck clicks, and skips snap when unticking Viewed" do
      run_node!(~S"""
      const root = makeEl()
      root.append(makeEl({ id: "search-bar", rect: { top: 0, height: 48 } }))

      const foldBtn = makeEl({
        tag: "button",
        attrs: { "data-fold-toggle": "a.ex", "data-snap-header": "" },
      })
      const viewedBox = makeEl({
        tag: "input",
        attrs: { "data-viewed-toggle": "a.ex", "data-snap-header": "" },
        checked: false,
      })
      const header = makeEl({
        tag: "h2",
        attrs: { "data-file-header": "" },
        rect: { top: 48, height: 36 },
        children: [foldBtn, viewedBox],
      })
      const file = root.append(makeEl({
        tag: "section",
        attrs: { "data-file": "a.ex" },
        rect: { top: -120, height: 500 },
        children: [header],
      }))
      const aidsEl = root.append(makeEl({ id: "reading-aids" }))
      const { doc, win } = setupGlobals(root)
      const hook = mountHook(hooks["AkshuallyWeb.SessionLive.ReadingAids.ReadingKeys"], aidsEl)

      // Stuck fold click snaps to Search bar offset.
      doc.dispatch("click", { target: foldBtn })
      assert.equal(file.scrolls.length, 1)
      assert.equal(file.scrolls[0].marginTop, "48px")

      // Unticking Viewed via checkbox click (checked already flipped to false) does NOT snap.
      viewedBox.checked = false
      doc.dispatch("click", { target: viewedBox })
      assert.equal(file.scrolls.length, 1)

      // Ticking Viewed via checkbox click (checked already flipped to true) DOES snap.
      viewedBox.checked = true
      doc.dispatch("click", { target: viewedBox })
      assert.equal(file.scrolls.length, 2)

      // `v` shortcut when already Viewed (box.checked === true) does NOT snap.
      viewedBox.checked = true
      win.dispatch("keydown", { key: "v", repeat: false, target: aidsEl, preventDefault() {} })
      assert.equal(file.scrolls.length, 2)
      assert.equal(hook.pushed.length, 1)

      // `v` shortcut when not Viewed (box.checked === false) DOES snap.
      viewedBox.checked = false
      win.dispatch("keydown", { key: "v", repeat: false, target: aidsEl, preventDefault() {} })
      assert.equal(file.scrolls.length, 3)
      assert.equal(hook.pushed.length, 2)

      // Unstuck header click does NOT snap.
      file.setRect({ top: 100 })
      doc.dispatch("click", { target: foldBtn })
      assert.equal(file.scrolls.length, 3)

      hook.destroyed()
      """)
    end
  end

  describe "KeepPlace" do
    test "topLine skips lines hidden behind the Search bar and sticky file header" do
      run_node!(~S"""
      const root = makeEl()
      root.append(makeEl({ id: "search-bar", rect: { top: 0, height: 48 } }))

      const line1 = makeEl({
        tag: "span",
        attrs: { "data-side": "new", "data-line": "1", "data-kind": "added" },
        rect: { top: 10, bottom: 30 },
      })
      const line2 = makeEl({
        tag: "span",
        attrs: { "data-side": "new", "data-line": "2", "data-kind": "added" },
        rect: { top: 30, bottom: 56 },
      })
      const line3 = makeEl({
        tag: "span",
        attrs: { "data-side": "new", "data-line": "3", "data-kind": "added" },
        rect: { top: 56, bottom: 84 },
      })
      const line4 = makeEl({
        tag: "span",
        attrs: { "data-side": "new", "data-line": "4", "data-kind": "added" },
        rect: { top: 84, bottom: 104 },
      })
      const file = makeEl({
        tag: "section",
        attrs: { "data-file": "a.ex" },
        rect: { top: -20, height: 400 },
        children: [
          makeEl({ tag: "h2", attrs: { "data-file-header": "" }, rect: { top: 48, height: 36 } }),
          line1,
          line2,
          line3,
          line4,
        ],
      })
      const diffs = root.append(makeEl({ id: "diffs", children: [file] }))
      setupGlobals(root)

      const hook = mountHook(hooks["AkshuallyWeb.SessionLive.Show.KeepPlace"], diffs)
      assert.deepEqual(hook.topLine(), { path: "a.ex", side: "new", line: "4", top: 84 })
      """)
    end
  end
end
