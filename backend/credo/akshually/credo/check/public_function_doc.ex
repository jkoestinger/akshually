defmodule Akshually.Credo.Check.PublicFunctionDoc do
  @moduledoc """
  Checks that every public function (`def`, `defmacro`, `defdelegate`) has a `@doc`
  attribute, respecting `@doc false` and `@impl` callbacks, while exempting private
  functions (including private UI function components).
  """

  use Credo.Check,
    category: :readability,
    base_priority: :normal,
    explanations: [
      check: """
      Every public function (`def`, `defmacro`, `defdelegate`) should be documented
      with `@doc` (or explicitly hidden with `@doc false`, or marked with `@impl`).
      """
    ]

  @public_defs [:def, :defmacro, :defdelegate]
  @private_defs [:defp, :defmacrop]

  @doc false
  @impl true
  def run(%SourceFile{} = source_file, params) do
    ctx = Context.build(source_file, params, __MODULE__)
    ast = Credo.SourceFile.ast(source_file)
    ctx = walk_top(ast, ctx)
    ctx.issues
  end

  defp walk_top({:__block__, _, statements}, ctx) when is_list(statements) do
    Enum.reduce(statements, ctx, &walk_top/2)
  end

  defp walk_top({container, _, [_name, [do: body]]}, ctx)
       when container in [:defmodule, :defprotocol] do
    walk_module_body(body, ctx)
  end

  defp walk_top({:defimpl, _, _}, ctx), do: ctx
  defp walk_top(_, ctx), do: ctx

  defp walk_module_body(body, ctx) do
    statements =
      case body do
        {:__block__, _, list} when is_list(list) -> list
        single -> [single]
      end

    state = %{ctx: ctx, documented: MapSet.new(), pending_doc?: false, pending_impl?: false}
    final = Enum.reduce(statements, state, &check_statement/2)
    final.ctx
  end

  defp check_statement({:defmodule, _, [_name, [do: body]]}, state) do
    %{state | ctx: walk_module_body(body, state.ctx), pending_doc?: false, pending_impl?: false}
  end

  defp check_statement({:defprotocol, _, [_name, [do: body]]}, state) do
    %{state | ctx: walk_module_body(body, state.ctx), pending_doc?: false, pending_impl?: false}
  end

  defp check_statement({:defimpl, _, _}, state) do
    %{state | pending_doc?: false, pending_impl?: false}
  end

  defp check_statement({:@, _, [{:doc, _, [_]}]}, state) do
    %{state | pending_doc?: true}
  end

  defp check_statement({:@, _, [{:impl, _, [value]}]}, state) when value != false do
    %{state | pending_impl?: true}
  end

  defp check_statement({keyword, meta, [head | _]}, state) when keyword in @public_defs do
    case extract_signature(head) do
      {:ok, {name, arity} = sig} ->
        cond do
          state.pending_doc? or state.pending_impl? ->
            %{
              state
              | documented: MapSet.put(state.documented, sig),
                pending_doc?: false,
                pending_impl?: false
            }

          MapSet.member?(state.documented, sig) ->
            %{state | pending_doc?: false, pending_impl?: false}

          true ->
            issue = issue_for(state.ctx, meta, name, arity)

            %{
              state
              | ctx: put_issue(state.ctx, issue),
                documented: MapSet.put(state.documented, sig),
                pending_doc?: false,
                pending_impl?: false
            }
        end

      :error ->
        %{state | pending_doc?: false, pending_impl?: false}
    end
  end

  defp check_statement({keyword, _, _}, state) when keyword in @private_defs do
    %{state | pending_doc?: false, pending_impl?: false}
  end

  defp check_statement(_other, state), do: state

  defp extract_signature({:when, _, [head | _]}), do: extract_signature(head)

  defp extract_signature({name, _, args}) when is_atom(name) and is_list(args) do
    {:ok, {name, length(args)}}
  end

  defp extract_signature({name, _, nil}) when is_atom(name) do
    {:ok, {name, 0}}
  end

  defp extract_signature(_), do: :error

  defp issue_for(ctx, meta, name, arity) do
    format_issue(
      ctx,
      message: "Public function `#{name}/#{arity}` should have a `@doc` attribute.",
      trigger: name,
      line_no: meta[:line]
    )
  end
end
