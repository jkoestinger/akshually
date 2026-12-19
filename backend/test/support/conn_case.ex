defmodule AkshuallyWeb.ConnCase do
  @moduledoc """
  The test case for tests that go through the web endpoint: `Phoenix.ConnTest` and
  `Phoenix.LiveViewTest`, over the real database (see `Akshually.DataCase`).
  """

  use ExUnit.CaseTemplate

  use Boundary, top_level?: true, check: [in: false, out: false]

  using do
    quote do
      # The default endpoint for testing
      @endpoint AkshuallyWeb.Endpoint

      use AkshuallyWeb, :verified_routes

      import Plug.Conn
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest
    end
  end

  setup do
    Akshually.DataCase.empty_tables()
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
