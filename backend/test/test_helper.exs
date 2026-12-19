# The runner is slower than the default 100 ms, and `render_async/1` waits this long too.
ExUnit.start(assert_receive_timeout: 2_000)

{:ok, _fake_forge} = Akshually.Forge.Fake.start_link([])

# Migrations are loaded again by every storage a test starts; that is not worth a warning.
Code.put_compiler_option(:ignore_module_conflict, true)

# `credo` is `runtime: false` in `mix.exs`; start it so `Credo.Test.Case` services run.
# Under `mix check`, `mix credo` has already started `Credo.Supervisor` in the same BEAM.
case Application.ensure_all_started(:credo) do
  {:ok, _} -> :ok
  {:error, {:credo, {{:already_started, _pid}, _}}} -> :ok
end

# The test env's state, database included, lives in a throwaway directory (config/test.exs).
ExUnit.after_suite(fn _ -> File.rm_rf!(Akshually.StateDir.path()) end)
