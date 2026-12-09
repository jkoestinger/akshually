# What FigCraft offers for building a design system

Research for #151 (child of the map #150). Date: 2026-12-09.

## Sources and how to read this file

All sources are primary and local.

- **The installed CLI**: `figcraft-cli 0.19.0` (`/usr/bin/figcraft-cli`, package `figcraft-bin 0.19.0-1`).
  `figcraft-cli commands` is the command catalogue quoted below.
- **The FigCraft checkout** at `~/Work/figcraft` (docs last updated 2026-10-19, workspace version
  `0.7.0`): `docs/cli.md`, `docs/mcp.md`, `docs/components-parity.md`, `docs/gaps.md`,
  `docs/dev-mode-parity.md`, `docs/auto-layout-parity.md`, `crates/engine/src/code_connect.rs`.
- **Experiments**: scripts run with `figcraft-cli run` in a scratch directory under `/tmp`, on a
  file built up over several runs (`--in` / `--out`), with PNG exports looked at.

**The checkout is older than the installed CLI.** Where they disagree the CLI wins, and they do
disagree on things this map needs: code connect has a `raw` language and `source`, `values` and
`notes` fields that the checkout's source and `docs/mcp.md` don't know; `figcraft-cli connect
publish` exists although `docs/gaps.md` #16 lists it as missing; the headless MCP server now
refuses to start without automation roots.

Each finding is marked **[run]** (verified by running it) or **[docs]** (read in the docs, the
source or the command catalogue, not run).

## How FigCraft is driven

- **[run]** `figcraft-cli run script.json --in a.figcraft --out b.figcraft` runs a JSON array of
  `{"command", "params"}` steps and prints one JSON result line per step. `{"$step": n}` in a
  step's params is the `id` an earlier step returned. Without `--out` nothing is saved.
- **[run]** A script is all-or-nothing: a failing step rolls the document back, `--out` is not
  written and the exit code is 1. Files a step wrote by `path` before the failure stay on disk
  (a `codeConnect.export` did).
- **[run]** `{"$step": n}` only reaches the top-level `id` (or one named field) of a result, so a
  script can't address the children of a layer it imported or duplicated in the same run. Read
  the ids with `node.get` / `node.find` and use them in the next run; ids are stable across runs.
- **[run]** The headless MCP server refuses to start bare:
  `error: headless mcp requires both --automation-read-root and --automation-write-root`. With
  both it works (`open_file`, `export` to a path). The user-level MCP entry for `figcraft` runs
  `figcraft-cli mcp` with no roots, which is why the server showed `Connection closed` in this
  session. It needs for example
  `figcraft-cli mcp --automation-read-root <repo> --automation-write-root <repo>/design`
  (read access must also cover the heroicons SVGs in `backend/deps/heroicons`).
- **[docs]** The MCP tools are thin: `run_command`, `batch` (the same all-or-nothing script),
  `create_node`, `set_properties`, `get_node`, `inspect_document`, `export`, `screenshot`,
  `open_file`, `save_file` (`docs/mcp.md` › Tools). Everything below is a command, so it runs the
  same through `run_command`, `batch` or `figcraft-cli run`.
- **[docs]** `figcraft-cli mcp --attach <port>` drives a running app (`figcraft --control <port>`)
  so the human sees each change live (`docs/mcp.md`).

## Variables

- **[run]** One collection with two modes: `variable.createCollection {name: "theme", modes:
  ["dark", "light"]}`. The first mode is the default, the one layers on Auto follow.
- **[run]** Colour, number and string variables: `variable.create {collection, name, type:
  color|number|string|boolean, value | values: {modeName: value}}`. Slash names (`color/base-100`,
  `diff/added`) are accepted. Boolean is in the catalogue, not run.
- **[run]** **`oklch` is accepted as input, with alpha, but not kept.** `"oklch(30.33% 0.016
  252.42)"` and `"oklch(0.45 0.1 150 / 0.3)"` are both taken as colour values and stored as sRGB
  floats with an alpha (`#292F37`; `rgba(35, 100, 54, 0.30)`). The numbers match what a browser
  computes (`oklch(98% 0 0)` gives `#F8F8F8`). The file never shows the `oklch` text again, so
  the CSS stays the place where the `oklch` source values live.
- **[run]** Colours outside sRGB are clipped per channel: light `--color-primary`
  `oklch(70% 0.213 47.604)` is stored as `#F97000` (blue clipped to 0), dark `--color-primary`
  `oklch(58% 0.233 277.117)` as `#605DFF` (blue clipped to 1). **[docs]** A file can be Display P3
  instead (`file.colorProfile`), but the app's canvas shows sRGB (`docs/gaps.md` #18).
