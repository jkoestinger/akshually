defmodule AkshuallyWeb.SessionLive.ReadingAids do
  @moduledoc """
  What the Session header gives for reading a long Review: the totals of the Changeset shown,
  and the list of the keyboard shortcuts.
  """

  use AkshuallyWeb, :html

  alias Phoenix.LiveView.AsyncResult

  @doc "The number of files, added lines and removed lines of `changeset`, once it is read."
  @spec totals(AsyncResult.t()) :: %{files: integer(), added: integer(), removed: integer()} | nil
  def totals(%AsyncResult{ok?: true, result: changeset}) do
    lines = Enum.flat_map(changeset.files, & &1.lines)

    %{
      files: length(changeset.files),
      added: Enum.count(lines, &(&1.kind == :added)),
      removed: Enum.count(lines, &(&1.kind == :removed))
    }
  end

  def totals(_loading_or_failed), do: nil

  @doc """
  The Thread to go to from `from`, in `direction`, among `threads` (the ones the diff shows,
  in the order of the diff): `from` is the DOM id (`thread-<id>`) of the first unresolved Thread the human can see,
  at or below the top of the view, or `nil`. Going forward goes to it, unless it is where the
  last visit went (`visiting`), and then to the one after; going backward goes to the one
  before it. Both wrap round. `nil` when there is no Thread to go to.
  """
  @spec thread_to_visit([map()], :next | :previous, String.t() | nil, String.t() | nil) ::
          map() | nil
  def thread_to_visit([], _direction, _from, _visiting), do: nil

  def thread_to_visit(threads, direction, from, visiting) do
    at = if from, do: Enum.find_index(threads, &(dom_id(&1) == from))
    last = length(threads) - 1

    index =
      case {direction, at} do
        {:next, nil} -> 0
        {:next, at} -> if from == visiting, do: rem(at + 1, last + 1), else: at
        {:previous, nil} -> last
        {:previous, 0} -> last
        {:previous, at} -> at - 1
      end

    Enum.at(threads, index)
  end

  @doc """
  The unresolved Threads on files and lines of `changeset`, in the order of the diff: by file,
  whole-file Threads first, then by line. An Outdated Thread has no place in it, nor does a
  General one.
  """
  @spec visitable([map()], Akshually.Changeset.t()) :: [map()]
  def visitable(threads, changeset) do
    order = changeset.files |> Enum.with_index() |> Map.new(fn {file, at} -> {file.path, at} end)

    threads
    |> Enum.filter(
      &(&1.kind in [:file, :lines] and not &1.outdated and is_nil(&1.resolved_by) and
          Map.has_key?(order, &1.path))
    )
    |> Enum.sort_by(&visit_order(&1, order))
  end

  defp visit_order(%{kind: :file} = thread, order),
    do: {order[thread.path], 0, 0, Map.get(thread, :number, 0)}

  defp visit_order(%{kind: :lines} = thread, order),
    do: {order[thread.path], 1, thread.start_line, Map.get(thread, :number, 0)}

  @doc "The id of the element a Thread is drawn in, which the browser scrolls to."
  @spec dom_id(map()) :: String.t()
  def dom_id(%Akshually.Forge.RemoteThread{id: id}), do: "remote-thread-" <> id
  def dom_id(%{id: id}), do: "thread-" <> id

  # The keys of the Window, as the dialog lists them. Search's own live in `SearchBar`.
  @shortcuts [
    {"Threads", [{"n", "Next unresolved Thread"}, {"p", "Previous unresolved Thread"}]},
    {"The diff",
     [
       {"j", "Next hunk"},
       {"k", "Previous hunk"},
       {"]", "Next file"},
       {"[", "Previous file"},
       {"v", "Toggle file viewed"}
     ]},
    {"Search",
     [
       {"Ctrl+F or Cmd+F", "Open Search"},
       {"Enter", "Next match"},
       {"Shift+Enter", "Previous match"},
       {"Escape", "Close Search"}
     ]},
    {"Writing a Comment",
     [
       {"Enter", "Send the Comment"},
       {"Shift+Enter or Alt+Enter", "New line in the Comment"},
       {"Escape", "Discard an empty Comment, or the selected lines"},
       {"Ctrl+C or Cmd+C", "Copy the selected lines"}
     ]},
    {"Help", [{"?", "Show these shortcuts"}]}
  ]

  attr :changeset, :any, required: true, doc: "the page's Changeset, an async result"

  @doc "The Reading aids: the Changeset's totals, Previous and Next Thread, and the Shortcuts button."
  @spec reading_aids(map()) :: Phoenix.LiveView.Rendered.t()
  def reading_aids(assigns) do
    assigns = assign(assigns, totals: totals(assigns.changeset), shortcuts: @shortcuts)

    ~H"""
    <div id="reading-aids" phx-hook=".ReadingKeys" class="flex flex-wrap items-center gap-3 text-sm">
      <span :if={@totals} data-totals class="font-mono">
        {@totals.files} {if @totals.files == 1, do: "file", else: "files"}
        <span class="ml-1 text-success">+{@totals.added}</span>
        <span class="ml-1 text-error">-{@totals.removed}</span>
      </span>
      <div class="join">
        <button
          type="button"
          class="btn btn-sm join-item"
          data-visit="previous"
          title="Previous unresolved Thread (p)"
        >
          <.icon name="hero-chevron-up" class="size-4" /> Previous Thread
        </button>
        <button
          type="button"
          class="btn btn-sm join-item"
          data-visit="next"
          title="Next unresolved Thread (n)"
        >
          <.icon name="hero-chevron-down" class="size-4" /> Next Thread
        </button>
      </div>
      <button
        type="button"
        class="btn btn-sm btn-ghost"
        data-shortcuts-open
      >
        Shortcuts
      </button>
      <.shortcuts_dialog shortcuts={@shortcuts} />
      <script :type={Phoenix.LiveView.ColocatedHook} name=".ReadingKeys">
        // The keys of the diff, Thread to Thread and hunk to hunk and file to file. What they
        // do is the server's (Threads, viewed) or the page's (scrolling); they are ignored while a
        // field has the keys, and with Ctrl, Cmd or Alt held.
        const EDGE_SLOP = 4 // pixel tolerance around the sticky edge for subpixel scroll alignment
        const SETTLE_MS = 250 // how long after a jump to check that what drew above didn't move it
        const SNAP_CONTROLS = "[data-file-header] [data-snap-header]"

        export default {
          mounted() {
            this.onKey = (event) => this.key(event)
            window.addEventListener("keydown", this.onKey)
            // Ctrl+C or Cmd+C with lines picked for a Comment and no text selected copies them.
            this.onCopy = (event) => this.copyPicked(event)
            window.addEventListener("keydown", this.onCopy)
            this.onHeaderClick = (event) => this.snapHeaderControl(event)
            document.addEventListener("click", this.onHeaderClick)
            this.el.addEventListener("click", (event) => {
              const button = event.target.closest("[data-visit]")
              if (button) this.visit(button.dataset.visit)
              if (event.target.closest("[data-shortcuts-open]")) document.getElementById("shortcuts").showModal()
            })
            this.handleEvent("visit_thread", ({id}) => this.land(id))
          },
          destroyed() {
            window.removeEventListener("keydown", this.onKey)
            window.removeEventListener("keydown", this.onCopy)
            document.removeEventListener("click", this.onHeaderClick)
          },
          // In a Comment, Enter sends it, and Shift+Enter or Alt+Enter starts a new line.
          enter(event) {
            const text = event.target
            if (event.key !== "Enter" || event.isComposing || !text.matches || !text.matches("textarea[data-enter-sends]")) return false
            if (event.ctrlKey || event.metaKey) return false
            event.preventDefault()
            if (event.shiftKey || event.altKey) {
              text.setRangeText("\n", text.selectionStart, text.selectionEnd, "end")
              text.dispatchEvent(new Event("input", {bubbles: true}))
            } else if (text.value.trim() !== "") {
              text.form.requestSubmit()
            }
            return true
          },
          copyPicked(event) {
            if (!(event.ctrlKey || event.metaKey) || event.altKey || event.shiftKey || event.key.toLowerCase() !== "c") return
            if (String(window.getSelection()).length > 0) return
            const picked = [...document.querySelectorAll("#diffs .viewer-line-selected")]
            if (picked.length === 0 || !navigator.clipboard) return
            event.preventDefault()
            navigator.clipboard.writeText(picked.map((el) => el.textContent).join("\n"))
          },
          key(event) {
            if (this.enter(event)) return
            if (event.ctrlKey || event.metaKey || event.altKey) return
            const target = event.target
            const field = target.closest && target.closest("input, textarea, select, [contenteditable]")
            if (event.key === "Escape") return this.escape(target, field)
            if (field) return
            if (document.querySelector("dialog[open], [role=dialog]")) return
            const jump = {
              n: () => this.visit("next"),
              p: () => this.visit("previous"),
              j: () => this.hop("[data-kind=hunk]", 1, (el) => this.contentTopOffset(el)),
              k: () => this.hop("[data-kind=hunk]", -1, (el) => this.contentTopOffset(el)),
              "]": () => this.hop("[data-file]", 1, () => this.searchBarOffset()),
              "[": () => this.hop("[data-file]", -1, () => this.searchBarOffset()),
              v: () => !event.repeat && this.toggleViewed(),
              "?": () => document.getElementById("shortcuts").showModal(),
            }[event.key]
            if (jump) { event.preventDefault(); jump() }
          },
          // Escape discards an empty Comment, or the lines selected for one.
          escape(target, field) {
            const composer = document.getElementById("composer")
            if (!composer) return
            // Only an empty Comment is thrown away, never one that has been written.
            const text = composer.querySelector("textarea")
            if (text && text.value.trim() !== "") return
            if (field && target !== text) return
            this.pushEvent("cancel_composer", {})
          },
          // Where a file's sticky header rests: 0 when Search is closed, or directly under #search-bar.
          searchBarOffset() {
            const bar = document.getElementById("search-bar")
            return bar ? bar.getBoundingClientRect().height : 0
          },
          // Where content inside a file (hunks, Threads) is visible: below the Search bar and that
          // file's sticky header.
          contentTopOffset(el) {
            const section = el && el.closest("[data-file]")
            const header = section && section.querySelector("[data-file-header]")
            return this.searchBarOffset() + (header ? header.getBoundingClientRect().height : 0)
          },
          // Clicking a control on a stuck header snaps the viewport back to the top of its file so
          // folding, toggling Viewed, opening a file composer or switching Rendered/Diff stays in view.
          // Unticking Viewed on a manually unfolded file keeps it open, so leave the scroll alone.
          snapHeaderControl(event) {
            const control = event.target && event.target.closest && event.target.closest(SNAP_CONTROLS)
            if (!control) return
            if (control.matches("[data-viewed-toggle]") && !control.checked) return
            const section = control.closest("[data-file]")
            if (section) this.snapIfStuck(section)
          },
          snapIfStuck(section) {
            const topEdge = this.searchBarOffset()
            if (section.getBoundingClientRect().top < topEdge - EDGE_SLOP) {
              this.scrollToTop(section, topEdge)
            }
          },
          // The first Thread of the diff that is not above the sticky bars, for the server
          // to go on from.
          firstInView() {
            const threads = this.unresolved()
            const found = threads.find((el) => el.getBoundingClientRect().top >= this.contentTopOffset(el) - EDGE_SLOP)
            return found ? found.id : null
          },
          unresolved() {
            return [...document.querySelectorAll('#diffs article[id^="thread-"], #diffs article[id^="remote-thread-"]')]
              .filter((el) => !el.querySelector(":scope > details") && !el.querySelector("[data-outdated]") &&
                el.dataset.state !== "resolved" && el.dataset.state !== "outdated")
          },
          visit(direction) {
            this.pushEvent("visit_thread", {direction, from: this.firstInView()})
          },
          // Goes to the Thread once its file is drawn, and again if what drew above it moved it.
          // A whole-file Thread sits directly under the file header even while folded or waiting.
          land(id, tries = 0) {
            const el = document.getElementById(id)
            const section = el && el.closest("[data-file]")
            const waiting = section && section.dataset.state === "waiting" && el.dataset.anchorKind !== "file"
            if (!el || waiting) {
              if (tries < 40) setTimeout(() => this.land(id, tries + 1), 75)
              return
            }
            el.tabIndex = -1
            this.scrollToTop(el, this.contentTopOffset(el))
            el.focus({preventScroll: true})
            setTimeout(() => {
              const offset = this.contentTopOffset(el)
              if (Math.abs(el.getBoundingClientRect().top - offset) > EDGE_SLOP) {
                this.scrollToTop(el, offset)
              }
            }, SETTLE_MS)
          },
          scrollToTop(el, offset) {
            el.style.scrollMarginTop = `${offset}px`
            el.scrollIntoView({block: "start"})
            el.style.removeProperty("scroll-margin-top")
          },
          // The next (or previous) element of `selector` that starts below (above) its sticky edge,
          // scrolled to.
          hop(selector, direction, offsetFor) {
            const all = [...document.querySelectorAll(selector)]
            const found = direction > 0
              ? all.find((el) => el.getBoundingClientRect().top > offsetFor(el) + EDGE_SLOP)
              : all.reverse().find((el) => el.getBoundingClientRect().top < offsetFor(el) - EDGE_SLOP)
            if (!found) return
            this.scrollToTop(found, offsetFor(found))
          },
          currentFile() {
            const topEdge = this.searchBarOffset()
            const files = [...document.querySelectorAll("[data-file]")]
            return files.find((el) => {
              const {top, bottom} = el.getBoundingClientRect()
              return top <= topEdge + EDGE_SLOP && bottom > topEdge
            }) || files.find((el) => {
              const {top} = el.getBoundingClientRect()
              return top >= topEdge + EDGE_SLOP && top < window.innerHeight
            })
          },
          toggleViewed() {
            const file = this.currentFile()
            if (!file) return
            // Align the header to its sticky resting position before folding so a second `v` undoes it and `]` advances.
            // Unticking Viewed on a manually unfolded file keeps it open, so leave the scroll alone.
            const box = file.querySelector("[data-viewed-toggle]")
            if (!(box && box.checked)) this.snapIfStuck(file)
            this.pushEvent("toggle_viewed", {path: file.dataset.file})
          },
        }
      </script>
    </div>
    """
  end

  attr :shortcuts, :list, required: true, doc: "`{group, [{key, what}]}`, in order"

  # Its open state belongs to the browser.
  defp shortcuts_dialog(assigns) do
    ~H"""
    <dialog id="shortcuts" phx-update="ignore" class="modal">
      <.modal_box title="Keyboard shortcuts">
        <section :for={{group, keys} <- @shortcuts} class="mt-3">
          <h3 class="text-sm font-semibold text-base-content/70">{group}</h3>
          <dl class="mt-1 grid grid-cols-[auto_1fr] gap-x-4 gap-y-1">
            <.shortcut_row :for={{key, what} <- keys} key={key} what={what} />
          </dl>
        </section>
        <form method="dialog" class="modal-action">
          <button class="btn">Done</button>
        </form>
      </.modal_box>
      <form method="dialog" class="modal-backdrop"><button>close</button></form>
    </dialog>
    """
  end

  attr :key, :string, required: true
  attr :what, :string, required: true

  defp shortcut_row(assigns) do
    ~H"""
    <dt class="text-sm"><kbd class="kbd kbd-sm">{@key}</kbd></dt>
    <dd class="text-sm">{@what}</dd>
    """
  end
end
