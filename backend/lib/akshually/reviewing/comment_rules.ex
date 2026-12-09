defmodule Akshually.Reviewing.CommentRules do
  @moduledoc "What a Comment may say: text, and a suggestion only on new-side lines."

  @doc "`:ok`, or why a Comment with `body` and `suggestion` can't be at `anchor`."
  @spec check(map(), String.t(), String.t() | nil) :: :ok | {:error, String.t()}
  def check(anchor, body, suggestion) do
    cond do
      String.trim(body) == "" ->
        {:error, "a Comment can't be empty"}

      suggestion != nil and not suggestible?(anchor) ->
        {:error, "only lines of the new side take a suggestion"}

      true ->
        :ok
    end
  end

  defp suggestible?(%{kind: :lines, side: :new}), do: true
  defp suggestible?(_anchor), do: false
end
