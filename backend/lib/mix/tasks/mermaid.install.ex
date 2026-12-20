defmodule Mix.Tasks.Mermaid.Install do
  @shortdoc "Installs the pinned prebuilt Mermaid JS bundle into _build/"

  @moduledoc """
  Downloads the pinned prebuilt `mermaid.min.js` bundle from the npm registry,
  verifies its SHA-256 checksums, and writes it to `_build/mermaid.min.js` so
  asset builds can copy it into `priv/static/assets/js/` for offline lazy
  loading with no Node/npm toolchain.

  Pass `--if-missing` to skip downloading when `_build/mermaid.min.js` already
  exists with the expected checksum.
  """

  use Boundary, top_level?: true, deps: [], exports: []
  use Mix.Task

  @version "11.12.3"
  @url "https://registry.npmjs.org/mermaid/-/mermaid-#{@version}.tgz"
  @tarball_sha256 "b9accb9553f706e775428b80fdc12995a1531aef4d176341fd2e4642cfcc2d4d"
  @bundle_sha256 "71dc54e481779b526de5e615c2eb00c99fa5acb75da9c5524d02e333d2fda89a"
  @tar_entry "package/dist/mermaid.min.js"

  # Generous network timeouts for downloading the ~2.8 MB bundle on slower connections.
  @timeout 120_000
  @connect_timeout 15_000

  @doc "Returns the path under `_build/` where the prebuilt Mermaid bundle is stored."
  @spec bundle_path() :: String.t()
  def bundle_path do
    Path.join(Path.dirname(Mix.Project.build_path()), "mermaid.min.js")
  end

  @doc "Installs the pinned Mermaid bundle unless `--if-missing` is passed and it is already valid."
  @spec run([String.t()]) :: :ok
  @impl Mix.Task
  def run(args) do
    {opts, _rest} = OptionParser.parse!(args, strict: [if_missing: :boolean])
    install(bundle_path(), opts)
  end

  @doc """
  Installs the Mermaid bundle to `dest`.

  Accepts `:if_missing` to skip downloading when `dest` already matches the expected
  SHA-256 digest, plus `:fetch`, `:tarball_sha256`, and `:bundle_sha256` overrides
  for tests.
  """
  @spec install(Path.t(), keyword()) :: :ok
  def install(dest, opts \\ []) do
    bundle_sha256 = Keyword.get(opts, :bundle_sha256, @bundle_sha256)

    if Keyword.get(opts, :if_missing, false) and valid_bundle?(dest, bundle_sha256) do
      :ok
    else
      fetch = Keyword.get(opts, :fetch, &fetch!/1)
      tarball_sha256 = Keyword.get(opts, :tarball_sha256, @tarball_sha256)

      download_and_extract!(dest, fetch, tarball_sha256, bundle_sha256)
    end
  end

  defp valid_bundle?(path, expected_sha256) do
    case File.read(path) do
      {:ok, content} -> sha256(content) == expected_sha256
      {:error, _reason} -> false
    end
  end

  defp download_and_extract!(dest, fetch, tarball_sha256, bundle_sha256) do
    Mix.shell().info("Downloading mermaid #{@version} from #{@url}")
    tarball = fetch.(@url)
    verify_sha256!(tarball, tarball_sha256, "mermaid-#{@version}.tgz")

    bundle = extract_bundle!(tarball)
    verify_sha256!(bundle, bundle_sha256, @tar_entry)

    File.mkdir_p!(Path.dirname(dest))
    tmp = dest <> ".tmp"
    File.write!(tmp, bundle)
    File.rename!(tmp, dest)

    Mix.shell().info("Installed mermaid #{@version} to #{dest}")
    :ok
  end

  defp fetch!(url) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)

    host = url |> URI.parse() |> Map.fetch!(:host) |> String.to_charlist()

    http_opts = [
      timeout: @timeout,
      connect_timeout: @connect_timeout,
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        server_name_indication: host,
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    ]

    case :httpc.request(:get, {String.to_charlist(url), []}, http_opts, body_format: :binary) do
      {:ok, {{_version, 200, _reason}, _headers, body}} ->
        body

      {:ok, {{_version, status, reason}, _headers, _body}} ->
        Mix.raise("failed to download mermaid #{@version}: HTTP #{status} #{reason}")

      {:error, reason} ->
        Mix.raise("failed to download mermaid #{@version}: #{inspect(reason)}")
    end
  end

  defp extract_bundle!(tarball) do
    entry = String.to_charlist(@tar_entry)

    case :erl_tar.extract({:binary, tarball}, [:compressed, :memory, {:files, [entry]}]) do
      {:ok, [{^entry, bundle}]} ->
        bundle

      other ->
        Mix.raise("failed to extract #{@tar_entry} from tarball: #{inspect(other)}")
    end
  end

  defp verify_sha256!(data, expected, label) do
    actual = sha256(data)

    if actual != expected do
      Mix.raise("checksum mismatch for #{label}: expected #{expected}, got #{actual}")
    end
  end

  defp sha256(data) do
    :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
  end
end
