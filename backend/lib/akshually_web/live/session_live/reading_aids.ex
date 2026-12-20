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
  The unresolved Threads on lines of `changeset`, in the order of the diff: by file, then line.
  An Outdated Thread has no place in it, nor does a General one.
  """
  @spec visitable([map()], Akshually.Changeset.t()) :: [map()]
  def visitable(threads, changeset) do
    order = changeset.files |> Enum.with_index() |> Map.new(fn {file, at} -> {file.path, at} end)

    threads
    |> Enum.filter(
      &(&1.kind == :lines and not &1.outdated and is_nil(&1.resolved_by) and
          Map.has_key?(order, &1.path))
    )
    |> Enum.sort_by(&{order[&1.path], &1.start_line, Map.get(&1, :number, 0)})
  end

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
        const TOP = 64 // where a jump puts the thing it went to: under the sticky search bar
        const SETTLE_MS = 250 // how long after a jump to check that what drew above didn't move it

        export default {
          mounted() {
            this.onKey = (event) => this.key(event)
            window.addEventListener("keydown", this.onKey)
            // Ctrl+C or Cmd+C with lines picked for a Comment and no text selected copies them.
            this.onCopy = (event) => this.copyPicked(event)
            window.addEventListener("keydown", this.onCopy)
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
            const jump = {
              n: () => this.visit("next"),
              p: () => this.visit("previous"),
              j: () => this.hop("[data-kind=hunk]", 1),
              k: () => this.hop("[data-kind=hunk]", -1),
              "]": () => this.hop("[data-file]", 1),
              "[": () => this.hop("[data-file]", -1),
              v: () => this.toggleViewed(),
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
          // The first Thread of the diff that is not above the top of the view, for the server
          // to go on from.
          firstInView() {
            const threads = this.unresolved()
            const found = threads.find((el) => el.getBoundingClientRect().top >= TOP - 4)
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
          land(id, tries = 0) {
            const el = document.getElementById(id)
            const section = el && el.closest("[data-file]")
            if (!el || (section && section.dataset.state === "waiting")) {
              if (tries < 40) setTimeout(() => this.land(id, tries + 1), 75)
              return
            }
            el.tabIndex = -1
            el.style.scrollMarginTop = TOP + "px"
            el.scrollIntoView({block: "start"})
            el.focus({preventScroll: true})
            setTimeout(() => {
              if (Math.abs(el.getBoundingClientRect().top - TOP) > 4) el.scrollIntoView({block: "start"})
            }, SETTLE_MS)
          },
          // The next (or previous) element of `selector` that starts below (above) the top of
          // the view, scrolled to.
          hop(selector, direction) {
            const all = [...document.querySelectorAll(selector)]
            const top = (el) => el.getBoundingClientRect().top
            const found = direction > 0
              ? all.find((el) => top(el) > TOP + 4)
              : all.reverse().find((el) => top(el) < TOP - 4)
            if (!found) return
            found.style.scrollMarginTop = TOP + "px"
            found.scrollIntoView({block: "start"})
          },
          // The file spanning the reference line, or the first one visible below it.
          currentFile() {
            const files = [...document.querySelectorAll("[data-file]")]
            return files.find((el) => {
              const {top, bottom} = el.getBoundingClientRect()
              return top <= TOP + 4 && bottom > TOP
            }) || files.find((el) => {
              const {top} = el.getBoundingClientRect()
              return top >= TOP + 4 && top < window.innerHeight
            })
          },
          // Toggles viewed on the current file, aligning its header to TOP if scrolled past so
          // a second `v` undoes it and `]` moves on to the next file.
          toggleViewed() {
            const file = this.currentFile()
            if (!file) return
            if (file.getBoundingClientRect().top < TOP) {
              file.style.scrollMarginTop = TOP + "px"
              file.scrollIntoView({block: "start"})
            }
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
