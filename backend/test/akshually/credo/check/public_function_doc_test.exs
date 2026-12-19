defmodule Akshually.Credo.Check.PublicFunctionDocTest do
  use Credo.Test.Case

  alias Akshually.Credo.Check.PublicFunctionDoc

  test "flags a public def missing @doc" do
    """
    defmodule Sample do
      @moduledoc "A sample."

      def greet(name), do: "hello " <> name
    end
    """
    |> to_source_file()
    |> run_check(PublicFunctionDoc)
    |> assert_issue(%{line_no: 4, trigger: "greet"})
  end

  test "allows a public def with @doc" do
    """
    defmodule Sample do
      @moduledoc "A sample."

      @doc "Greets someone."
      def greet(name), do: "hello " <> name
    end
    """
    |> to_source_file()
    |> run_check(PublicFunctionDoc)
    |> refute_issues()
  end

  test "allows a public def with @doc false" do
    """
    defmodule Sample do
      @moduledoc "A sample."

      @doc false
      def internal_hook, do: :ok
    end
    """
    |> to_source_file()
    |> run_check(PublicFunctionDoc)
    |> refute_issues()
  end

  test "allows a public def with @impl true or @impl Module" do
    """
    defmodule Sample do
      @moduledoc "A sample."

      @impl true
      def init(arg), do: {:ok, arg}

      @impl GenServer
      def handle_call(_msg, _from, state), do: {:reply, :ok, state}
    end
    """
    |> to_source_file()
    |> run_check(PublicFunctionDoc)
    |> refute_issues()
  end

  test "flags a public def with @impl false and no @doc" do
    """
    defmodule Sample do
      @moduledoc "A sample."

      @impl false
      def helper, do: :ok
    end
    """
    |> to_source_file()
    |> run_check(PublicFunctionDoc)
    |> assert_issue(%{line_no: 5, trigger: "helper"})
  end

  test "flags defmacro and defdelegate missing @doc and allows them with @doc" do
    """
    defmodule Sample do
      @moduledoc "A sample."

      defmacro undocumented_macro(x), do: x
      defdelegate undocumented_delegate(x), to: Other

      @doc "Documented macro."
      defmacro documented_macro(x), do: x

      @doc false
      defdelegate documented_delegate(x), to: Other
    end
    """
    |> to_source_file()
    |> run_check(PublicFunctionDoc)
    |> assert_issues(2)
    |> assert_issues_match([
      %{line_no: 4, trigger: "undocumented_macro"},
      %{line_no: 5, trigger: "undocumented_delegate"}
    ])
  end

  test "exempts private functions including private UI function components" do
    """
    defmodule Sample do
      @moduledoc "A sample."
      use Phoenix.Component

      attr :label, :string, required: true

      defp private_badge(assigns) do
        ~H"<span>{@label}</span>"
      end

      defp helper(x), do: x
      defmacrop private_macro(x), do: x
    end
    """
    |> to_source_file()
    |> run_check(PublicFunctionDoc)
    |> refute_issues()
  end

  test "allows multi-clause public functions when the first clause has @doc" do
    """
    defmodule Sample do
      @moduledoc "A sample."

      @doc "Handles values."
      def handle(a, b \\\\ 1)
      def handle(:ok, b), do: b
      def handle(:error, _b) when is_integer(1), do: 0
    end
    """
    |> to_source_file()
    |> run_check(PublicFunctionDoc)
    |> refute_issues()
  end

  test "flags an undocumented multi-clause public function once" do
    """
    defmodule Sample do
      @moduledoc "A sample."

      def handle(:ok), do: 1
      def handle(:error), do: 0
    end
    """
    |> to_source_file()
    |> run_check(PublicFunctionDoc)
    |> assert_issue(%{line_no: 4, trigger: "handle"})
  end

  test "allows @spec, attr, and slot between @doc and def" do
    """
    defmodule Sample do
      @moduledoc "A sample."
      use Phoenix.Component

      @doc "Renders a card."
      attr :title, :string, required: true
      slot :inner_block, required: true
      @spec card(map()) :: Phoenix.LiveView.Rendered.t()
      def card(assigns), do: ~H"<div>{@title}</div>"
    end
    """
    |> to_source_file()
    |> run_check(PublicFunctionDoc)
    |> refute_issues()
  end

  test "skips defs inside quote and defimpl blocks" do
    """
    defmodule Sample do
      @moduledoc "A sample."

      @doc false
      defmacro __using__(_opts) do
        quote do
          def injected, do: :ok
        end
      end
    end

    defimpl String.Chars, for: Sample do
      def to_string(_), do: "sample"
    end
    """
    |> to_source_file()
    |> run_check(PublicFunctionDoc)
    |> refute_issues()
  end
end
