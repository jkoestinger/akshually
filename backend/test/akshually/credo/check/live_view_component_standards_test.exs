defmodule Akshually.Credo.Check.LiveViewComponentStandardsTest do
  use Credo.Test.Case

  alias Akshually.Credo.Check.LiveViewComponentStandards

  test "allows attr with required: true, attr with default:, global attr, and slot with required:" do
    """
    defmodule SampleComponents do
      @moduledoc "Shared UI components."
      use Phoenix.Component

      attr :title, :string, required: true
      attr :subtitle, :string, default: nil
      attr :open?, :boolean, default: false
      attr :kind, :atom, required: true
      attr :rest, :global, doc: "extra HTML attributes"
      slot :inner_block, required: true
      slot :actions, required: false

      @doc "Renders a card."
      def card(assigns) do
        ~H"<div>{Atom.to_string(@kind)} {@title}</div>"
      end
    end
    """
    |> to_source_file()
    |> run_check(LiveViewComponentStandards)
    |> refute_issues()
  end

  test "flags attr missing required: true and default:" do
    """
    defmodule SampleComponents do
      use Phoenix.Component

      attr :title, :string
      attr :subtitle, :string, doc: "optional subtitle"
      attr :open?, :boolean, required: false

      def card(assigns), do: ~H"<div>{@title}</div>"
    end
    """
    |> to_source_file()
    |> run_check(LiveViewComponentStandards)
    |> assert_issues(3)
    |> assert_issues_match([
      %{line_no: 4, trigger: "attr"},
      %{line_no: 5, trigger: "attr"},
      %{line_no: 6, trigger: "attr"}
    ])
  end

  test "flags slot missing required: option, including when default: is given" do
    """
    defmodule SampleComponents do
      use Phoenix.Component

      slot :inner_block
      slot :actions, doc: "buttons"
      slot :footer, default: []

      def card(assigns), do: ~H"<div>{render_slot(@inner_block)}</div>"
    end
    """
    |> to_source_file()
    |> run_check(LiveViewComponentStandards)
    |> assert_issues(3)
    |> assert_issues_match([
      %{line_no: 4, trigger: "slot"},
      %{line_no: 5, trigger: "slot"},
      %{line_no: 6, trigger: "slot"}
    ])
  end

  test "flags a function component with no attr or slot declarations" do
    """
    defmodule SampleComponents do
      use Phoenix.Component

      def badge(assigns), do: ~H"<span>{@label}</span>"
    end
    """
    |> to_source_file()
    |> run_check(LiveViewComponentStandards)
    |> assert_issue(%{line_no: 4, trigger: "badge"})
  end

  test "exempts Layouts.window/1 and LiveView render/1 from requiring attr or slot" do
    """
    defmodule AkshuallyWeb.Layouts do
      use AkshuallyWeb, :html

      def window(assigns), do: ~H"<main>{@inner_content}</main>"
    end

    defmodule AkshuallyWeb.SampleLive do
      use AkshuallyWeb, :live_view

      @impl true
      def render(assigns), do: ~H"<div>ok</div>"
    end
    """
    |> to_source_file()
    |> run_check(LiveViewComponentStandards)
    |> refute_issues()
  end

  test "allows multi-clause function components when the first clause has attr or slot" do
    """
    defmodule SampleComponents do
      use Phoenix.Component

      slot :inner_block, required: true

      def wrapper(%{plain: true} = assigns), do: ~H"{render_slot(@inner_block)}"
      def wrapper(assigns), do: ~H"<div>{render_slot(@inner_block)}</div>"
    end
    """
    |> to_source_file()
    |> run_check(LiveViewComponentStandards)
    |> refute_issues()
  end

  test "allows multi-clause function components when the first clause delegates without ~H" do
    """
    defmodule SampleComponents do
      use Phoenix.Component

      attr :thread, :map, required: true

      def thread(%{thread: :remote} = assigns), do: other(assigns)
      def thread(assigns), do: ~H"<div>{@thread}</div>"
    end
    """
    |> to_source_file()
    |> run_check(LiveViewComponentStandards)
    |> refute_issues()
  end

  test "allows a static function component that reads no assigns" do
    """
    defmodule SampleComponents do
      use Phoenix.Component

      defp empty_state(assigns) do
        ~H"<p>Nothing here.</p>"
      end
    end
    """
    |> to_source_file()
    |> run_check(LiveViewComponentStandards)
    |> refute_issues()
  end

  test "allows a static function component with literal @ such as an email address" do
    """
    defmodule SampleComponents do
      use Phoenix.Component

      defp contact_link(assigns) do
        ~H"<a href=\\"mailto:hi@example.com\\">hi@example.com</a>"
      end
    end
    """
    |> to_source_file()
    |> run_check(LiveViewComponentStandards)
    |> refute_issues()
  end

  test "flags atomic-design level terminology in doc strings and identifiers of UI modules" do
    """
    defmodule SampleAtomComponents do
      @moduledoc "An organism for rendering molecules."
      use Phoenix.Component

      attr :title, :string, required: true

      @doc "A molecule card."
      def atom_card(assigns) do
        ~H"<div>{@title}</div>"
      end
    end
    """
    |> to_source_file()
    |> run_check(LiveViewComponentStandards)
    |> assert_issues(4)
    |> assert_issues_match([
      %{line_no: 1, trigger: "SampleAtomComponents"},
      %{line_no: 2, trigger: "organism"},
      %{line_no: 7, trigger: "molecule"},
      %{line_no: 8, trigger: "atom_card"}
    ])
  end

  test "flags atomic-design terminology in UI function bodies without flagging Elixir atom builtins" do
    """
    defmodule SampleComponents do
      use Phoenix.Component

      attr :kind, :atom, required: true
      attr :label, :string, required: true

      def card(assigns) do
        molecule_class = "organism-panel"
        _ = is_atom(assigns.kind)
        _ = Atom.to_string(assigns.kind)
        _ = String.to_atom(assigns.label)
        _ = String.to_existing_atom(assigns.label)

        ~H"<div class={molecule_class}>{@label}</div>"
      end
    end
    """
    |> to_source_file()
    |> run_check(LiveViewComponentStandards)
    |> assert_issues(2)
    |> assert_issues_match([
      %{line_no: 8, trigger: "molecule_class"},
      %{line_no: 8, trigger: "organism"}
    ])
  end

  test "does not flag Elixir atom types or comments in non-UI modules" do
    """
    defmodule Akshually.Socket.Connection do
      @moduledoc "Parses wire payloads without making atoms from untrusted input."

      @spec parse(atom()) :: boolean()
      def parse(value), do: is_atom(value) and Atom.to_string(value) != ""
    end
    """
    |> to_source_file()
    |> run_check(LiveViewComponentStandards)
    |> refute_issues()
  end
end
