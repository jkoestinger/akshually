defmodule Akshually.InstallSecret do
  @moduledoc """
  The secret that signs this install's cookies and LiveView sessions.

  It is generated on first start, kept in the state directory in a file only the user can
  read, and reused on later starts. It is never read from the environment: nothing outside
  the install needs to know it, and a value passed in the environment would show up in the
  process list.
  """

  use Boundary, top_level?: true, deps: [], exports: []

  @file_name "install-secret"
  # 512 random bits: more than enough, and its base64 form is 88 characters, past the 64
  # that Phoenix demands below.
  @bytes 64
  # Phoenix refuses a `secret_key_base` shorter than this.
  @min_length 64

  @doc """
  The install's secret, generated and stored in `state_dir` when it doesn't exist yet.

  Raises when the stored file can't be used. The message says to delete it: the cost is
  that open Window sessions must sign in again.
  """
  @spec fetch!(Path.t()) :: String.t()
  def fetch!(state_dir) do
    path = Path.join(state_dir, @file_name)

    case File.read(path) do
      {:ok, secret} ->
        validate!(secret, path)

      {:error, :enoent} ->
        create!(path)

      {:error, reason} ->
        raise "can't read the install secret #{path} (#{:file.format_error(reason)}); delete it to generate a new one"
    end
  end

  @doc """
  Derives a secret for one `purpose` from the install's `secret`, so that no purpose shares
  a key with another.
  """
  @spec derive(String.t(), String.t()) :: String.t()
  def derive(secret, purpose) do
    :crypto.mac(:hmac, :sha256, secret, purpose) |> Base.encode64(padding: false)
  end

  defp validate!(secret, path) do
    if byte_size(secret) >= @min_length do
      secret
    else
      raise "the install secret #{path} is too short to use; delete it to generate a new one"
    end
  end

  # Written to a temporary file and moved into place, so a crash never leaves a
  # half-written secret. Erlang can't open a file with a mode, so the empty file is made
  # private first and the secret only goes in after: it is never in a readable file.
  defp create!(path) do
    secret = @bytes |> :crypto.strong_rand_bytes() |> Base.encode64()
    tmp = path <> ".tmp"

    File.rm(tmp)
    File.write!(tmp, "", [:exclusive])
    File.chmod!(tmp, 0o600)
    File.write!(tmp, secret)
    File.rename!(tmp, path)
    secret
  end
end
