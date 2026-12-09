defmodule Akshually.InstallSecretTest do
  use ExUnit.Case, async: true

  alias Akshually.InstallSecret

  @moduletag :tmp_dir

  test "the secret is long enough to sign cookies", %{tmp_dir: dir} do
    assert byte_size(InstallSecret.fetch!(dir)) >= 64
  end

  test "the secret is generated once and stays the same on later starts", %{tmp_dir: dir} do
    first = InstallSecret.fetch!(dir)

    assert InstallSecret.fetch!(dir) == first
  end

  test "two installs have different secrets", %{tmp_dir: dir} do
    one = Path.join(dir, "one")
    two = Path.join(dir, "two")
    File.mkdir_p!(one)
    File.mkdir_p!(two)

    refute InstallSecret.fetch!(one) == InstallSecret.fetch!(two)
  end

  test "the secret's file is readable by the user only", %{tmp_dir: dir} do
    InstallSecret.fetch!(dir)

    [file] = File.ls!(dir)
    assert Bitwise.band(File.stat!(Path.join(dir, file)).mode, 0o077) == 0
  end

  test "a derived secret differs from the secret", %{tmp_dir: dir} do
    secret = InstallSecret.fetch!(dir)

    refute InstallSecret.derive(secret, "a") == secret
  end

  test "secrets derived for different purposes differ", %{tmp_dir: dir} do
    secret = InstallSecret.fetch!(dir)

    refute InstallSecret.derive(secret, "a") == InstallSecret.derive(secret, "b")
  end

  test "a stored secret that is too short is reported with what to do about it", %{tmp_dir: dir} do
    InstallSecret.fetch!(dir)
    [file] = File.ls!(dir)
    File.write!(Path.join(dir, file), "short")

    assert_raise RuntimeError, ~r/delete it/, fn -> InstallSecret.fetch!(dir) end
  end
end
