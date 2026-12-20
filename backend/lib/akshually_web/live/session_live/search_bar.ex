defmodule AkshuallyWeb.SessionLive.SearchBar do
  @moduledoc """
  The search field of a Session's page, with the match count and next and previous, and the
  keys that drive Search: Ctrl+F (Cmd+F) opens it, Enter goes to the next match, Shift+Enter
  to the previous and Escape closes it, as in the Rust app.
  """

  use AkshuallyWeb, :html

  alias AkshuallyWeb.SessionLive.Searching

  # How long the field waits after a key before it searches, so typing doesn't search each letter.
  @debounce_ms 150

  defp debounce_ms, do: @debounce_ms

  attr :search, :map, default: nil, doc: "the search state, nil while the field is closed"

  @doc "The Search bar: the field, the count of matches, and the buttons to step through them."
  @spec search_bar(map()) :: Phoenix.LiveView.Rendered.t()
  def search_bar(assigns) do
    ~H"""
    <div id="search-keys" class="hidden" phx-hook=".SearchKeys"></div>
    <form
      :if={@search}
      id="search-bar"
      phx-hook=".SearchBarHeight"
      phx-change="search"
      phx-submit="search_step"
      class="sticky top-0 z-20 flex items-center gap-2 bg-base-100 py-2"
    >
      <input
        id="search-input"
        type="search"
        name="query"
        value={@search.query}
        placeholder="Search the code…"
        autocomplete="off"
        phx-debounce={debounce_ms()}
        class="input input-sm w-72"
      />
      <span id="search-count" class="text-sm text-base-content/70">{Searching.count_label(@search)}</span>
      <button
        type="button"
        class="btn btn-sm btn-ghost"
        phx-click="search_step"
        phx-value-direction="previous"
        aria-label="Previous match"
      >
        Previous
      </button>
      <button
        type="button"
        class="btn btn-sm btn-ghost"
        phx-click="search_step"
        phx-value-direction="next"
        aria-label="Next match"
      >
        Next
      </button>
      <button
        type="button"
        class="btn btn-sm btn-ghost"
        phx-click="search_close"
        aria-label="Close search"
      >
        Close
      </button>
    </form>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".SearchKeys">
      export default {
        mounted() {
          const input = () => document.getElementById("search-input")
          this.onKey = (event) => {
            const chord = (event.ctrlKey || event.metaKey) && !event.shiftKey && !event.altKey
            if (chord && event.key.toLowerCase() === "f") {
              event.preventDefault()
              const focus = () => { const el = input(); if (el) { el.focus(); el.select() } }
              if (input()) focus(); else this.pushEvent("search_open", {}, focus)
            } else if (event.key === "Escape" && input()) {
              this.pushEvent("search_close", {})
            } else if (event.key === "Enter" && event.shiftKey && document.activeElement === input()) {
              event.preventDefault()
              this.pushEvent("search_step", {direction: "previous"})
            }
          }
          window.addEventListener("keydown", this.onKey)
        },
        destroyed() {
          window.removeEventListener("keydown", this.onKey)
        }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".SearchBarHeight">
      // Measures the Search bar into `--search-bar-height` on the root so sticky file headers
      // stack directly beneath it with no gap or overlap.
      export default {
        mounted() {
          this.sync = () => {
            const height = this.el.getBoundingClientRect().height
            document.documentElement.style.setProperty("--search-bar-height", `${height}px`)
          }
          this.sync()
          this.observer = new ResizeObserver(this.sync)
          this.observer.observe(this.el)
        },
        destroyed() {
          this.observer.disconnect()
          document.documentElement.style.removeProperty("--search-bar-height")
        }
      }
    </script>
    """
  end
end
