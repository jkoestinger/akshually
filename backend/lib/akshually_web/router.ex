defmodule AkshuallyWeb.Router do
  use AkshuallyWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {AkshuallyWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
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
