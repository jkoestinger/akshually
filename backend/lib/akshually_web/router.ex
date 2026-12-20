defmodule AkshuallyWeb.Router do
  use AkshuallyWeb, :router

  # Blocks outbound network requests from rendered markdown or Mermaid SVGs while allowing
  # inline styles/scripts needed by Phoenix/Mermaid and the local LiveView WebSocket.
  @csp "default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; " <>
         "script-src 'self' 'unsafe-inline'; font-src 'self' data:; " <>
         "connect-src 'self' ws://127.0.0.1:* ws://localhost:*; " <>
         "object-src 'none'; frame-ancestors 'none'"

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {AkshuallyWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers, %{"content-security-policy" => @csp}
  end

  scope "/", AkshuallyWeb do
    pipe_through :browser

    live_session :window,
      on_mount: [AkshuallyWeb.SessionLive.Sidebar, AkshuallyWeb.UpdateNotice],
      layout: {AkshuallyWeb.Layouts, :window} do
      live "/", SessionLive.Index
      live "/sessions/:id", SessionLive.Show
    end
  end
end
