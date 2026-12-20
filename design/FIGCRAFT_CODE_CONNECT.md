# FigCraft code connect

Part of [`FIGCRAFT.md`](FIGCRAFT.md). A link ties a design component to the Phoenix code that draws it. The kinds of link are in [`DESIGN_SYSTEM.md`](DESIGN_SYSTEM.md#6-components). FigCraft has no Phoenix language, so every link is `language: raw`: the template is written as is, and a HEEx call works.

## The format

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

## Templates and placeholders

- A placeholder is `{property}` (the property's name) or `{property ? "a" : "b"}`. Any other `{...}` stays as written, so HEEx's own braces survive.
- **Substitution is raw.** For a class, write `class="btn{size}"` with values that start with a space (`" btn-sm"`), so the default value is empty. For an attribute that takes an atom, write `kind={{kind}}` and map the value to `:info`.
- Map the variants of a component to its attributes or classes through `values`. A variant that comes from the data is named in `notes` (`resolved: thread.resolution is set`). Hover and focus map to nothing.
- Each Icon has its own link, with its name written out (`<.icon name="hero-x-mark" class="size-5" />`). A parent's template marks where an icon goes with a HEEx comment and does not name it, because a swapped icon would come out as `hero_x_mark`.
- A set whose markup is in two places links to one and lists the others in `notes`.

## Writing the links

**Do not use `connect publish` to write them.** The links go in through the JSON form (see [The JSON form](FIGCRAFT.md#the-json-form)).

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

## Publishing is not safe on this file

`figcraft-cli connect publish design/design.figcraft --mappings design/figcraft.connect.json` changes more than the links:

- A link on the Code excerpt drops the Comment content of every Draft card in the Publish dialog (488 layers), whatever its template says. Each of the other links, published alone, loses nothing.
- Any publish lays the file out again: the next id jumps and some mirror nodes get a `width` field.

So publish stays a dry run until FigCraft's is fixed.
