defmodule Akshually.Forge.Host do
  @moduledoc """
  A Forge host the human uses: github.com by default, and each `[[hosts]]` entry of the
  config file that is turned on.
  """

  @type t :: %__MODULE__{
          kind: :github | :gitlab,
          host: String.t(),
          api_base: String.t() | nil,
          token: String.t() | nil
        }

  defstruct [:kind, :host, :api_base, :token]
end
