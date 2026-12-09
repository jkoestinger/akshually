defmodule Akshually.ConfigTest do
  use ExUnit.Case, async: true

  alias Akshually.Config
  alias Akshually.Config.Settings
  alias Akshually.TestRepo

  defp config_file(text) do
    file = Path.join(TestRepo.dir!(), "config.toml")
    File.write!(file, text)
    file
  end

  describe "the settings" do
    test "are the defaults when there is no config file" do
      missing = Path.join(TestRepo.dir!(), "config.toml")

      assert {:ok, settings} = Config.load_settings(missing)

      assert %{untracked: true, notifications: true, check_for_updates: true, hosts: []} =
               settings
    end

    test "are read from the file's keys, the rest keeping their defaults" do
      file = config_file("untracked = false\ncheck_for_updates = false\n")

      assert {:ok, settings} = Config.load_settings(file)

      assert %{untracked: false, notifications: true, check_for_updates: false} = settings
    end

    test "take Forge hosts as they are written" do
      file =
        config_file("""
        [[hosts]]
        kind = "gitlab"
        host = "gitlab.example.com"
        token = "secret"
        enabled = false
        api_base = "https://gitlab.example.com/api/v4"
        """)

      assert {:ok, %{hosts: [host]}} = Config.load_settings(file)
      assert %{"kind" => "gitlab", "host" => "gitlab.example.com", "enabled" => false} = host
    end

    test "an invalid file is an error that names the file" do
      file = config_file("untracked = [")

      assert {:error, error} = Config.load_settings(file)
      assert Exception.message(error) =~ file
      assert Exception.message(error) =~ "is not a valid akshually config"
    end

    test "a key that doesn't exist is invalid, as is a value of the wrong type" do
      for text <- ["unknown = 1\n", "untracked = \"no\"\n", "[[hosts]]\nkind = 3\nhost = \"h\"\n"] do
        file = config_file(text)

        assert {:error, error} = Config.load_settings(file)
        assert Exception.message(error) =~ file
      end
    end

    test "a file that can't be read is an error that names the file" do
      directory = TestRepo.dir!()

      assert {:error, error} = Config.load_settings(directory)
      assert Exception.message(error) =~ "can't read #{directory}"
    end
  end

  describe "where the config file is" do
    test "AKSHUALLY_CONFIG wins" do
      env = %{"AKSHUALLY_CONFIG" => "/elsewhere/c.toml", "HOME" => "/home/ann"}

      assert Settings.file(env, {:unix, :linux}) == "/elsewhere/c.toml"
    end

    test "on Linux it is under XDG_CONFIG_HOME, else ~/.config" do
      assert Settings.file(%{"XDG_CONFIG_HOME" => "/xdg", "HOME" => "/home/ann"}, {:unix, :linux}) ==
               "/xdg/akshually/config.toml"

      assert Settings.file(%{"HOME" => "/home/ann"}, {:unix, :linux}) ==
               "/home/ann/.config/akshually/config.toml"

      assert Settings.file(
               %{"XDG_CONFIG_HOME" => "relative", "HOME" => "/home/ann"},
               {:unix, :linux}
             ) ==
               "/home/ann/.config/akshually/config.toml"
    end

    test "on macOS it is under Application Support" do
      assert Settings.file(%{"HOME" => "/Users/ann"}, {:unix, :darwin}) ==
               "/Users/ann/Library/Application Support/akshually/config.toml"
    end
  end
end
