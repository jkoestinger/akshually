defmodule Akshually.Preferences do
  @moduledoc """
  The Ash domain for the human's preferences: today the Diff layout, one for the whole
  Window, kept across restarts. Changes are broadcast on the topic `"preferences"`.
  """

  use Ash.Domain, otp_app: :akshually

  use Boundary,
    top_level?: true,
    deps: [
      Akshually.PubSub,
      Akshually.Repo
    ],
    exports: [Window]

  alias Akshually.Preferences.Window

  resources do
    resource Window do
      define :create_window_preferences, action: :set_diff_layout, args: [:diff_layout]
    end
  end

  @doc "How the Window shows old and new lines: `:stacked` until the human chooses `:side_by_side`."
  @spec diff_layout() :: :stacked | :side_by_side
  def diff_layout do
    case Ash.read_first!(Window) do
      nil -> :stacked
      %Window{diff_layout: layout} -> layout
    end
  end

  @doc "Chooses the Diff layout for the whole Window."
  @spec set_diff_layout(:stacked | :side_by_side) ::
          {:ok, :stacked | :side_by_side} | {:error, Exception.t()}
  def set_diff_layout(layout) do
    with {:ok, %Window{diff_layout: layout}} <- create_window_preferences(layout),
         do: {:ok, layout}
  end
end
