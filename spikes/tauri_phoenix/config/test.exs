import Config

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :tauri_phoenix, TauriPhoenixWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "1YPBWXT+Q4ymd6Gc51qI1Nxtcjq3oZP1fSmg5Wbagva2+c/OZIbcwHxUzvJL5+Zj",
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
