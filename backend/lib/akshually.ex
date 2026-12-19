defmodule Akshually do
  @moduledoc """
  Akshually's backend: the review logic of a human and a coding agent reviewing changes
  together, and the Window that shows it.

  The review logic is the `Akshually.Reviewing` domain, kept in a SQLite database in the
  state directory (`Akshually.StateDir`). `AkshuallyWeb` serves the Window over loopback.
  """

  use Boundary, deps: [], exports: []
end
