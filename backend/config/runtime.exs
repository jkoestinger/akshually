import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts. Here: the port and, in dev, live reload. The database path and the
# secrets depend on the state directory, which the application sets up when it starts
# (lib/akshually/application.ex). Nothing is read from SECRET_KEY_BASE or DATABASE_PATH.
if config_env() in [:dev, :prod] do
  # The shell passes the port it picked; 4000 is for running the backend by hand.
  port = String.to_integer(System.get_env("AKSHUALLY_PORT", "4000"))

  # An open Window's connections would otherwise keep the endpoint from stopping for 15 seconds,
  # past the shell's patience for the backend to end (and free its socket) after the Window closes.
  config :akshually, AkshuallyWeb.Endpoint,
    http: [ip: {127, 0, 0, 1}, port: port, thousand_island_options: [shutdown_timeout: 1_000]]

  # The shell's per-launch token: only the Window, which it opens with it, may reach the pages
  # (AkshuallyWeb.WindowToken). Headless runs have none and are open on loopback.
  if token = System.get_env("AKSHUALLY_TOKEN"), do: config(:akshually, window_token: token)

  # Lets tests drive the human's side over the socket (`test.state`, `test.human`).
  if System.get_env("AKSHUALLY_TEST_CONTROL"), do: config(:akshually, test_control: true)
end

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :akshually, AkshuallyWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/akshually_web/router\.ex$"E,
        ~r"lib/akshually_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end
