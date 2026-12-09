import Config

# Tests keep their state, database included, in a throwaway directory
# (removed by test/test_helper.exs), never in the user's real state directory.
test_state_dir = Path.join(System.tmp_dir!(), "akshually-test-#{System.pid()}")
# No config file: a developer's own settings must not change what the tests see.
config :akshually,
  state_dir: test_state_dir,
  config_file: Path.join(test_state_dir, "no-config.toml"),
  serve_socket: false,
  # Tests fetch the pages without a Window token; `window_token_test.exs` tests the guard.
  window_guard: false,
  # Tests that need the watch of the open Pull Requests start their own.
  watch_pull_requests: false,
  # Never a real Forge: the fake, which tests program (test/support/fake_forge.ex).
  forges: %{github: Akshually.Forge.Fake, gitlab: Akshually.Forge.Fake},
  # No test reads the human's own `gh`, environment or config for a token.
  credential_sources: %{
    gh: "/nonexistent/gh",
    glab: "/nonexistent/glab",
    env: %{},
    config: "/nonexistent/config.toml"
  }

config :ash,
  policies: [show_policy_breakdowns?: true],
  disable_async?: true

# The database is the real one, on its single connection, in the throwaway state
# directory. There is no SQL sandbox: it can't run the migrations the application does at
# start on one connection, and the socket's processes share the connection anyway. Tests
# empty the tables instead (`Akshually.DataCase`).

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :akshually, AkshuallyWeb.Endpoint,
  http: [port: 4002],
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# The Window's disk check runs when a test asks for it (`send(view.pid, :check_disk)`).
config :akshually, disk_check_ms: 600_000
