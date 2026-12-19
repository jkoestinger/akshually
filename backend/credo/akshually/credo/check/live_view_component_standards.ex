defmodule Akshually.Credo.Check.LiveViewComponentStandards do
  @moduledoc """
  Enforces LiveView function component standards:

  - Every `attr` declaration includes `required: true` or `default:` (global `:global`
    attributes are exempt).
  - Every `slot` declaration includes an explicit `required:` option (or `default:`).
  - Every function component rendering `~H` declares at least one `attr` or `slot`,
    exempting `Layouts.window/1` and LiveView `render/1` callbacks.
  - Atomic-design level terminology (`atom`, `molecule`, `organism`) does not appear in
    UI module names, function names, attribute/slot names, or `@moduledoc`/`@doc` strings.
  """

  use Credo.Check,
    category: :design,
    base_priority: :normal,
    explanations: [
      check: """
      LiveView function components must declare every `attr` with `required: true` or
      `default:` (except `:global`), every `slot` with `required:`, and avoid atomic-design
      level terminology (`atom`, `molecule`, `organism`) in code and documentation.
      """
    ]

  @atomic_word_regex ~r/\b(atoms?|molecules?|organisms?)\b/i
  @atomic_ident_segments MapSet.new([
                           "atom",
                           "atoms",
                           "molecule",
                           "molecules",
                           "organism",
                           "organisms"
                         ])
  @elixir_atom_builtins MapSet.new(["is_atom", "to_atom", "to_existing_atom"])
  @ui_use_modules [
    [:Phoenix, :Component],
    [:Phoenix, :LiveView],
    [:Phoenix, :LiveComponent],
    [:AkshuallyWeb]
  ]

  @doc false
  @impl true
  def run(%SourceFile{} = source_file, params) do
    ctx = Context.build(source_file, params, __MODULE__)
    ast = Credo.SourceFile.ast(source_file)
    ctx = walk_top(ast, ctx)
    ctx.issues
  end

  defp walk_top({:__block__, _, statements}, ctx) when is_list(statements) do
    Enum.reduce(statements, ctx, &walk_top/2)
  end

  defp walk_top({:defmodule, mod_meta, [mod_alias, [do: body]]}, ctx) do
    statements = unwrap_block(body)

    if ui_module?(statements) do
      mod_parts = alias_parts(mod_alias)

      ctx =
        ctx
        |> check_module_name(mod_alias, mod_meta)
        |> check_ui_statements(mod_parts, statements)

      ctx
    else
      # Still check any nested modules inside non-UI modules.
      Enum.reduce(statements, ctx, fn
        {:defmodule, _, _} = nested, acc -> walk_top(nested, acc)
        _, acc -> acc
      end)
    end
  end

  defp walk_top(_, ctx), do: ctx

  defp ui_module?(statements) do
    Enum.any?(statements, fn
      {:use, _, [{:__aliases__, _, parts} | _]} -> parts in @ui_use_modules
      {:attr, _, _} -> true
      {:slot, _, _} -> true
      {kind, _, [_, [do: body]]} when kind in [:def, :defp] -> contains_heex?(body)
      _ -> false
    end)
  end

  defp check_module_name(ctx, {:__aliases__, meta, parts}, fallback_meta) do
    Enum.reduce(parts, ctx, fn part, acc ->
      part_str = Atom.to_string(part)

      if atomic_identifier?(part_str) do
        put_issue(acc, atomic_term_issue(acc, meta[:line] || fallback_meta[:line], part_str))
      else
        acc
      end
    end)
  end

  defp check_module_name(ctx, _, _), do: ctx

  defp check_ui_statements(ctx, mod_parts, statements) do
    state = %{
      ctx: ctx,
      mod_parts: mod_parts,
      pending_decl?: false,
      declared_components: MapSet.new()
    }

    final = Enum.reduce(statements, state, &check_statement/2)
    final.ctx
  end

  defp check_statement({:defmodule, _, _} = nested, state) do
    %{state | ctx: walk_top(nested, state.ctx), pending_decl?: false}
  end

  defp check_statement({:@, meta, [{doc_attr, _, [doc_str]}]}, state)
       when doc_attr in [:moduledoc, :doc] and is_binary(doc_str) do
    %{state | ctx: check_doc_string(state.ctx, doc_str, meta[:line])}
  end

  defp check_statement({:attr, meta, args}, state) when is_list(args) do
    ctx = check_attr(state.ctx, meta, args)
    %{state | ctx: ctx, pending_decl?: true}
  end

  defp check_statement({:slot, meta, args}, state) when is_list(args) do
    ctx = check_slot(state.ctx, meta, args)
    %{state | ctx: ctx, pending_decl?: true}
  end

  defp check_statement({kind, meta, [head, [do: body]]}, state) when kind in [:def, :defp] do
    case extract_signature(head) do
      {:ok, {name, arity}} ->
        ctx = check_identifier_name(state.ctx, name, meta[:line])

        state =
          if arity == 1 and state.pending_decl? do
            %{
              state
              | ctx: ctx,
                declared_components: MapSet.put(state.declared_components, {name, 1})
            }
          else
            %{state | ctx: ctx}
          end

        if arity == 1 and heex_reads_assigns?(body) and
             not exempt_component?(state.mod_parts, name) do
          handle_component_def(state, name, meta[:line])
        else
          %{state | pending_decl?: false}
        end

      :error ->
        %{state | pending_decl?: false}
    end
  end

  defp check_statement({kind, meta, [head]}, state) when kind in [:def, :defp] do
    case extract_signature(head) do
      {:ok, {name, _arity}} ->
        ctx = check_identifier_name(state.ctx, name, meta[:line])
        %{state | ctx: ctx}

      :error ->
        state
    end
  end

  defp check_statement(_, state), do: state

  defp handle_component_def(state, name, line_no) do
    sig = {name, 1}

    cond do
      state.pending_decl? ->
        %{
          state
          | declared_components: MapSet.put(state.declared_components, sig),
            pending_decl?: false
        }

      MapSet.member?(state.declared_components, sig) ->
        %{state | pending_decl?: false}

      true ->
        issue =
          format_issue(
            state.ctx,
            message: "Function component `#{name}/1` should declare its `attr` or `slot` inputs.",
            trigger: name,
            line_no: line_no
          )

        %{
          state
          | ctx: put_issue(state.ctx, issue),
            declared_components: MapSet.put(state.declared_components, sig),
            pending_decl?: false
        }
    end
  end

  defp exempt_component?(_mod_parts, :render), do: true
  defp exempt_component?(mod_parts, :window), do: List.last(mod_parts) == :Layouts
  defp exempt_component?(_mod_parts, _name), do: false

  defp check_attr(ctx, meta, [name, :global | rest]) do
    ctx
    |> check_identifier_name(name, meta[:line])
    |> check_doc_opt(rest, meta[:line])
  end

  defp check_attr(ctx, meta, [name, _type]) do
    ctx
    |> check_identifier_name(name, meta[:line])
    |> put_issue(attr_issue(ctx, meta[:line], name))
  end

  defp check_attr(ctx, meta, [name, _type, opts]) when is_list(opts) do
    ctx =
      ctx
      |> check_identifier_name(name, meta[:line])
      |> check_doc_opt([opts], meta[:line])

    if Keyword.get(opts, :required) == true or Keyword.has_key?(opts, :default) do
      ctx
    else
      put_issue(ctx, attr_issue(ctx, meta[:line], name))
    end
  end

  defp check_attr(ctx, _meta, _args), do: ctx

  defp check_slot(ctx, meta, [name]) do
    ctx
    |> check_identifier_name(name, meta[:line])
    |> put_issue(slot_issue(ctx, meta[:line], name))
  end

  defp check_slot(ctx, meta, [name, opts]) when is_list(opts) do
    {do_block, opts} = Keyword.pop(opts, :do)
    ctx = check_slot_opts(ctx, meta, name, opts)
    check_slot_block(ctx, do_block)
  end

  defp check_slot(ctx, meta, [name, opts, [do: do_block]]) when is_list(opts) do
    ctx = check_slot_opts(ctx, meta, name, opts)
    check_slot_block(ctx, do_block)
  end

  defp check_slot(ctx, _meta, _args), do: ctx

  defp check_slot_opts(ctx, meta, name, opts) do
    ctx =
      ctx
      |> check_identifier_name(name, meta[:line])
      |> check_doc_opt([opts], meta[:line])

    if Keyword.has_key?(opts, :required) or Keyword.has_key?(opts, :default) do
      ctx
    else
      put_issue(ctx, slot_issue(ctx, meta[:line], name))
    end
  end

  defp check_slot_block(ctx, nil), do: ctx

  defp check_slot_block(ctx, block) do
    Enum.reduce(unwrap_block(block), ctx, fn
      {:attr, meta, args}, acc when is_list(args) -> check_attr(acc, meta, args)
      _, acc -> acc
    end)
  end

  defp check_doc_opt(ctx, [opts], line_no) when is_list(opts) do
    case Keyword.get(opts, :doc) do
      doc when is_binary(doc) -> check_doc_string(ctx, doc, line_no)
      _ -> ctx
    end
  end

  defp check_doc_opt(ctx, _, _line_no), do: ctx

  defp check_doc_string(ctx, doc_str, line_no) do
    case Regex.run(@atomic_word_regex, doc_str) do
      [match | _] -> put_issue(ctx, atomic_term_issue(ctx, line_no, match))
      nil -> ctx
    end
  end

  defp check_identifier_name(ctx, name, line_no) when is_atom(name) do
    name_str = Atom.to_string(name)

    if not MapSet.member?(@elixir_atom_builtins, name_str) and atomic_identifier?(name_str) do
      put_issue(ctx, atomic_term_issue(ctx, line_no, name_str))
    else
      ctx
    end
  end

  defp check_identifier_name(ctx, _, _), do: ctx

  defp atomic_identifier?(str) do
    str
    |> split_identifier_segments()
    |> Enum.any?(&MapSet.member?(@atomic_ident_segments, &1))
  end

  defp split_identifier_segments(str) do
    str
    |> String.replace(~r/([a-z0-9])([A-Z])/, "\\1_\\2")
    |> String.downcase()
    |> String.split(~r/[^a-z0-9]+/, trim: true)
  end

  defp contains_heex?(ast) do
    {_, found?} =
      Macro.prewalk(ast, false, fn
        {:sigil_H, _, _} = node, _acc -> {node, true}
        node, acc -> {node, acc}
      end)

    found?
  end

  defp heex_reads_assigns?(ast) do
    {_, found?} =
      Macro.prewalk(ast, false, fn
        {:sigil_H, _, [{:<<>>, _, parts}, _]} = node, acc ->
          reads? =
            Enum.any?(parts, fn
              part when is_binary(part) -> String.contains?(part, "@")
              _ -> false
            end)

          {node, acc or reads?}

        node, acc ->
          {node, acc}
      end)

    found?
  end

  defp unwrap_block({:__block__, _, list}) when is_list(list), do: list
  defp unwrap_block(single), do: [single]

  defp alias_parts({:__aliases__, _, parts}) when is_list(parts), do: parts
  defp alias_parts(_), do: []

  defp extract_signature({:when, _, [head | _]}), do: extract_signature(head)

  defp extract_signature({name, _, args}) when is_atom(name) and is_list(args) do
    {:ok, {name, length(args)}}
  end

  defp extract_signature({name, _, nil}) when is_atom(name) do
    {:ok, {name, 0}}
  end

  defp extract_signature(_), do: :error

  defp attr_issue(ctx, line_no, name) do
    format_issue(
      ctx,
      message: "`attr :#{name}` must specify `required: true` or a `default:` value.",
      trigger: "attr",
      line_no: line_no
    )
  end

  defp slot_issue(ctx, line_no, name) do
    format_issue(
      ctx,
      message: "`slot :#{name}` must specify `required: true` or `required: false`.",
      trigger: "slot",
      line_no: line_no
    )
  end

  defp atomic_term_issue(ctx, line_no, trigger) do
    format_issue(
      ctx,
      message:
        "Avoid atomic-design level terminology (`#{trigger}`) in UI code and docs; keep levels in `design/DESIGN_SYSTEM.md`.",
      trigger: trigger,
      line_no: line_no
    )
  end
end
