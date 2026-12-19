# Reference screenshots

What every Window state looks like today, in the `dark` and the `light` theme: the reference the design file is ported from ([#153](https://github.com/jkoestinger/akshually/issues/153)).

- `dark/`, `light/`: the same 157 shots in each theme, 1280×800 CSS pixels (the size the Window opens at) at 2× (2560×1600 pixels). The images are not on this branch (they are ignored here): they live beside these scripts on the branch `reference/window-states`, and `node capture.mjs` writes them into `dark/` and `light/` here.
- `fixtures.exs`: the backend with fixture data. One sample project (`lib/relay/retry.ex` as the code sample, `README.md` as the markdown sample), as local work and as a Pull Request on a fake Forge.
- `capture.mjs`: walks each state in a headless browser and saves the shot.
- `take.sh`: one whole run, into a directory of your choice: it builds the assets, starts the fixture backend, runs `capture.mjs` and stops the backend.
- `compare.mjs`: compares two such directories pixel for pixel.

## The shots

A name is `<group>-<state>`. Without a suffix a shot is the Window; `-full` is the whole page, scrolled; `-crop` and the groups 23 and 25 are one element.

| Group | What |
| --- | --- |
| 00, 01 | No Session open; the sidebar's rows, collapsed |
| 02 | The update notice |
| 03, 04 | Flashes; the loading bar |
| 10, 11, 12 | A Session's header by source and Turn; the Endings; the confirms |
| 13 | Reading aids and the shortcuts dialog |
| 14 | The Publish dialog |
| 15 | The reload bar, a merged or closed Pull Request, Changes shown |
| 16 | Search |
| 17 | General and Outdated |
| 18 | The Changeset being read, unreadable, empty; files waiting to be drawn |
| 20 | Whole pages, stacked and side by side |
| 21 | A file: its kinds, folded, Viewed, Rendered view |
| 22 | A line: hovered, selected, wrapped; the composer |
| 23, 24 | A Thread in each state; Threads in the diff |
| 25 | A Thread of the Forge |

## Checking that a change moves no pixel

Needs `chromium` at `/usr/bin/chromium` (or `CHROMIUM=<path>`), Node, ImageMagick (`magick`), and the backend's toolchain (`mix deps.get` done).

```sh
shots=~/.cache/akshually/shots/<branch>     # never in the repository

# 1. Before the change: on the commit the branch starts from.
design/screenshots/take.sh $shots/before

# 2. After the change.
design/screenshots/take.sh $shots/after
node design/screenshots/compare.mjs $shots/before $shots/after
```

- **How long**: a run of `take.sh` is every shot in both themes, about 12 minutes; the compare takes a few seconds. What follows the directory goes to `capture.mjs`, so `take.sh $shots/after thread --theme dark` retakes only the dark shots whose name contains "thread" (a run writes over the shots it takes and leaves the others of the directory as they are).
- **One run at a time on a machine**: the backend's ports (4002, 4003) and the sample repositories (`/tmp/work`) are fixed. `take.sh` stops when the ports are taken.
- **No tolerance**: two runs on the same code give the same 314 files, byte for byte, so a difference is a change, with the one exception below. A shot is stable because it is taken with the animations off (a transition is at its end, a CSS animation where it starts) and with a box in the mask colour over each daisyUI `loading` spinner, whose animation can't be stopped. A shot with a spinner shows where it is and how large, not the spinner itself.
- **The same result**: `compare.mjs` prints `314 shots, all the same` and exits 0.
- **A difference**: it exits 1 with one line for each shot that differs, and saves an image of each under `$shots/after-diff/` (the after shot, faded, with the changed pixels in red):

  ```
  dark/13-reading-aids-crop.png: 8174 pixels differ, in 696x56+323+0, see …/after-diff/dark/13-reading-aids-crop.png
  light/20-files-stacked-full.png: 2560x6306 before, 2560x6314 after
  light/13-shortcuts-dialog.png: only in before

  4 of 314 shots differ
  ```

  The first line is what a `gap-3` turned into `gap-4` on the reading aids gives. The box is `<width>x<height>+<left>+<top>` in the shot's pixels (2 for each CSS pixel). A shot whose size changed has no image: look at the two shots.
- **A flake**: about once in 1,500 shots Chromium draws the edges of some text a shade differently, which the eye can't see: the diff image is red on the outline of letters only, and nothing has moved. Retake that shot into the same set, `take.sh $shots/after <name> --theme <theme>`, and compare again; if it still differs, retake it into `before` the same way, since the flake may be there. A difference that survives both is a change.
- **A baseline goes stale** when Chromium or a font of this machine is updated: then every shot with text differs. Take `before` again.

To take the shots by hand, with the backend left running between runs:

```sh
# 1. The backend with fixtures: the Window on 127.0.0.1:4002, a control port on 4003.
cd backend
MIX_ENV=test mix phx.digest.clean --all   # a stale app.css.gz from `mix assets.deploy` would be served instead of app.css
MIX_ENV=test mix assets.build
MIX_ENV=test mix run --no-start ../design/screenshots/fixtures.exs

# 2. In another terminal.
cd design/screenshots
npm install
node capture.mjs --out <dir>      # or: node capture.mjs thread --theme dark; without --out, into dark/ and light/ here
```

A new state is one more `shot(...)` in `capture.mjs`, on a scenario of `fixtures.exs` (`Shots.Scenarios`), with something that happens while the page is open as an act (`Shots.Acts`).

## What they are not

- The engine is Chromium, not the WebKitGTK the app's window uses. One page compared in a WebKitGTK window had the same layout and fonts; scrollbars and the native parts of form controls can differ.
- Fonts are this machine's: the app bundles none (`font-sans` and `font-mono` are system stacks). Here the text is in Liberation Sans and the code in the system's monospace, Berkeley Mono, whose ligatures draw `->` as an arrow.
- The images on `reference/window-states` were taken before the animations were turned off and the spinners masked: the shots with a spinner or a fading Flash differ from a run of today.
- Three states are made by hand, since nothing in the test env produces them: the two reconnect flashes are shown by removing their `hidden` attribute, the loading bar by sending `phx:page-loading-start`, and "asking the Forge" by a Forge that takes five seconds.
- The Endings are taken with the native confirm accepted, a workaround for an app bug ([#185](https://github.com/jkoestinger/akshually/issues/185)); see the comment in `capture.mjs`.
- Not taken: the 404 and 500 error pages, which have no design.
