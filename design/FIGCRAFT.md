# FigCraft

The working facts about FigCraft, the design tool, that building and cleaning up `design/design.figcraft` taught. Read this before you change the file. What the file is and the rules for the UI are in [`DESIGN_SYSTEM.md`](DESIGN_SYSTEM.md).

Every fact here was true for `figcraft-cli` **0.20.0** (check with `figcraft-cli --version`), unless it says otherwise. A file that 0.20 wrote can't be read by 0.19. FigCraft's own reference is `figcraft-cli commands`, which lists every command with its parameters, and `docs/cli.md` and `docs/mcp.md` in its source.

## Driving FigCraft

The file is the source of truth, and no build script is kept in the repo: a script that builds or changes a page is written in a temporary folder, run, and thrown away.

### The CLI

| Command | What it does |
|---|---|
| `figcraft-cli info FILE` | Pages, node counts, top-level frames, style and variable counts. |
| `figcraft-cli diff A B` | Compares what two files hold, counted by kind. Exits 1 when a count differs. |
| `figcraft-cli convert IN OUT` | Converts by extension: `.figcraft`, `.json` and others. |
| `figcraft-cli render FILE --page NAME --scale N --out PNG` | Renders a whole page. |
| `figcraft-cli export FILE --out OUT [--node ID]` | Exports the frames of a page, or one layer. |
| `figcraft-cli run [--in FILE] [--out FILE] SCRIPT.json` | Runs a script of commands in a headless session. |
| `figcraft-cli commands` | Lists every command and its parameters. |
| `figcraft-cli connect publish FILE` | Links components to code. [Not safe on this file.](#publishing-is-not-safe-on-this-file) |

### `figcraft-cli run`

A script is a JSON array of `{"command": id, "params": {...}}`. It runs as one all-or-nothing undo step and prints one JSON result line per step.

- `--in FILE` opens a file first. `--out FILE` saves the result by its extension, and `--in-place` lets `--out` be the `--in` file. **Without `--out`, nothing is saved**: that is the dry run, and a failed step rolls the whole script back.
- A step takes `"as": "name"`. A later step addresses what it made with `{"$ref": "name", "field": "children/2/children/0/id"}`.
- `node.create` takes nested `children` and returns only ids. `node.get` takes `id`, `fields` and `outline`. `node.find` searches the current page unless given a `root`; its `name` is a substring, so name frames so that none contains another, or filter with `type` (`COMPONENT`, `COMPONENT_SET`, `INSTANCE`, ...).
- A whole page built as one generated script is far cheaper than call by call. A script with about 1,400 flat steps (one `node.create` per layer, each with an `as`) keeps every id addressable.
- Instances have no size in the JSON form of the file; read one with `node.get {id, fields}` in a script.

### The MCP server

`figcraft-cli mcp` serves the same commands to an agent. Headless, it needs both roots:

```
figcraft-cli mcp --headless --automation-read-root . --automation-write-root .
```

- The roots confine file access. Relative roots mean the directory the session started in (the repo, or a worktree), and paths are relative to it. A save outside the roots is refused.
- The document lives in the session's engine until `save_file`. Open `design/design.figcraft` at the start of a session and save after each step. Two sessions on the same file overwrite each other, so build one at a time.
- After a `figcraft-cli run --in-place`, the session has its own copy: `file.revert` reads the file again.
- `create_node` takes `fill` and the like inside `props`.
- With roots set, live sessions are refused (`collab.share`), so a join code can't be handed out from an agent session. The human opens the file in the app.
- `figcraft-cli run` needs none of this and is the fallback.

### Looking at the file

- `figcraft-cli render design/design.figcraft --page "Window states" --out window-states.png` renders a page. Add `--scale 2` for 2×. **A side is capped at 16384 px and a larger render is scaled down silently**: check the image's size. The committed renders of Tokens, Atoms and Molecules are 2×; Organisms, Templates and Window states are 1×.
- The file's fonts are Liberation Sans and Liberation Mono, installed on the machine. Render without `--no-system-fonts`, or the text is laid out in other fonts.
- `file.export {ids, format: "png", scale: 2, path}` exports one state at the screenshots' size. `inspect.compare {id, path, density}` compares a layer with an image.
- In a script, `node.get` and `node.find` read the document. `inspect.code {id, language: "raw"}` gives the code snippet of an instance.

## Variables and colours

- **Two collections.** `theme` has the modes `dark` and `light`, `scale` has one. A frame is shown in a mode with `variable.setMode {ids, collection: "theme", mode}`; a bound fill inside resolves in it.
- **Colours** are entered as `oklch(... / alpha)` text and stored as sRGB plus alpha. Out-of-gamut colours are clipped, differently from Chromium (up to 10/255 in a channel). The file therefore holds the browser's value for a colour outside sRGB, read from the screenshots. A token's alpha stays inside the colour variable.
- **No aliases.** `secondary` in `dark` would have the same literal as `primary`, as in the CSS.
- **A colour that daisyUI derives** is a variable read from the browser's computed style per mode, not computed with `{mix}` (which is per-channel sRGB) or `{alpha: {variable, opacity}}`.
- **Binding.** `fill` and `stroke` take `{"$var": name}` in the properties of a `node.create` or `node.set`. Everything else goes through `variable.bind`: `cornerRadius`, `strokeWeight`, `width`, `opacity` (the variable is in percent), `fontSize`, `lineHeight`, `fontFamily`, and an effect's colour at `effects/<i>/color`.
- **Variables can't calculate**, so a CSS `calc()` or `field × 10` is entered as its result.
- `node.set` with `opacity: 1` also removes an opacity binding. A main that moves from a layer opacity to a fill variable leaves instances with a fill override on that text undimmed.

## Text

- **A text style**: `style.create {type: "text", name, from: <text layer>}`, then `style.bind` for `fontFamily`, `fontSize` and `lineHeight`, then `style.apply {ids, style}`. `node.create` has no key for a style, so apply it after. `style.apply` resets `textCase`: uppercase is set on the layer afterwards.
- **A text style can't hold a variable fill.** `text.style` takes `textFills` as plain paints only. A muted text is its style with a variable fill on the layer.
- **A variable can't be bound to a range of a text.** A range is styled with `text.style {id, start, end, fontFamily, fontSize, textDecoration}`, which does not work inside an instance. Code is therefore one text layer per token.
- **Fonts.** The built-in Inter has no Medium (seen on 0.19). The app's system stacks have no equivalent in FigCraft, so the file picks a family per stack: Liberation Sans, which has only Regular and Bold, and Liberation Mono.
- **A text layer drops trailing spaces**, and a text of only spaces has no width: put the space at the start of the next token. An empty text is 1 px wide.
- With `textAutoResize: none`, a mono text needs `chars × 8.4 + 0.2` px, or its last character wraps away. Code tokens are auto-width texts placed at `column × 8.4` in a fixed-size frame; fixed-width texts wrap or truncate.
- A truncating text (`textAutoResize: "truncate"`) needs a fixed height. `textAlignVertical` takes `top`, `middle` or `bottom`.
- There is no `ch` unit, `tab-size`, `::before`, repeated mask or scrolling.

## Layers and layout

- A frame or component from `node.create` has a white fill and clips unless told otherwise: `fill: "none"`, `clip: false`. An effect that draws outside a box (a focus outline) needs `clip: false` on every frame up to one with room for it.
- `strokesIncluded: true` with an inside stroke makes padding mean what CSS padding means. A button without a border needs a transparent stroke to keep its width.
- A hug frame given a `fill` child before it has another child turns `fixed` at 0: set `sizingV: "hug"` again once the children exist. A Card-based main needs it on the slot frame, the Card instance and the main, in that order.
- `sizingH: fill` on two cells does not split a row equally: give explicit widths.
- One side's stroke: `strokeTopWeight`, `strokeRightWeight`, `strokeBottomWeight`, `strokeLeftWeight`, each in its own `node.set`.
- An absolute child of an auto-layout frame: `absolute: true` with `x`, `y`.
- A grid: `layout: grid` on the frame, `gridColumn` and `gridRow` on each child.
- An effect is `{type: dropShadow | innerShadow, offset: [x, y], radius, spread, color}`. The first effect in the list is drawn on top.
- A resized icon keeps its stroke: scale the instance with `transform.scale`, or make one main per size.
- An instance of an icon inside a component goes into a small frame made for it, since `instance.create` has no index.
- `file.import` of a heroicons SVG keeps the stroke. An icon here is a frame of its size holding a vector made from the SVG's path data, made a component with `component.createSet` and two `component.editProperty` calls to name the property `size` and its value.

## Components

- **A set of variants.** Create each variant as `type: component` named `property=value, property=value`, then `component.combineVariants`. The set is named "Component 1": rename it before making instances. The first `component.addVariant` can't name its property: rename it with `component.editProperty` (seen on 0.19).
- **A property.** `component.addProperty {id: <set>, name, type: text|boolean|instanceSwap, layer}` for the first variant's layer, then `component.bindProperty {layer, property, field: characters | visible | mainComponent | slot}` for each other variant's. A boolean takes its default from the first layer bound; every layer bound later follows it, so a property has one default for the whole set.
- **A slot.** `component.makeSlot {id: <frame inside the main>, name}` on the first variant, then `component.bindProperty {..., field: "slot"}` for the other variants' frames. `makeSlot` with a name the set already has is refused. In an instance, find the slot frame with `node.find {root: <instance>, name}`, and put content in with `node.create` and `instance.create` with the frame as `parent`. `edit.delete` on a slot's default content only hides it, and a later `node.find` under the instance still returns it.
- **A nested instance's properties** are shown on the parent with `component.exposeInstance {id}`; `instance.exposed {id}` lists them (a hidden one only once it is shown). A layer inside a nested instance can't be bound to a property, so expose the instance.
- **Instances.** `instance.create {component: <set>}`, then `instance.setProperties` with the variant values and the other properties in one call.
- **Position.** A layer's position inside an instance can't be overridden, and a layer whose parent has auto layout can't be moved or made absolute there.
- **Copying a state.** `edit.duplicate` its instance and `node.reparent` the copy. A copy moved straight from one instance's slot into another's loses its own nested slot content: move it through a plain frame first. The same loss happens when the target is inside a frame with an explicit variable mode, so build outside the `light` frame and move in. Moving into a slot gives the layer a new id: read the slot's children again.
- **Layers inside a copied instance** are truly deleted while it is in a plain frame, and only hidden once it is in a slot.
- **Switching the variant of a nested instance drops what was put into its slot.** Set a template's `sidebar` first, then look up the nested instances, since their ids change with the variant.

## Changes that lose content

FigCraft re-syncs instances when a main changes, and some changes drop the content of slots further up without an error. In this file that is thousands of nodes on the Window states page. These lose content:

- a change to the layout or the structure of a main that holds nested instances: swapping one (`instance.swap`), adding one, or changing a nested instance's component;
- `component.makeSlot` on an existing main;
- `variable.bind` with `variable: null`;
- changing `gridRow` on a Button main or `gridRows` on the Button set (the set keeps two empty grid rows on purpose: leave them);
- deleting a main before all its instances are swapped (swap first, then delete);
- changing the layout or structure of the Thread, the Forge's Thread, the Comment form or the Code excerpt: each such step resets about 30 filled Comment slots on the Window states page;
- `variable.bind` of `cornerRadius` on the variants of the Rendered block (seen on 0.21): the paragraph's instances on the Organisms page lose their text ranges (the inline code and the link), without a change in any count;
- `edit.delete` on a footer that was copied into slot content: it removes most copies and leaves hidden ones behind, as plain frames whose source no longer exists, which can't be deleted or moved.

These were safe each time they were checked: plain property changes on a main (`node.set`, `style.apply`, `variable.bind`, text), `node.set` with `opacity: 1`, and adding a plain frame to a main. The Rendered block above is the exception, so the check below is not optional. `figcraft-cli diff` counts kinds and misses a lost text range: compare the two JSON forms node by node as well.

**Check every change that touches a main.** Keep a copy of the file from before, outside the repo. Afterwards compare `figcraft-cli info` (the node count of each page) and `figcraft-cli diff before.figcraft design/design.figcraft`, and render the pages before and after and compare the images pixel by pixel. A page you did not mean to change must come out identical.

**When a command loses content, make the same change in the JSON form.** Take the changed nodes from what the command writes on a scratch copy, and edit the file's JSON as below. A file opened from JSON is not laid out again by itself: hide and show a slot frame to trigger a layout.

### The JSON form

```
figcraft-cli convert design/design.figcraft /tmp/design/before.json
figcraft-cli convert /tmp/design/after.json design/design.figcraft
```

Keep the JSON outside the repo (it is about 48 MB). Both ways are lossless: the same file converts to the same JSON again, and `figcraft-cli diff` reports the same counts. `--strict` makes `convert` refuse when the output would leave out or change content.

What the JSON holds, as far as this file needs it:

- `nodes` maps an id (a string) to a node. A node has `type` (`page`, `frame`, `text`, `component`, `componentSet`, ...), `name`, `parent` and `children`. A text layer's text is `characters`.
- An instance's `kind` is `{"type": "instance", "component": <id>, ...}`. A node with `mirror: true` is a layer an instance holds of its own copy of the main; it follows its `source` and carries an empty `code_links`.
- `code_links` is on a component set, or on a component that is not part of a set. A variant inside a set has none.

## Code connect

A link ties a design component to the Phoenix code that draws it. The kinds of link are in [`DESIGN_SYSTEM.md`](DESIGN_SYSTEM.md#6-components). FigCraft has no Phoenix language, so every link is `language: raw`: the template is written as is, and a HEEx call works.

### The format

`design/figcraft.connect.json` is `{"version": 1, "links": [...]}`. Each link is matched to every component or set of that name, and a link on a variant goes to its set.

| Field | Holds |
|---|---|
| `component` | The component's name in the file. |
| `language` | `raw`. |
| `importPath` | Empty. |
| `name` | The code component's name: letters, digits, `_`, `$` and `.`, up to 100. **A hyphen is refused**, so a class is written with underscores (`modal_box`, `bg_base_200`, `viewer_line`) and the real class is on the first line of `notes`. |
| `template` | The snippet, up to 4000 characters. An empty template is refused. |
| `source` | The file's path from the repository's root. |
| `values` | `{property: {design value: code value}}`: how a variant becomes an attribute or a class. |
| `notes` | Free text, but its first line is strict (below), so a test could read it one day. |

FigCraft checks nothing else: not that the module, the function or the attributes exist, and not what is in `notes`. `codeConnect.list` with `root` says whether each `source` exists.

The `name` and the first line of `notes` by kind:

| Kind | `name` | first line of `notes` |
|---|---|---|
| call | `ThreadComponents.thread` | `AkshuallyWeb.ThreadComponents.thread/1` |
| private | `FileDiff.diff_line` | `private: AkshuallyWeb.SessionLive.FileDiff.diff_line/1` |
| LiveComponent | `FileDiff` | `LiveComponent: AkshuallyWeb.SessionLive.FileDiff` |
| class | `btn` | `class: btn (daisyUI)` or `class: viewer-line (app.css)` |
| pointer | `LoadingBar` | `inline in backend/assets/js/app.js (topbar)` |

A pointer's template is a HEEx comment: `<%!-- Loading bar: drawn by topbar, configured in backend/assets/js/app.js, no markup in a template --%>`.

### Templates and placeholders

- A placeholder is `{property}` (the property's name) or `{property ? "a" : "b"}`. Any other `{...}` stays as written, so HEEx's own braces survive.
- **Substitution is raw.** For a class, write `class="btn{size}"` with values that start with a space (`" btn-sm"`), so the default value is empty. For an attribute that takes an atom, write `kind={{kind}}` and map the value to `:info`.
- Map the variants of a component to its attributes or classes through `values`. A variant that comes from the data is named in `notes` (`resolved: thread.resolution is set`). Hover and focus map to nothing.
- Each Icon has its own link, with its name written out (`<.icon name="hero-x-mark" class="size-5" />`). A parent's template marks where an icon goes with a HEEx comment and does not name it, because a swapped icon would come out as `hero_x_mark`.
- A set whose markup is in two places links to one and lists the others in `notes`.

### Writing the links

**Do not use `connect publish` to write them.** The links go in through the JSON form.

1. Edit `design/figcraft.connect.json`.
2. Check the file's mappings with the dry run, which saves nothing:

   ```
   figcraft-cli connect publish design/design.figcraft --mappings design/figcraft.connect.json --dry-run
   ```

   It prints `N component link(s) ... would be published`. `N` must be the number of links in the file, and there must be no `warning:` lines: a link with a bad `name`, an empty template or an unknown component is reported and skipped, with exit status 0.
3. Keep a copy of the file, convert it to JSON outside the repo, and set `code_links` on each node the links name:

   ```
   mkdir -p /tmp/design
   cp design/design.figcraft /tmp/design/before.figcraft
   figcraft-cli convert design/design.figcraft /tmp/design/before.json
   jq --slurpfile m design/figcraft.connect.json '
     ($m[0].links | map({key: .component, value: [del(.component, .importPath)]}) | from_entries) as $links
     | .nodes |= with_entries(
         if (.value.type == "component" or .value.type == "componentSet")
            and (.value.mirror | not) and (.value | has("code_links"))
            and ($links[.value.name] != null)
         then .value.code_links = $links[.value.name] else . end)' \
     /tmp/design/before.json > /tmp/design/after.json
   figcraft-cli convert /tmp/design/after.json design/design.figcraft
   ```

   A link is the mappings entry without `component` and `importPath`. A component to unlink has `code_links: []`; edit it by hand in the JSON, and remove its link from the mappings file.
4. Check the result:
   - `figcraft-cli diff /tmp/design/before.figcraft design/design.figcraft` reports the same counts.
   - The JSON forms are equal once the links are left out: `jq -S 'del(.nodes[].code_links)'` of `before.json` and `after.json` has the same hash.
   - A script with `codeConnect.list {root: "."}`, run from the repo's root, reports every component mapped, none unmapped, and `sourceFound` on every link.
   - A script with `codeConnect.export {path: "/tmp/design/export.json"}` writes a mappings file equal to `design/figcraft.connect.json`. **Never point `export` at the repo's copy**: it merges into a file that is already there.

### Publishing is not safe on this file

`figcraft-cli connect publish design/design.figcraft --mappings design/figcraft.connect.json` changes more than the links:

- A link on the Code excerpt drops the Comment content of every Draft card in the Publish dialog (488 layers), whatever its template says. Each of the other links, published alone, loses nothing.
- Any publish lays the file out again: the next id jumps and some mirror nodes get a `width` field.

So publish stays a dry run until FigCraft's is fixed.
