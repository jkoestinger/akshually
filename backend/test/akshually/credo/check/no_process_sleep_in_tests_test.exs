defmodule Akshually.Credo.Check.NoProcessSleepInTestsTest do
  use Credo.Test.Case

  alias Akshually.Credo.Check.NoProcessSleepInTests

  test "flags Process.sleep in test files" do
    """
    defmodule SampleTest do
      use ExUnit.Case

      test "waits" do
        Process.sleep(50)
      end
    end
    """
    |> to_source_file("test/sample_test.exs")
    |> run_check(NoProcessSleepInTests)
    |> assert_issue(%{line_no: 5, trigger: "Process.sleep"})
  end

  test "flags Process.sleep in test/support files" do
    """
    defmodule SampleSupport do
      def wait, do: Process.sleep(10)
    end
    """
    |> to_source_file("test/support/sample_support.ex")
    |> run_check(NoProcessSleepInTests)
    |> assert_issue(%{line_no: 2, trigger: "Process.sleep"})
  end

  test "ignores Process.sleep in production lib files" do
    """
    defmodule Akshually.Socket.Listener do
      def retry, do: Process.sleep(50)
    end
    """
    |> to_source_file("lib/akshually/socket/listener.ex")
    |> run_check(NoProcessSleepInTests)
    |> refute_issues()
  end

  test "allows Process.sleep with an inline opt-out comment explaining why" do
    """
    defmodule SampleTest do
      use ExUnit.Case

      test "proves no message arrives" do
        Process.sleep(50) # credo:allow-sleep: prove no broadcast fires after close
      end

      test "proves nothing happens with preceding comment" do
        # credo:allow-sleep: prove no retry starts once stopped
        Process.sleep(50)
      end
    end
    """
    |> to_source_file("test/sample_test.exs")
    |> run_check(NoProcessSleepInTests)
    |> refute_issues()
  end

  test "flags Process.sleep when the opt-out comment has no reason or is a plain comment" do
    """
    defmodule SampleTest do
      use ExUnit.Case

      test "missing reason" do
        Process.sleep(50) # credo:allow-sleep:
      end

      test "plain comment" do
        # wait for background task
        Process.sleep(50)
      end
    end
    """
    |> to_source_file("test/sample_test.exs")
    |> run_check(NoProcessSleepInTests)
    |> assert_issues(2)
    |> assert_issues_match([
      %{line_no: 5, trigger: "Process.sleep"},
      %{line_no: 10, trigger: "Process.sleep"}
    ])
  end
end
