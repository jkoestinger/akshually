defmodule Mix.Tasks.Mermaid.InstallTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Mermaid.Install

  @tag :tmp_dir
  test "downloads, verifies checksums, and writes the extracted bundle", %{tmp_dir: tmp_dir} do
    bundle = "globalThis.mermaid = { version: 'test' };"
    tarball = build_tarball!(tmp_dir, "package/dist/mermaid.min.js", bundle)
    dest = Path.join(tmp_dir, "out/mermaid.min.js")

    :ok =
      Install.install(dest,
        fetch: fn _url -> tarball end,
        tarball_sha256: sha256(tarball),
        bundle_sha256: sha256(bundle)
      )

    assert File.read!(dest) == bundle
  end

  @tag :tmp_dir
  test "skips downloading under --if-missing when the existing bundle matches its checksum", %{
    tmp_dir: tmp_dir
  } do
    bundle = "globalThis.mermaid = { cached: true };"
    dest = Path.join(tmp_dir, "mermaid.min.js")
    File.write!(dest, bundle)

    :ok =
      Install.install(dest,
        if_missing: true,
        fetch: fn _url -> flunk("expected --if-missing to skip downloading a valid bundle") end,
        bundle_sha256: sha256(bundle)
      )

    assert File.read!(dest) == bundle
  end

  @tag :tmp_dir
  test "replaces a corrupted bundle under --if-missing", %{tmp_dir: tmp_dir} do
    bundle = "globalThis.mermaid = { fresh: true };"
    tarball = build_tarball!(tmp_dir, "package/dist/mermaid.min.js", bundle)
    dest = Path.join(tmp_dir, "mermaid.min.js")
    File.write!(dest, "corrupted contents")

    :ok =
      Install.install(dest,
        if_missing: true,
        fetch: fn _url -> tarball end,
        tarball_sha256: sha256(tarball),
        bundle_sha256: sha256(bundle)
      )

    assert File.read!(dest) == bundle
  end

  @tag :tmp_dir
  test "raises on tarball checksum mismatch without writing the destination", %{tmp_dir: tmp_dir} do
    bundle = "globalThis.mermaid = {};"
    tarball = build_tarball!(tmp_dir, "package/dist/mermaid.min.js", bundle)
    dest = Path.join(tmp_dir, "mermaid.min.js")

    assert_raise Mix.Error, ~r/checksum mismatch/, fn ->
      Install.install(dest,
        fetch: fn _url -> tarball end,
        tarball_sha256: String.duplicate("0", 64),
        bundle_sha256: sha256(bundle)
      )
    end

    refute File.exists?(dest)
  end

  @tag :tmp_dir
  test "raises on bundle checksum mismatch without writing the destination", %{tmp_dir: tmp_dir} do
    bundle = "globalThis.mermaid = {};"
    tarball = build_tarball!(tmp_dir, "package/dist/mermaid.min.js", bundle)
    dest = Path.join(tmp_dir, "mermaid.min.js")

    assert_raise Mix.Error, ~r/checksum mismatch for package\/dist\/mermaid\.min\.js/, fn ->
      Install.install(dest,
        fetch: fn _url -> tarball end,
        tarball_sha256: sha256(tarball),
        bundle_sha256: String.duplicate("f", 64)
      )
    end

    refute File.exists?(dest)
  end

  defp build_tarball!(tmp_dir, entry_path, content) do
    tar_path = Path.join(tmp_dir, "mermaid-#{System.unique_integer([:positive])}.tgz")

    :ok =
      :erl_tar.create(String.to_charlist(tar_path), [{String.to_charlist(entry_path), content}], [
        :compressed
      ])

    File.read!(tar_path)
  end

  defp sha256(data) do
    :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
  end
end
