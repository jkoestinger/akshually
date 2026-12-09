defmodule Akshually.Forge.PullRequest do
  @moduledoc """
  A Pull Request in Forge-neutral terms: where it is (`host`, `repo` as `owner/repo`,
  `number`) and what the Forge says about it. The domain never sees a Forge's own shape.

  `head_sha` is the commit its Changeset shows, `base_sha` the commit it was compared
  against when fetched (the target branch's tip on GitHub). `state` is whether the Forge
  still has it open, or it was merged or closed there.
  """

  @type t :: %__MODULE__{
          host: String.t(),
          repo: String.t(),
          number: pos_integer(),
          url: String.t() | nil,
          title: String.t() | nil,
          author: String.t() | nil,
          head_branch: String.t() | nil,
          base_branch: String.t() | nil,
          head_sha: String.t() | nil,
          base_sha: String.t() | nil,
          state: :open | :merged | :closed
        }

  defstruct [
    :host,
    :repo,
    :number,
    :url,
    :title,
    :author,
    :head_branch,
    :base_branch,
    :head_sha,
    :base_sha,
    state: :open
  ]
end
