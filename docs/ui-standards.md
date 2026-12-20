# UI function component standards

Part of [`CODING_STANDARDS.md`](../CODING_STANDARDS.md). Rules for Phoenix LiveView function components in `backend/lib/akshually_web`.

A function component is named after its design component in snake_case, so the name in [`design/DESIGN_SYSTEM.md`](../design/DESIGN_SYSTEM.md), lower-cased, is the function: the File header is `file_header/1`. It is private in the module that draws it when only that module uses it, and public where it is shared: in `CoreComponents` when it knows nothing of the domain, in `ThreadComponents` when it is part of the conversation.

## Declarations

- **Every attr and slot is declared with a type, and `required: true` or a `default`.** `Layouts.window/1`, a layout fed by the socket, is the one exception.
- **A component takes domain values whole** (`session`, `thread`, `file`) and derives what it shows itself. There is no attr per field.
- **A domain struct is typed with the struct** (`attr :session, Akshually.Reviewing.Session`), not `:map`.
- **`attr :rest, :global` only on a shared component** whose callers pass differing HTML attributes.
- **`doc:` on an attr only where name and type don't say it.**
- **Declarations sit directly above the component**, before its `@doc`.

## What a component may read besides its attrs

- **It may call pure functions**: its module's private helpers, and read-only functions of the domain on what it was given (`Reviewing.name/1`, `Viewing.viewed?/2`).
- **It may not receive its caller's whole `assigns`, or pass its own on.** It does not read the database, the Forge, the process or the socket, and it does not compute a value its caller also needs.
- **Events**: an organism or a molecule with one user writes its own event names and data attributes. A shared molecule gets them from its caller, as attrs or through `rest`. A `phx-target` is an attr, `target`.
- **Structure**: a component adds no wrapper element. Hooks and `app.css` read the markup by its structure (a Thread is a direct child of `div.viewer`), so its root is the element the design component is.

## Documentation

- **Public**: a `@doc` whose first sentence names the design component as [`design/DESIGN_SYSTEM.md`](../design/DESIGN_SYSTEM.md) writes it and says what it draws, and `@spec name(map()) :: Phoenix.LiveView.Rendered.t()`.
- **Private**: no `@doc` and no `@spec`. A one-line comment only where there is a why to give.
- **The level (atom, molecule, organism) is written nowhere in the code**, only in [`design/DESIGN_SYSTEM.md`](../design/DESIGN_SYSTEM.md). A `@moduledoc` lists nothing per component.
