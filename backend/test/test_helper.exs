# The runner is slower than the default 100 ms, and `render_async/1` waits this long too.
ExUnit.start(assert_receive_timeout: 2_000)
Ecto.Adapters.SQL.Sandbox.mode(Akshually.Repo, :manual)

# The test env's state, database included, lives in a throwaway directory (config/test.exs).
ExUnit.after_suite(fn _ -> File.rm_rf!(Akshually.StateDir.path()) end)
