defmodule Akshually.Credo.AstHelpers do
  @moduledoc """
  Shared AST helpers for Akshually's custom Credo checks.
  """

  @doc """
  Extracts `{name, arity}` from a function, macro, or delegate head AST (unwrapping any `when` guard).
  Returns `:error` when `head` is not a recognisable signature.
  """
  @spec extract_signature(Macro.t()) :: {:ok, {atom(), non_neg_integer()}} | :error
  def extract_signature({:when, _, [head | _]}), do: extract_signature(head)

  def extract_signature({name, _, args}) when is_atom(name) and is_list(args) do
    {:ok, {name, length(args)}}
  end

  def extract_signature({name, _, nil}) when is_atom(name) do
    {:ok, {name, 0}}
  end

  def extract_signature(_), do: :error

  @doc """
  Unwraps a `{:__block__, _, statements}` AST node into its list of statements,
  or wraps a single expression in a one-element list.
  """
  @spec unwrap_block(Macro.t()) :: [Macro.t()]
  def unwrap_block({:__block__, _, list}) when is_list(list), do: list
  def unwrap_block(single), do: [single]
end
