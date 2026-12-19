defmodule Akshually.Config do
  @moduledoc """
  The Ash domain for what the human configures: the settings in `config.toml`.

  Its resources have no database.
  """

  use Ash.Domain, otp_app: :akshually

  use Boundary, top_level?: true, deps: [], exports: [Settings]

  resources do
    resource Akshually.Config.Settings do
      define :load_settings, action: :load, args: [{:optional, :file}], get?: true
    end
  end
end
