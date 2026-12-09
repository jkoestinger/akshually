defmodule Akshually.Config.Settings do
  @moduledoc """
  The human's settings, a resource over the config file and with no database. The file and
  its keys are the old app's, so an install keeps its configuration across the Update.

  Keys missing from the file keep their defaults, a missing file means all defaults, and a
  file that can't be read or isn't a valid config is an error that names it.
  """

  use Ash.Resource, otp_app: :akshually, domain: Akshually.Config

  alias Akshually.Config.Settings.Load

  actions do
    read :load do
      description "The settings in `file`, or in the config file when none is given."
      argument :file, :string
      get? true
      manual Load
    end
  end

  attributes do
    # The file the settings were read from, which is also what a resource wants as its key.
    attribute :file, :string, primary_key?: true, allow_nil?: false, public?: true

    # Whether a local Changeset includes untracked, non-ignored files. A `review` call can
    # override it.
    attribute :untracked, :boolean, allow_nil?: false, default: true, public?: true

    # Whether a Session that becomes the human's Turn while the Window is unfocused shows an
    # OS desktop notification.
    attribute :notifications, :boolean, allow_nil?: false, default: true, public?: true

    # Whether the app looks for a newer Release, at launch and then daily (ADR 0003).
    attribute :check_for_updates, :boolean, allow_nil?: false, default: true, public?: true

    # The `[[hosts]]` tables: Forge hosts beyond github.com, as written in the file.
    attribute :hosts, {:array, :map}, allow_nil?: false, default: [], public?: true
  end

  @env_var "AKSHUALLY_CONFIG"

  @doc """
  The config file for an environment map and an `:os.type/0` value: `AKSHUALLY_CONFIG`, else
  `config.toml` in the platform's configuration directory (`~/.config/akshually`, or under
  `XDG_CONFIG_HOME`, on Linux; `~/Library/Application Support/akshually` on macOS).
  """
  @spec file(%{optional(String.t()) => String.t()}, {atom(), atom()}) :: Path.t()
  def file(env, os) do
    case present(env, @env_var) do
      nil -> Path.join(config_dir(env, os), "config.toml")
      file -> file
    end
  end

  @doc "The config file of this run: the `:config_file` application setting, else `file/2`."
  @spec file() :: Path.t()
  def file do
    Application.get_env(:akshually, :config_file) || file(System.get_env(), :os.type())
  end

  defp config_dir(env, os) do
    case {present(env, "HOME"), os} do
      {nil, _} ->
        Path.join(present(env, "TMPDIR") || "/tmp", "akshually")

      {home, {_, :darwin}} ->
        Path.join([home, "Library", "Application Support", "akshually"])

      {home, _linux} ->
        Path.join(absolute(env, "XDG_CONFIG_HOME") || Path.join(home, ".config"), "akshually")
    end
  end

  # The XDG spec says a relative path is invalid and must be ignored.
  defp absolute(env, key) do
    value = present(env, key)
    if value && Path.type(value) == :absolute, do: value
  end

  defp present(env, key) do
    case Map.get(env, key) do
      nil -> nil
      "" -> nil
      value -> value
    end
  end
end
