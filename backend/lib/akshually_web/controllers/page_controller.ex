defmodule AkshuallyWeb.PageController do
  use AkshuallyWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
