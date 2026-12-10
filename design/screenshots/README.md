# Reference screenshots

What every Window state looks like today, in the `dark` and the `light` theme: the reference the design file is ported from ([#153](https://github.com/jkoestinger/akshually/issues/153)).

- `dark/`, `light/`: the same 157 shots in each theme, 1280×800 CSS pixels (the size the Window opens at) at 2× (2560×1600 pixels). The images are not on this branch (they are ignored here): they live beside these scripts on the branch `reference/window-states`, and `node capture.mjs` writes them into `dark/` and `light/` here.
- `fixtures.exs`: the backend with fixture data. One sample project (`lib/relay/retry.ex` as the code sample, `README.md` as the markdown sample), as local work and as a Pull Request on a fake Forge.
- `capture.mjs`: walks each state in a headless browser and saves the shot.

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

## Taking them again

Needs `chromium` at `/usr/bin/chromium` (or `CHROMIUM=<path>`), Node, and the backend's toolchain.

```sh
# 1. The backend with fixtures: the Window on 127.0.0.1:4002, a control port on 4003.
cd backend
MIX_ENV=test mix phx.digest.clean --all   # a stale app.css.gz from `mix assets.deploy` would be served instead of app.css
MIX_ENV=test mix assets.build
MIX_ENV=test mix run --no-start ../design/screenshots/fixtures.exs

# 2. In another terminal: every shot in both themes (about 7 minutes).
cd design/screenshots
npm install
node capture.mjs                  # or: node capture.mjs thread --theme dark
```

A new state is one more `shot(...)` in `capture.mjs`, on a scenario of `fixtures.exs` (`Shots.Scenarios`), with something that happens while the page is open as an act (`Shots.Acts`).

## What they are not

- The engine is Chromium, not the WebKitGTK the app's window uses. One page compared in a WebKitGTK window had the same layout and fonts; scrollbars and the native parts of form controls can differ.
- Fonts are this machine's: the app bundles none (`font-sans` and `font-mono` are system stacks). Here the text is in Liberation Sans and the code in the system's monospace, Berkeley Mono, whose ligatures draw `->` as an arrow.
- Three states are made by hand, since nothing in the test env produces them: the two reconnect flashes are shown by removing their `hidden` attribute, the loading bar by sending `phx:page-loading-start`, and "asking the Forge" by a Forge that takes five seconds.
- The Endings are taken with the native confirm accepted. The Confirm's wrapper has a `data-confirm` attribute, which phoenix_html takes for a `window.confirm("close")` before the click reaches LiveView; `capture.mjs` accepts that dialog (`page.on("dialog", ...)`), as a user pressing OK would. A Confirm click without it goes nowhere and the Session stays open.
- Not taken: the 404 and 500 error pages, which have no design.
