defmodule Akshually.Reviewing.Review do
  @moduledoc """
  A Review: the examination of one Changeset, usually ending in a Verdict.

  A Session holds a Review each (several once Stacks return, ADR 0004). Its Changeset is
  not stored: it is computed from git when asked for. Only `give_verdict` and `publish` set
  the Verdict: the Session's `approve` calls the first, its `publish` the second.
  """

  use Ash.Resource,
    otp_app: :akshually,
    domain: Akshually.Reviewing,
    data_layer: AshSqlite.DataLayer

  alias Akshually.Reviewing.Session

  @verdicts [:approve, :request_changes, :feedback]

  sqlite do
    table "reviews"
    repo Akshually.Repo
  end

  actions do
    defaults [:read]

    create :open do
      accept [:session_id, :base_ref, :range, :untracked]
    end

    create :open_pull_request do
      accept [:session_id, :head_sha, :base_sha]
    end

    update :repin do
      description "The Pull Request's Review takes the commits the Forge has now (a reload)."
      accept [:head_sha, :base_sha]
    end

    update :set_options do
      description "Takes the options of the agent's latest `review` call."
      accept [:base_ref, :range, :untracked]
    end

    update :publish do
      description "A Pull Request's Review was Published: it has its Verdict and the Forge's page of it."
      accept []
      require_atomic? false
      argument :verdict, :atom, allow_nil?: false, constraints: [one_of: @verdicts]
      argument :url, :string, allow_nil?: false
      validate attribute_equals(:verdict, nil), message: "this Review has its Verdict already"
      change set_attribute(:verdict, arg(:verdict))
      change set_attribute(:published_url, arg(:url))
    end

    update :give_verdict do
      description "Gives the Verdict. On local work only an approval exists."
      accept []
      # AshSqlite can't run the validation below atomically (it has no `expr_error`).
      require_atomic? false
      argument :verdict, :atom, allow_nil?: false, constraints: [one_of: [:approve]]
      validate attribute_equals(:verdict, nil), message: "this Review has its Verdict already"
      change set_attribute(:verdict, arg(:verdict))
    end
  end

  attributes do
    uuid_v7_primary_key :id

    # Set by `give_verdict` and by nothing else.
    attribute :verdict, :atom, constraints: [one_of: @verdicts], public?: true

    # A Published Review's page on the Forge. Set by `publish`.
    attribute :published_url, :string, public?: true

    # Which local work the Changeset is made of, as the agent's `review` call asked for it
    # (`--base`, a commit range, `--untracked` / `--no-untracked`). `nil` is the default, and
    # for `untracked` the human's setting.
    attribute :base_ref, :string, public?: true
    attribute :range, :string, public?: true
    attribute :untracked, :boolean, public?: true

    # A Pull Request's Review: the commits its Changeset was fetched at, which stay put
    # until the human reloads (Publish sends its review against `head_sha`).
    attribute :head_sha, :string, public?: true
    attribute :base_sha, :string, public?: true

    create_timestamp :inserted_at
  end

  relationships do
    belongs_to :session, Session, allow_nil?: false, public?: true
  end
end
