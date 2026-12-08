defmodule Akshually.Reviewing.Review do
  @moduledoc """
  A Review: the examination of one Changeset, usually ending in a Verdict.

  A Session holds a Review each (several once Stacks return, ADR 0004). Its Changeset is
  not stored: it is computed from git when asked for. Only `give_verdict` sets the Verdict,
  and only the Session's `approve` calls it.
  """

  use Ash.Resource,
    otp_app: :akshually,
    domain: Akshually.Reviewing,
    data_layer: AshSqlite.DataLayer

  alias Akshually.Reviewing.Session

  sqlite do
    table "reviews"
    repo Akshually.Repo
  end

  actions do
    defaults [:read]

    create :open do
      accept [:session_id]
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
    attribute :verdict, :atom, constraints: [one_of: [:approve]], public?: true

    create_timestamp :inserted_at
  end

  relationships do
    belongs_to :session, Session, allow_nil?: false, public?: true
  end
end
