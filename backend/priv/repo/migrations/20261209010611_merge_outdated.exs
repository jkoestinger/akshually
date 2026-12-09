defmodule Akshually.Repo.Migrations.MergeOutdated do
  @moduledoc """
  Brings the Thread snapshot level with the `outdated` column, which `ChangesetChanges` adds.

  The Conversation migration was generated before that one was merged, so its snapshot did
  not know the column; the table already has it, so there is nothing to change.
  """

  use Ecto.Migration

  def up, do: :ok

  def down, do: :ok
end