- **[run]** A bound colour variable brings its alpha, applied once: a fill bound to `diff/added`
  renders as a 30% tint in both modes.
- **[run]** Aliases: `value: {"alias": "color/primary"}`, same type only.
- **[run]** Derived colours, which fit Tailwind's `/70` modifiers and daisyUI's `color-mix`
  states: `{"alpha": {"variable": "color/base-content", "opacity": 0.7}}` and `{"mix": {"from":
  {"variable": "color/primary"}, "to": {"literal": "#000000"}, "t": 0.2}}`. Both follow the mode
  of the variable they read. The mix is per channel on the stored sRGB values, so it is not
  CSS's `color-mix(in oklab, ...)`: close, not identical.
- **[run]** Binding with `variable.bind {ids, field, variable}`: `fill`, `stroke`, `cornerRadius`,
  `gap`, `paddingHorizontal`, `paddingTop`, `paddingBottom`, `strokeWeight`, `fontSize` and
  `characters` (a string variable as the text) all bound and resolved per mode. **[docs]** The
  catalogue also lists `width`, `height`, `opacity`, `visible`, `fills/<i>/color`, gradient
  stops, effect fields and instance properties; `docs/components-parity.md` adds font weight,
  line height, letter spacing and paragraph spacing.
- **[run]** In `node.create` / `node.set` props only `fill` and `stroke` take `{"$var": name}`.
  Anything else must go through `variable.bind` (the error says so).
- **[run]** Modes on the canvas: `variable.setMode {ids: [frame or page id], collection, mode}`.
  A frame set to `dark` next to one set to `light` on a page set to `light` each render in their
  own mode, nested instances and icons included.
- **[run]** `variable.export {format: "css"}` writes the default mode on `:root` and the other
  as `[data-theme="light"]` (the collection is named `theme`), names as `--color-base-100`: the
  shape of the app's own CSS, with hex and `rgba()` values. **[docs]** Other formats: `json`,
  `tailwind` (a Tailwind v4 `@theme`), `dtcg`; `variable.import` reads `json` and `dtcg`.
- **[docs]** Scopes, code syntax per platform, groups by slash names, mode rename, reorder and
  delete (`variable.update`, `variable.renameMode`, `variable.moveMode`, `variable.removeMode`).

## Components

- **[run]** Main components: `component.create {ids: [frame]}`; the frame keeps its id.
- **[run]** Variants: `component.addVariant {id}` on a plain component turns it into a set
  (`Property 1=Default`, `Property 1=Variant2`). Naming the property in that first call fails
  (`unknown variant property`); rename afterwards with `component.editProperty {id, name,
  newName}` and `{id, name, value, newValue}`. Further variants: `component.addVariant {id: set,
  property: "state", value: "disabled"}`. Each variant is a full copy that is then edited
  (a `hover` variant with another fill, a `disabled` one at 50% opacity).
- **[run]** Component properties: `component.addProperty {id, name, type: text|boolean|
  instanceSwap, layer, preferred?}` bound a text layer's content, a nested icon's visibility and
  a nested icon's component. Added before the first variant, they carry over to the set.
- **[run]** Instances and overrides: `instance.create {component: set, parent}` then
  `instance.setProperties {ids, properties: {"state": "hover", "label": "Save", "icon name":
  <component id>, "icon": false}}`. `component.properties {id}` reports the values.
- **[run]** Nesting: an icon instance inside the Button main, swapped per Button instance, and
  the Button instances inside frames in two modes, all resolve and render.
- **[run]** A layer inside an instance can take a size of its own (`node.set` on the nested icon
  instance, override group `size`). **[docs]** Position, rotation, structure and auto layout
  direction inside an instance can't be overridden; slots (`component.makeSlot`,
  `instance.slotInsert`) are the way to let instances hold their own content, which fits HEEx
  slots such as `inner_block` and `actions`.
