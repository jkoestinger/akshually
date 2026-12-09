defmodule Akshually.Config.Settings.Load do
  @moduledoc """
  Reads `Akshually.Config.Settings` from the config file, and holds it to the keys and types
  the old app accepted: an unknown key or a value of the wrong type is an invalid config.
  A `[[hosts]]` entry is checked for its keys and their types only; what a host means is
  for the Forge code that reads it.
  """

  use Ash.Resource.ManualRead

  alias Akshually.Config.Settings

  @booleans ~w(untracked notifications check_for_updates)
  @host_strings ~w(kind host api_base token)
  @host_keys ["enabled" | @host_strings]

  @impl true
  def read(ash_query, _data_layer_query, _opts, _context) do
    file = Ash.Query.get_argument(ash_query, :file) || Settings.file()

    with {:ok, table} <- table(file),
         {:ok, attributes} <- validate(table) do
      {:ok, [struct!(Settings, Map.put(attributes, :file, file))]}
    else
      {:error, :unreadable, reason} ->
        {:error, "can't read #{file}: #{:file.format_error(reason)}"}

      {:error, :invalid, reason} ->
        {:error, "#{file} is not a valid akshually config: #{reason}"}
    end
  end

  defp table(file) do
    case File.read(file) do
      {:ok, text} -> decode(text)
      {:error, :enoent} -> {:ok, %{}}
      {:error, reason} -> {:error, :unreadable, reason}
    end
  end

  defp decode(text) do
    case TomlElixir.decode(text) do
      {:ok, table} -> {:ok, table}
      {:error, error} -> {:error, :invalid, reason(error)}
    end
  end

  defp validate(table) do
    with :ok <- known_keys(table, ["hosts" | @booleans]),
         :ok <- booleans(table, @booleans),
         {:ok, hosts} <- hosts(Map.get(table, "hosts", [])) do
      attributes =
        for key <- @booleans, Map.has_key?(table, key), into: %{hosts: hosts} do
          {String.to_existing_atom(key), Map.fetch!(table, key)}
        end

      {:ok, attributes}
    end
  end

  defp known_keys(table, allowed) do
    case Map.keys(table) -- allowed do
      [] -> :ok
      [key | _] -> invalid("unknown field `#{key}`")
    end
  end

  defp booleans(table, keys) do
    Enum.find_value(keys, :ok, fn key ->
      case Map.get(table, key) do
        value when is_nil(value) or is_boolean(value) -> nil
        _other -> invalid("`#{key}` must be true or false")
      end
    end)
  end

  defp hosts(hosts) when is_list(hosts) do
    Enum.reduce_while(hosts, {:ok, hosts}, fn host, ok ->
      case host(host) do
        :ok -> {:cont, ok}
        error -> {:halt, error}
      end
    end)
  end

  defp hosts(_other), do: invalid("`hosts` must be a list of tables")

  defp host(%{} = host) do
    with :ok <- known_keys(host, @host_keys),
         :ok <- strings(host) do
      booleans(host, ["enabled"])
    end
  end

  defp host(_other), do: invalid("`hosts` must be a list of tables")

  defp strings(host) do
    Enum.find_value(@host_strings, :ok, fn key ->
      case Map.get(host, key) do
        value when is_binary(value) -> nil
        nil when key in ["api_base", "token"] -> nil
        _other -> invalid("a host's `#{key}` must be a string")
      end
    end)
  end

  defp invalid(message), do: {:error, :invalid, message}

  defp reason(%{__exception__: true} = error), do: Exception.message(error)
  defp reason(other), do: inspect(other)
end
