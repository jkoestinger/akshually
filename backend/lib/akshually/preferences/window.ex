defmodule Akshually.Preferences.Window do
  @moduledoc """
  The human's preferences for the Window, kept across restarts: one row, with the Diff layout.
  """

  use Ash.Resource,
    otp_app: :akshually,
    domain: Akshually.Preferences,
    data_layer: AshSqlite.DataLayer,
    notifiers: [Ash.Notifier.PubSub]

  sqlite do
    table "preferences"
    repo Akshually.Repo
  end

  actions do
    defaults [:read]

    create :set_diff_layout do
      description "Chooses the Diff layout for the whole Window, replacing the earlier choice."
      accept [:diff_layout]
      upsert? true
      upsert_fields [:diff_layout]
    end
  end

  pub_sub do
    module AkshuallyWeb.Endpoint
    prefix "preferences"
    # Every open Window follows a change without a reload.
    publish_all :create, [], event: "changed"
  end

  attributes do
    # The only row there is.
    attribute :id, :string,
      primary_key?: true,
      allow_nil?: false,
      default: "window",
      writable?: false

    attribute :diff_layout, :atom,
      constraints: [one_of: [:stacked, :side_by_side]],
      default: :stacked,
      allow_nil?: false,
      public?: true
  end
end
