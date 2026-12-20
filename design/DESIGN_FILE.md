# The design file

Part of [`DESIGN_SYSTEM.md`](DESIGN_SYSTEM.md). Conventions for editing `design/design.figcraft`, checking it against the app's screenshots, and the standing differences between the file and the browser. Read [`FIGCRAFT.md`](FIGCRAFT.md) before changing the file.

## Conventions

- **One page per level**: Tokens, Atoms, Molecules, Organisms, Templates, Window states.
- **A section for each component** (a few for a group of them), with a note in words saying what it is and what its properties do. Keep the note true when the component changes.
- **Mains in a `dark` frame, instances in a `light` one.** In each section the main components stand in a frame set to the `dark` mode, with one instance of each beside them in a frame set to `light`. Organisms add their reference states under that, in a `dark` and a `light` column.
- **Reference states are named after their screenshots** (`23-thread-agents-draft`). Window states drop the number (`local-your-turn`). A state that no screenshot shows, such as `two-flashes`, is named for what it shows.
- **Variants are `property=value`**, properties are lower case with spaces (`show label`, `reply form`). A nested component's own properties are exposed on the parent, so an instance sets them without opening it.
- **Widths are set by the place that uses a component.** A main has the width of its commonest place; the place that uses it overrides it.
- **The file is drawn at one Window size, 1280 × 800**, the size the Window opens at. A responsive class shows only its value at that width. A page taller than the Window is cut at 800.
- **Dialogs are laid over a Template** in a 1280 × 800 frame named `window`, with the backdrop (`oklch(0 0 0 / 0.4)`, in both themes). They are not part of the Templates.

## The screenshots

[`design/screenshots/`](screenshots/README.md) holds the scripts that take a screenshot of every Window state of the real app, in both themes, from a backend with fixture data. The file was built from these shots and is checked against them: export a state at 2× (the shots are 2560 × 1600) and compare the two images. The images themselves are not on this branch (they are on the branch `reference/window-states`, or `node capture.mjs` takes them again). The README says how, and what a shot cannot show.

## Changing the file

Read [`FIGCRAFT.md`](FIGCRAFT.md) first: some changes to a main lose content elsewhere in the file without saying so.

1. Change the main, and its note. Its instances follow.
2. Compare the file with a copy of it from before the change, kept outside the repo: `figcraft-cli diff before.figcraft design/design.figcraft` counts what each holds, and `figcraft-cli info` gives each page's node count. A page you did not mean to change must have the same count.
3. Render each page that changed, into `design/renders/`: `figcraft-cli render design/design.figcraft --page Atoms --scale 2 --out design/renders/atoms.png`. Tokens, Atoms and Molecules are rendered at `--scale 2`, and Organisms, Templates and Window states at 1, since a side is capped at 16384 px and a larger render is scaled down silently. A page's name is quoted when it has a space: `--page "Window states"`.
4. Change the Components table in [`COMPONENTS.md`](COMPONENTS.md) if a component was added, renamed or removed, and the link if the code it points at changed.

## Where the file can't match the browser

These differences are standing. A single state that differs for its own reason is noted on its page.

- **Fonts.** The app bundles none: `font-sans` and `font-mono` are system stacks. The file uses Liberation Sans (Regular and Bold only, so `font-semibold` draws Bold and `font-medium` draws Regular) and Liberation Mono, which is 0.6em wide as the mono font of the screenshots is: 1ch is 8.4 px at 14 px. The shapes of the glyphs and the `->` ligature differ.
- **Colours are sRGB.** FigCraft stores sRGB, where `app.css` has `oklch`. A colour outside sRGB holds the value the browser draws, read from the screenshots, and the Tokens page says so on its row.
- **Plain values** off the scales, listed under [Tokens](DESIGN_SYSTEM.md#4-tokens), have no variable.
- **`ch`, `tab-size` and calculated heights.** Variables can't calculate. The diff's gutter is 11ch, 6ch, 4ch or 5ch wide in the CSS, and is a fixed 92.4, 50.4, 33.6 or 42 px in the file, which holds only while the mono font is 0.6em wide. Tabs in the samples are written as spaces.
- **Code is one text layer per token**, at `column × 8.4`, since a variable can't be bound to a range of a text. A wrapped line is one comment line in a single layer.
- **Hover and focus are variants**, forced in the browser to draw them. The focus ring is two shadows whose gap is `base-100`, not transparent.
- **Text widths round up** to whole pixels, so a button can be 1 px wider than in the browser.
- **No scrolling and no native parts.** A scrolling area is a clip, the spinner is static, a textarea has no resize handle, and a checkbox's faint inner shadows are reduced to one.
- **The engine differs.** The shots are Chromium's; the app's window is WebKitGTK, whose scrollbars and form controls can differ.
