defmodule AkshuallyWeb.CoreComponents do
  @moduledoc """
  The Window's smallest building blocks: the Flash (`flash/1`), a Heroicon (`icon/1`), the
  Labelled control (`labelled_control/1`), the Code excerpt (`code_excerpt/1`), and the transitions that show and hide an element
  (`show/2`, `hide/2`).

  Styled with Tailwind CSS and daisyUI.
  """
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  @doc """
  Renders a flash notice. It sits in the toast container of `Layouts.flash_group/1`, which stacks them.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash
        id="welcome-back"
        kind={:info}
        phx-mounted={show("#welcome-back") |> JS.remove_attribute("hidden")}
        hidden
      >
        Welcome Back!
      </.flash>
  """
  @spec flash(map()) :: Phoenix.LiveView.Rendered.t()
  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
      role="alert"
      {@rest}
    >
      <div class={[
        "alert w-80 sm:w-96 max-w-80 sm:max-w-96 text-wrap",
        @kind == :info && "alert-info",
        @kind == :error && "alert-error"
      ]}>
        <.icon :if={@kind == :info} name="hero-information-circle" class="size-5 shrink-0" />
        <.icon :if={@kind == :error} name="hero-exclamation-circle" class="size-5 shrink-0" />
        <div>
          <p :if={@title} class="font-semibold">{@title}</p>
          <p>{msg}</p>
        </div>
        <div class="flex-1" />
        <button type="button" class="group self-start cursor-pointer" aria-label="close">
          <.icon name="hero-x-mark" class="size-5 opacity-40 group-hover:opacity-70" />
        </button>
      </div>
    </div>
    """
  end

  attr :name, :string, required: true
  attr :class, :any, default: "size-4"

  @doc """
  Renders a [Heroicon](https://heroicons.com).

  Heroicons come in three styles – outline, solid, and mini.
  By default, the outline style is used, but solid and mini may
  be applied by using the `-solid` and `-mini` suffix.

  You can customize the size and colors of the icons by setting
  width, height, and background color classes.

  Icons are extracted from the `deps/heroicons` directory and bundled within
  your compiled app.css by the plugin in `assets/vendor/heroicons.js`.

  ## Examples

      <.icon name="hero-x-mark" />
      <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
  """
  @spec icon(map()) :: Phoenix.LiveView.Rendered.t()
  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} />
    """
  end

  attr :type, :string, values: ~w(checkbox radio), required: true
  attr :class, :string, default: nil, doc: "the label's gap and text size"

  attr :rest, :global,
    include: ~w(name value checked),
    doc: "onto the input: its state, events and data attributes"

  slot :inner_block, required: true, doc: "the label's words"

  @doc """
  The Labelled control: a Checkbox or a Radio inside its label, so that a click on the words
  ticks it.

  ## Examples

      <.labelled_control type="checkbox" class="gap-1 text-xs" checked={@viewed?} phx-click="toggle_viewed">
        Viewed
      </.labelled_control>
  """
  @spec labelled_control(map()) :: Phoenix.LiveView.Rendered.t()
  def labelled_control(assigns) do
    ~H"""
    <label class={["label cursor-pointer", @class]}>
      <input type={@type} class={control_class(@type)} {@rest} />
      {render_slot(@inner_block)}
    </label>
    """
  end

  defp control_class("checkbox"), do: "checkbox checkbox-xs"
  defp control_class("radio"), do: "radio radio-sm"

  attr :code, :string, required: true, doc: "set tight in the element: no whitespace around it"
  attr :class, :any, default: nil, doc: "its margin or colour"

  @doc """
  The Code excerpt: a few lines of code, shown as they are and scrolled sideways when they run
  long.

  ## Examples

      <.code_excerpt code={@thread.excerpt} class="mb-1" />
  """
  @spec code_excerpt(map()) :: Phoenix.LiveView.Rendered.t()
  def code_excerpt(assigns) do
    ~H"""
    <pre class={["overflow-x-auto rounded-field bg-base-200 p-2 text-xs" | List.wrap(@class)]}>{@code}</pre>
    """
  end

  ## JS Commands

  @doc "Shows the element at `selector`, fading and sliding it in."
  @spec show(JS.t(), String.t()) :: JS.t()
  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 300,
      transition:
        {"transition-all ease-out duration-300",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95",
         "opacity-100 translate-y-0 sm:scale-100"}
    )
  end

  @doc "Hides the element at `selector`, fading and sliding it out."
  @spec hide(JS.t(), String.t()) :: JS.t()
  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 200,
      transition:
        {"transition-all ease-in duration-200", "opacity-100 translate-y-0 sm:scale-100",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95"}
    )
  end
end
