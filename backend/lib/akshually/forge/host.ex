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

  @doc """
  Whether `uri` is a page of this host: the same `host` or `host:port` as configured, whatever
  the case, over http or https.
  """
  @spec serves?(t(), URI.t()) :: boolean()
  def serves?(%__MODULE__{host: host}, %URI{scheme: scheme, host: name, port: port})
      when scheme in ["http", "https"] and is_binary(name) do
    authority = if port in [nil, URI.default_port(scheme)], do: name, else: "#{name}:#{port}"
    String.downcase(authority) == String.downcase(host)
  end

  def serves?(%__MODULE__{}, %URI{}), do: false
end
