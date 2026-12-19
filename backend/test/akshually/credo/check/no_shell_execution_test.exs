defmodule Akshually.Credo.Check.NoShellExecutionTest do
  use Credo.Test.Case

  alias Akshually.Credo.Check.NoShellExecution

  test "allows System.cmd/3 and other System or :os functions" do
    """
    defmodule Sample do
      def status(dir) do
        _ = System.get_env("PATH")
        _ = :os.type()
        System.cmd("git", ["status"], cd: dir)
      end
    end
    """
    |> to_source_file()
    |> run_check(NoShellExecution)
    |> refute_issues()
  end

  test "flags System.shell/1, System.shell/2, and Elixir.System.shell/1" do
    """
    defmodule Sample do
      def a, do: System.shell("git status")
      def b(dir), do: System.shell("git status", cd: dir)
      def c, do: Elixir.System.shell("git status")
    end
    """
    |> to_source_file()
    |> run_check(NoShellExecution)
    |> assert_issues(3)
    |> assert_issues_match([
      %{line_no: 2, trigger: "System.shell"},
      %{line_no: 3, trigger: "System.shell"},
      %{line_no: 4, trigger: "System.shell"}
    ])
  end

  test "flags :os.cmd/1" do
    """
    defmodule Sample do
      def run, do: :os.cmd(~c"git status")
    end
    """
    |> to_source_file()
    |> run_check(NoShellExecution)
    |> assert_issue(%{line_no: 2, trigger: ":os.cmd"})
  end

  test "flags function captures of System.shell and :os.cmd" do
    """
    defmodule Sample do
      def runners, do: [&System.shell/1, &:os.cmd/1]
    end
    """
    |> to_source_file()
    |> run_check(NoShellExecution)
    |> assert_issues(2)
    |> assert_issues_match([
      %{line_no: 2, trigger: "System.shell"},
      %{line_no: 2, trigger: ":os.cmd"}
    ])
  end
end
