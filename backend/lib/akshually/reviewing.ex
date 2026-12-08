defmodule Akshually.Reviewing do
  @moduledoc """
  The Ash domain for reviewing: Sessions, Reviews, Rounds, Threads and Comments.

  Its code interface is the single entry point to the review logic. LiveView and the
  socket call it and never touch the repo or the database. Resources come in later
  slices; there are none yet.
  """

  use Ash.Domain, otp_app: :akshually

  resources do
  end
end
