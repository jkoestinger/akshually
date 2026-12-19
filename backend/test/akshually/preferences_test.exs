defmodule Akshually.PreferencesTest do
  use Akshually.DataCase

  alias Akshually.Preferences
  alias Akshually.PubSub

  test "the Diff layout is stacked until the human chooses another" do
    assert Preferences.diff_layout() == :stacked
  end

  test "the chosen Diff layout is kept, and replaced by the next choice" do
    assert {:ok, :side_by_side} = Preferences.set_diff_layout(:side_by_side)
    assert Preferences.diff_layout() == :side_by_side

    assert {:ok, :stacked} = Preferences.set_diff_layout(:stacked)
    assert Preferences.diff_layout() == :stacked
  end

  test "there is no third Diff layout" do
    assert {:error, _} = Preferences.set_diff_layout(:diagonal)
    assert Preferences.diff_layout() == :stacked
  end

  test "a change is broadcast, so every open Window follows" do
    PubSub.subscribe("preferences")

    {:ok, _} = Preferences.set_diff_layout(:side_by_side)

    assert_receive %Phoenix.Socket.Broadcast{topic: "preferences", event: "changed"}
  end
end
