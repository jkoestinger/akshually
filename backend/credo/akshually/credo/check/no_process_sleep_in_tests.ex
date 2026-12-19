defmodule Akshually.Credo.Check.NoProcessSleepInTests do
  @moduledoc """
  Flags `Process.sleep/1` calls in test files unless suppressed by an inline opt-out
  comment explaining why a sleep is needed to prove something does not happen:

      Process.sleep(50) # credo:allow-sleep: prove no broadcast arrives after close
  """

  use Credo.Check,
    category: :warning,
    base_priority: :high,
    explanations: [
      check: """
      Tests should not use `Process.sleep/1` to synchronise; wait on a message or
      condition with a timeout instead (`assert_receive`, `Akshually.Poll.until/2`).
      A short sleep is acceptable only to prove that something does not happen,
      marked with `# credo:allow-sleep: <reason>` on the same or preceding line.
      """
    ]

  @opt_out_regex ~r/#\s*credo:allow-sleep:\s*\S+/

  @doc false
  @impl true
  def run(%SourceFile{filename: filename} = source_file, params) do
    if test_file?(filename) do
      ctx = Context.build(source_file, params, __MODULE__)
      result = Credo.Code.prewalk(source_file, &walk/2, ctx)
      result.issues
    else
      []
    end
  end

  defp test_file?(filename) do
    String.ends_with?(filename, "_test.exs") or Regex.match?(~r/(^|\/)test\//, filename)
  end

  defp walk({{:., _, [{:__aliases__, _, alias_parts}, :sleep]}, meta, _args} = ast, ctx)
       when alias_parts in [[:Process], [:"Elixir", :Process]] do
    line_no = meta[:line]

    if opted_out?(ctx.source_file, line_no) do
      {ast, ctx}
    else
      {ast, put_issue(ctx, issue_for(ctx, line_no))}
    end
  end

  defp walk(ast, ctx), do: {ast, ctx}

  defp opted_out?(source_file, line_no) when is_integer(line_no) do
    current_line = Credo.SourceFile.line_at(source_file, line_no) || ""

    previous_line =
      if line_no > 1, do: Credo.SourceFile.line_at(source_file, line_no - 1) || "", else: ""

    Regex.match?(@opt_out_regex, current_line) or Regex.match?(@opt_out_regex, previous_line)
  end

  defp opted_out?(_source_file, _line_no), do: false

  defp issue_for(ctx, line_no) do
    format_issue(
      ctx,
      message:
        "Avoid `Process.sleep/1` in tests; synchronise on a message or condition, or document why with `# credo:allow-sleep: <reason>`.",
      trigger: "Process.sleep",
      line_no: line_no
    )
  end
end
