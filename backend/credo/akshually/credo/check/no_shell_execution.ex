defmodule Akshually.Credo.Check.NoShellExecution do
  @moduledoc """
  Forbids shell-string execution via `System.shell/1`, `System.shell/2`, and `:os.cmd/1`.

  Shelling out should always pass arguments as a list through `System.cmd/3`.
  """

  use Credo.Check,
    category: :warning,
    base_priority: :high,
    explanations: [
      check: """
      Avoid `System.shell/1,2` and `:os.cmd/1`, which pass commands through a shell string.
      Pass arguments as a list with `System.cmd/3` instead.
      """
    ]

  @doc false
  @impl true
  def run(%SourceFile{} = source_file, params) do
    ctx = Context.build(source_file, params, __MODULE__)
    result = Credo.Code.prewalk(source_file, &walk/2, ctx)
    result.issues
  end

  defp walk({{:., _, [{:__aliases__, _, alias_parts}, :shell]}, meta, _args} = ast, ctx)
       when alias_parts in [[:System], [:"Elixir", :System]] do
    {ast, put_issue(ctx, issue_for(ctx, meta, "System.shell"))}
  end

  defp walk({{:., _, [:os, :cmd]}, meta, _args} = ast, ctx) do
    {ast, put_issue(ctx, issue_for(ctx, meta, ":os.cmd"))}
  end

  defp walk(ast, ctx), do: {ast, ctx}

  defp issue_for(ctx, meta, trigger) do
    format_issue(
      ctx,
      message: "Avoid `#{trigger}`; pass arguments as a list with `System.cmd/3`.",
      trigger: trigger,
      line_no: meta[:line]
    )
  end
end