- **[run]** Duplicating a main component gives an instance, not a second main.
- **[run]** `figcraft-cli render` draws a component set's dashed outline on the page.
- **[docs]** `docs/gaps.md` lists nothing missing in components or variables that this file
  needs. What it does list: nothing was checked against real design files (#3: fidelity of auto
  layout, text metrics and component resolution is "estimated", self-graded); team libraries
  have no team-wide list or accounts (#10, not needed for one file); extended collections were
  checked on synthetic libraries only (#14, not needed). `docs/components-parity.md` marks the
  component playground partial (no control for instance swaps and slots) and real-world library
  QA as not checked.

## Text styles and fonts

- **[run]** `style.create {type: "text", name: "text/sm", value: {fontFamily, fontStyle,
  fontSize, lineHeight}}`, `style.apply {ids, style}`, and `style.bind {style, field: fontSize |
  fontFamily, variable}` to put a number or string variable inside the style. Instances keep the
  style link. **[docs]** Also bindable in a style: `lineHeight`, `letterSpacing`, `fontWeight`,
  `fontStyle`; paint, effect and grid styles exist too.
- **[run]** Fonts are the built-in ones plus the system's. Built in (listed with
  `FIGCRAFT_NO_SYSTEM_FONTS=1`): Inter, Liberation Mono/Sans/Serif, Roboto, Open Sans, Lato,
  Montserrat, Poppins, Nunito Sans, Merriweather, Playfair Display, Carlito, Caladea and some
  Noto families. Built-in Inter has only Regular, Italic, SemiBold and Bold: no Medium (500).
  JetBrains Mono on this machine is a system font, so a file using it renders differently on a
  machine without it.
- **[docs]** `text.loadFont {path}` adds a font file for a session; `text.missingFonts` lists
  what a file names and the machine lacks; missing fonts render in a fallback
  (`docs/mcp.md` › Conventions).
- The app's `font-sans` and `font-mono` are Tailwind's system stacks (`ui-sans-serif`,
  `ui-monospace`), so there is no single font to copy: the file has to pick one family for each.

## Auto layout, as far as flexbox needs it

- **[run]** A row with `layout: horizontal`, `gap`, per-side `padding`, `crossAlign: center`,
  `mainAlign: spaceBetween`, a text child on `sizingH: fill` with `textAutoResize: truncate`
  (ellipsis), a hugging badge, and a bottom-only border (`strokeSides`) rendered as flexbox
  would.
- **[docs]** Covered (`docs/mcp.md` › Conventions): hug / fill / fixed with min and max sizes
  (flex-grow, min-w, max-w), wrap with a row gap (flex-wrap), `absolute: true` with constraints
  (position: absolute), baseline alignment, `spaceBetween` / `spaceAround` / `spaceEvenly`, and
  a CSS-grid-like `layout: "grid"` with `fr`, `auto` and px tracks and spans.
- **[docs]** No equivalent, so drawn by hand or approximated: the `ch` unit (the gutter's
  `min-width: 11ch`), `white-space: pre` with `tab-size`, `::before` content, scrolling
  overflow (a frame clips), CSS masks repeated along an axis (the wrapped-line arrow), margins
  (use gap and padding), and `outline` with a negative offset (use an inside stroke).

## Icons

- **[run]** `file.import {path: ".../heroicons/optimized/24/outline/x-mark.svg", x, y}` gives a
  24×24 frame named `x-mark` holding one vector with the stroke as a stroke (weight 1.5, round
  caps and joins); the 20 px solid `chevron-down` comes in as a filled vector. `currentColor`
  becomes black.
- **[run]** The colour follows a variable after `variable.bind {ids: [vector], field: "stroke"}`
  (outline icons) or `field: "fill"` (solid ones), then `component.create` on the frame. Its
  instances took the dark and the light value of `color/base-content` in the two frames.
- **[run]** Sizes. The app draws the 24 px outline icon at `size-4` or `size-5` by scaling a
  mask, stroke included. In FigCraft, resizing an icon instance to 16 scales the path (once the
  vector's constraints are `scale` in the main) but leaves the stroke at 1.5. `transform.scale
  {ids, factor}` scales the stroke too (factor 2 gave weight 3), as an override on the instance.
  For a faithful port either scale each placed icon with `transform.scale`, or keep one main
  per size in use.
- The vector's id is not returned by the import; read it with `node.get` on the frame.

## Pages

- **[run]** `page.rename {name}` (current page), `page.add {name}`, `page.list`, `page.select
  {index | id}`. New layers and imports land on the current page. **[docs]** `page.move`,
  `page.duplicate`, `page.delete`, and `page.setBackground {color: {"$var": ...}}` to bind the
  background to a colour variable.

## Code connect

- **[run]** A link sits on a component or set: `codeConnect.set {id, language, importPath?,
  name?, template?, source?, values?, notes?}`. Languages in 0.19.0: `react`, `leptos`, `vue`,
  `swiftui`, `compose`, `arkui`, `flutter` and **`raw`**. No Phoenix, HEEx or Elixir language.
- **[run]** `raw` is the one that fits HEEx: the template is written out as it is, with no
  import line and no escaping. `source` is a file path relative to the repository and `notes`
  is free text, so a Phoenix function component is expressed as a HEEx call in `template`, the
  `.ex` file in `source` and the module and function (`AkshuallyWeb.CoreComponents.button/1`)
  in `notes`. Module, function and attributes are not fields of their own: nothing checks them.
- **[run]** The file `codeConnect.export {path}` writes (keys sorted, components by name):

  ```json
  {
    "links": [
      {
        "component": "Button",
        "importPath": "",
        "language": "raw",
        "name": "Button",
        "notes": "AkshuallyWeb.CoreComponents.button/1",
        "source": "backend/lib/akshually_web/components/core_components.ex",
        "template": "<.button variant=\"primary\"{state}>\n  <.icon :if={{icon}} name=\"{icon name}\" />\n  {label}\n</.button>",
        "values": {"state": {"default": "", "disabled": " disabled", "hover": ""}}
      }
    ],
    "version": 1
  }
  ```

- **[run]** What the template does with that, shown by `inspect.code {id: instance, language:
  "raw"}` on a disabled instance with the icon hidden:
  `<.button variant="primary" disabled>`, `<.icon :if={false} name="XMark" />`, `Nope`.
  - `{property}` becomes the instance's value; `values` maps a design value to code text first
    (`disabled` to ` disabled`, the others to nothing).
  - `{property ? "a" : "b"}` tests the design value, not the mapped one: every variant name is
    truthy, so it is only useful on boolean properties.
  - A placeholder eats its braces. HEEx wants `:if={true}`, so write `{{icon}}`.
  - Other braces stay as written (`class={@class}` survives).
  - An instance-swap property becomes the `name` of the swapped component's own link, or its
    bare layer id when that component has no link (`name="10"`). `values` doesn't apply to it,
    and a link's `name` takes letters, digits, `_`, `$` and `.` only, so it can't be
    `hero-x-mark`.
- **[run]** `codeConnect.list {root: <repo>}` reports `sourceFound: true` when the `source` file
  exists under the root, and lists components without a link (`unmapped`).
- **[run]** `figcraft-cli connect publish design.figcraft --mappings figcraft.connect.json
  [--dry-run]` applies the file to a design file by component name (dry run: "2 component
  link(s) ... would be published"). `codeConnect.import {path}` does the same inside a session.
- **[docs]** Limits: 5,000 links, 4 MB, templates 4,000 characters, names 100
  (`crates/engine/src/code_connect.rs`). An export keeps the other top-level keys of a file
  already there (catalogue).

## Rendering for review, in each mode

- **[run]** One frame: `figcraft-cli export file.figcraft -o out.png --page Atoms --node
  <id or name> --scale 2`. One page with its background: `figcraft-cli render file.figcraft -o
  out.png --page Atoms`. Inside a script or the MCP server: `file.export {ids, format, scale,
  path}` (MCP: the `export` tool, or `screenshot` for an image in the reply).
- **[run]** Neither `render` nor `export` takes a mode. Two ways that work:
  1. A script that sets the mode and exports, run without `--out` so the file stays as it is:
     `variable.setMode {ids: [frame or page id], collection: "theme", mode: "light"}`, then
     `file.export {..., path}`, then the same for `dark`.
  2. Two wrapper frames on the page, one set to `dark` and one to `light`, each holding
     instances; one `render` of the page shows both.
- **[docs]** `inspect.compare {id, path}` compares a frame with a capture of the built page and
  lists the layers that differ (catalogue); it may help the faithful port, and was not run.

## Gaps for this design system, with workarounds

| Gap | Workaround |
|---|---|
| The headless MCP server won't start without automation roots; the configured server has none | Add `--automation-read-root` and `--automation-write-root` to its MCP entry, or build with `figcraft-cli run` |
| Colours are stored as sRGB, not `oklch`; out-of-gamut ones are clipped | Enter the `oklch` text from `app.css` as is; the CSS stays the source of the `oklch` values |
| `{mix}` is not `color-mix(in oklab)` | Enter the computed colour per mode where the difference shows |
| Only `fill` and `stroke` take `{"$var"}` in props | `variable.bind` for every other field |
| A script can't address children of imported or duplicated layers | Read ids with `node.get` / `node.find`, continue in the next run or MCP call |
| The first `component.addVariant` can't name its property | Rename with `component.editProperty` |
| A resized icon keeps its stroke weight | `transform.scale` on the instance, or one main per size |
| No mode option on `render` / `export` | `variable.setMode` then `file.export` in a script without `--out`, or wrapper frames |
| Code connect has no Phoenix language; module, function and attributes are not fields | `raw` language, HEEx in `template`, the `.ex` path in `source`, `Module.function/arity` in `notes` |
| An instance swap in a `raw` template gives a link name without hyphens, or a layer id | Leave the icon out of the parent's template, or accept names such as `hero_x_mark` |
| Built-in Inter has no Medium; JetBrains Mono is not built in | Pick families whose weights exist, or load the font files with `text.loadFont` |
| No `ch` unit, `tab-size`, `::before`, repeated masks or scrolling | Fixed widths and drawn layers in the diff components |
| Fidelity was never checked against real files (`docs/gaps.md` #3) | Review each level's renders against screenshots of the app, as the map plans |
