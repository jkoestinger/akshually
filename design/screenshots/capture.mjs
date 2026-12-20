// Captures the reference screenshots of every Window state, in the dark and the light theme.
// It needs the fixture backend running (see README.md beside this file):
//
//     node capture.mjs                 every shot, both themes
//     node capture.mjs thread          only the shots whose name contains "thread"
//     node capture.mjs --theme dark    one theme
//     node capture.mjs --out <dir>     into <dir>/dark and <dir>/light, not beside this file
//
// A shot is a scenario of fixtures/scenarios.exs, the steps a human would take from there, and what to
// capture: the Window (default), the whole page (`full`), or one element (`el`).

import { mkdir } from "node:fs/promises"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { chromium } from "playwright"
import diffShots from "./capture/diff_shots.mjs"
import { WINDOW, act, control, open, settle } from "./capture/helpers.mjs"
import sessionShots from "./capture/session_shots.mjs"

// The size the Window opens at (WINDOW_WIDTH and WINDOW_HEIGHT in crates/akshually-shell/src/main.rs).
const VIEWPORT = { width: 1280, height: 800 }
const HERE = dirname(fileURLToPath(import.meta.url))

const shots = [...sessionShots, ...diffShots]

const args = process.argv.slice(2)
let themes = ["dark", "light"]
let OUT = HERE
const filters = []
for (let i = 0; i < args.length; i++) {
  if (args[i] === "--theme") themes = [args[++i]]
  else if (args[i] === "--out") OUT = resolve(args[++i])
  else filters.push(args[i])
}
const chosen = shots.filter((s) => filters.length === 0 || filters.some((f) => s.name.includes(f)))

const browser = await chromium.launch({ executablePath: process.env.CHROMIUM || "/usr/bin/chromium" })
const failed = []

// A page for each shot in each theme. Both themes off one page would take 7 minutes and not 12, but a
// page that changes theme is not drawn like one opened in that theme: in Chromium an italic line
// of code comes out a pixel taller.
for (const theme of themes) {
  await mkdir(join(OUT, theme), { recursive: true })
  for (const { name, scenario, steps, options } of chosen) {
    const context = await browser.newContext({
      viewport: VIEWPORT,
      deviceScaleFactor: 2,
      colorScheme: theme,
      javaScriptEnabled: options.js !== false,
    })
    const page = await context.newPage()
    page.setDefaultTimeout(8000)
    // A file is drawn when it is near the viewport: without the observer it stays a placeholder.
    if (options.neverNear)
      await page.addInitScript(() => {
        window.IntersectionObserver = class {
          observe() {}
          unobserve() {}
          disconnect() {}
        }
      })
    const path = join(OUT, theme, name + ".png")
    try {
      const info = await control("/scenario/" + scenario)
      if (options.js === false) await page.goto(WINDOW + info.path)
      else await open(page, info.path)
      await steps(page, info)
      if (options.js !== false) await settle(page, 150)
      // Without animations a shot is the same from run to run: a transition is at its end, and a
      // CSS animation is where it starts. daisyUI's `loading` is animated inside the SVG of its
      // mask, which nothing stops: a box in the mask colour is drawn over it, so a shot shows where
      // a spinner is and how large, not the spinner.
      const still = { path, animations: "disabled", mask: [page.locator(".loading")] }
      if (options.el) await page.locator(options.el).first().screenshot(still)
      else await page.screenshot({ ...still, fullPage: !!options.full })
      console.log(`${theme}/${name}`)
    } catch (error) {
      failed.push(`${theme}/${name}`)
      console.error(`${theme}/${name} FAILED: ${String(error).split("\n")[0]}`)
    } finally {
      await act("release_publish").catch(() => {})
      await context.close()
    }
  }
}

await browser.close()
if (failed.length) {
  console.error(`\n${failed.length} failed:\n` + failed.join("\n"))
  process.exit(1)
}
