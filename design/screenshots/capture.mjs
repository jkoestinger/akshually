// Captures the reference screenshots of every Window state, in the dark and the light theme.
// It needs the fixture backend running (see README.md beside this file):
//
//     node capture.mjs                 every shot, both themes
//     node capture.mjs thread          only the shots whose name contains "thread"
//     node capture.mjs --theme dark    one theme
//     node capture.mjs --out <dir>     into <dir>/dark and <dir>/light, not beside this file
//
// A shot is a scenario of fixtures.exs, the steps a human would take from there, and what to
// capture: the Window (default), the whole page (`full`), or one element (`el`).

import { mkdir } from "node:fs/promises"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { chromium } from "playwright"

const WINDOW = "http://127.0.0.1:4002"
const CONTROL = "http://127.0.0.1:4003"
// The size the Window opens at (WINDOW_WIDTH and WINDOW_HEIGHT in crates/akshually-shell/src/main.rs).
const VIEWPORT = { width: 1280, height: 800 }
const HERE = dirname(fileURLToPath(import.meta.url))

const control = async (path) => {
  const response = await fetch(CONTROL + path)
  if (!response.ok) throw new Error(`${path}: ${response.status} ${await response.text()}`)
  return response.json()
}
const act = (name) => control("/act/" + name)

// Waits until the page has stopped changing: LiveView draws in several steps.
const settle = (page, quiet = 300) =>
  page.evaluate(
    (quiet) =>
      new Promise((resolve) => {
        let timer = setTimeout(done, quiet)
        const observer = new MutationObserver(() => {
          clearTimeout(timer)
          timer = setTimeout(done, quiet)
        })
        function done() {
          observer.disconnect()
          resolve()
        }
        observer.observe(document.documentElement, { subtree: true, childList: true, attributes: true, characterData: true })
        setTimeout(done, 8000)
      }),
    quiet,
  )

const open = async (page, path) => {
  await page.goto(WINDOW + path)
  await page.waitForSelector(".phx-connected")
  await settle(page)
}

// Scrolls through the page so that every file is drawn, then back to the top.
const showAll = async (page) => {
  for (let i = 0; i < 40; i++) {
    const more = await page.evaluate(() => {
      window.scrollBy(0, 700)
      return window.scrollY + window.innerHeight < document.documentElement.scrollHeight - 1
    })
    await settle(page, 150)
    if (!more) break
  }
  await page.evaluate(() => window.scrollTo(0, 0))
  await settle(page)
}

const click = async (page, selector) => {
  await page.locator(selector).first().click()
  await settle(page)
}
const button = (label) => `button:has-text("${label}")`
const line = (path, side, number) => `button[data-anchor="${path}:${side}:${number}"]`
const file = (path) => `[data-file="${path}"]`
const thread = (name) => `[data-thread="${name}"]`
const remote = (id) => `[data-remote-thread="${id}"]`
const scrollTo = async (page, selector, offset = 120) => {
  await page.locator(selector).first().evaluate((el, offset) => {
    window.scrollTo(0, el.getBoundingClientRect().top + window.scrollY - offset)
  }, offset)
  await settle(page)
}
const layout = (page, name) => click(page, `[data-layout-choice="${name}"]`)
const everything = async (page) => {
  await click(page, button("Everything"))
  await showAll(page)
}
const openPublish = async (page) => {
  await click(page, button("Publish…"))
  await page.waitForSelector("#publish-form, #publish .alert")
  await settle(page)
}

const RETRY = "lib/relay/retry.ex"
const README = "README.md"

const shots = []
const shot = (name, scenario, steps = async () => {}, options = {}) => shots.push({ name, scenario, steps, options })

// --- 0: the Window's frame ---

shot("00-no-session", "empty")
shot("00-no-session-sidebar-collapsed", "empty", (page) => click(page, "#sidebar-collapse"))
shot("01-sidebar-rows", "sidebar", async (page) => {
  await act("needs_you")
  await settle(page)
})
shot("01-sidebar-rows-crop", "sidebar", async (page) => {
  await act("needs_you")
  await settle(page)
}, { el: "#sidebar" })
shot("01-sidebar-row-pull-request-shown", "sidebar", async (page, info) => open(page, info.pull_request))
shot("01-sidebar-collapsed-session", "local_first", (page) => click(page, "#sidebar-collapse"))

const notice = (name, steps) => {
  shot(`02-update-${name}`, "local_first", steps)
  shot(`02-update-${name}-crop`, "local_first", steps, { el: "#update-notice" })
}
notice("available", async (page) => {
  await act("update_available")
  await page.waitForSelector("#update-notice")
})
notice("installing", async (page) => {
  await act("update_installing")
  await page.waitForSelector("#update-notice")
  await settle(page)
})
notice("installed-restart", async (page) => {
  await act("update_installed_shell")
  await page.waitForSelector("#update-notice")
  await settle(page)
})
notice("installed-no-shell", async (page) => {
  await act("update_installed")
  await page.waitForSelector("#update-notice")
  await settle(page)
})
notice("installed-agent-waiting", async (page) => {
  await act("update_installed_agent_waiting")
  await page.waitForSelector("#update-notice")
  await settle(page)
})
notice("failed", async (page) => {
  await act("update_failed")
  await page.waitForSelector("#update-notice")
  await settle(page)
})
shot("02-update-available-no-session", "empty", async (page) => {
  await act("update_available")
  await page.waitForSelector("#update-notice")
})

shot("03-flash-error", "empty", async (page) => {
  await open(page, "/sessions/00000000-0000-0000-0000-000000000000")
})
shot("03-flash-info", "local_whole_branch", async (page) => {
  await click(page, button("Whole branch"))
  await showAll(page)
  await click(page, line(RETRY, "new", 9))
})
shot("03-flash-no-internet", "local_first", async (page) => {
  await page.evaluate(() => document.querySelector("#client-error").removeAttribute("hidden"))
})
shot("03-flash-something-went-wrong", "local_first", async (page) => {
  await page.evaluate(() => document.querySelector("#server-error").removeAttribute("hidden"))
})
shot("03-flash-hover-close", "empty", async (page) => {
  await open(page, "/sessions/00000000-0000-0000-0000-000000000000")
  await page.locator("#flash-error button").first().hover()
})
shot("04-loading-bar", "local_first", async (page) => {
  await page.evaluate(() => window.dispatchEvent(new Event("phx:page-loading-start")))
  await page.waitForTimeout(900)
})

// --- 1: a Session's header, by source, Turn and Ending ---

shot("10-header-local-your-turn", "local_untouched")
shot("10-header-local-your-turn-drafts", "local_first")
shot("10-header-local-agent-turn", "local_agent_turn")
shot("10-header-local-co-review", "local_co_review")
shot("10-header-pull-request", "pr")
shot("10-header-pull-request-co-review", "pr_co_review")
const askTheAgent = async (page) => {
  await page.locator("#reply-T1 textarea").fill("Why not a module attribute for the options?")
  await click(page, "#reply-T1 " + button("Ask"))
}
shot("10-header-pull-request-co-review-hand-over", "pr_co_review", async (page) => {
  await showAll(page)
  await askTheAgent(page)
  await page.evaluate(() => window.scrollTo(0, 0))
})
shot("10-header-pull-request-co-review-agent-turn", "pr_co_review", async (page) => {
  await showAll(page)
  await askTheAgent(page)
  await page.evaluate(() => window.scrollTo(0, 0))
  await click(page, button("Hand over"))
})
shot("10-header-local-second-round", "local_second")

// Ends the Session: Approve and Close ask first (the Confirm), except an Approve with no Draft to
// hand over, which ends at once. The Ending badge in the header is what shows it has ended.
const end = async (page, label) => {
  await click(page, button(label))
  // `.badge-lg` is the Ending badge (ending.ex), rendered only once the Session has ended; it has
  // no id or data attribute. A restyle shows up as a timed-out shot in the `failed` list.
  await page.waitForSelector("#confirm-end, .badge-lg")
  if (await page.locator("#confirm-end").count()) await click(page, "#confirm-end")
  await page.waitForSelector(".badge-lg")
  await settle(page)
}
const approve = (page) => end(page, "Approve")
const close = (page) => end(page, "Close")
shot("11-ended-approved", "local_second", async (page) => {
  await approve(page)
  await everything(page)
})
shot("11-ended-approved-full", "local_second", async (page) => {
  await approve(page)
  await everything(page)
}, { full: true })
shot("11-ended-abandoned", "local_first", close)
shot("11-ended-closed-co-review", "local_co_review", close)
shot("11-ended-closed-pull-request", "pr_drafts", close)
const publish = async (page) => {
  await openPublish(page)
  await page.locator("input[name=verdict]").first().check()
  await page.locator("textarea[name=summary]").fill("Two small things, then it is good to go.")
  await click(page, "#publish-form button[type=submit]")
}
shot("11-ended-published", "pr_drafts", publish)
shot("11-ended-published-full", "pr_drafts", async (page) => {
  await publish(page)
  await showAll(page)
}, { full: true })

shot("12-confirm-approve", "local_first", (page) => click(page, button("Approve")))
shot("12-confirm-abandon", "local_first", (page) => click(page, button("Close")))
shot("12-confirm-close-co-review", "local_co_review", (page) => click(page, button("Close")))
shot("12-confirm-close-pull-request", "pr_drafts", (page) => click(page, button("Close")))
shot("12-confirm-crop", "local_first", (page) => click(page, button("Approve")), { el: "[data-confirm]" })

shot("13-shortcuts-dialog", "local_first", (page) => click(page, "[data-shortcuts-open]"))
shot("13-reading-aids-crop", "local_first", async () => {}, { el: "#reading-aids" })

// --- the Publish dialog ---

shot("14-publish-no-verdict-chosen", "pr_drafts", openPublish)
shot("14-publish-verdict-chosen", "pr_drafts", async (page) => {
  await openPublish(page)
  await page.locator("input[name=verdict]").first().check()
  await page.locator("textarea[name=summary]").fill("Two small things, then it is good to go.")
  await settle(page)
})
shot("14-publish-no-drafts", "pr", openPublish)
shot("14-publish-own-pull-request", "pr_own", openPublish)
shot("14-publish-drafts-left-out", "pr_co_review", async (page) => {
  await showAll(page)
  await click(page, `${thread("T1")} a:has-text("Keep"), ${thread("T1")} button:has-text("Keep")`)
  await openPublish(page)
})
shot("14-publish-plan-failed", "pr_drafts", async (page) => {
  await act("fail_forge")
  await openPublish(page)
})
shot("14-publish-asking-the-forge", "pr_drafts", async (page) => {
  await act("slow_forge")
  await page.locator(button("Publish…")).first().click()
  await page.waitForSelector("#publish")
  await page.waitForTimeout(300)
})
shot("14-publish-publishing", "pr_drafts", async (page) => {
  await act("hold_publish")
  await openPublish(page)
  await page.locator("input[name=verdict]").first().check()
  await page.locator("#publish-form button[type=submit]").click()
  await page.waitForTimeout(500)
})
shot("14-publish-refused", "pr_drafts", async (page) => {
  await act("refuse_publish")
  await publish(page)
})

// --- the reload bar ---

shot("15-reload-work-changed-on-disk", "local_first", async (page) => {
  await act("disk_change")
  await page.waitForSelector("[data-reload-offer]")
  await settle(page)
})
shot("15-reload-new-commits-pushed", "pr", async (page) => {
  await act("push")
  await act("check_forge")
  await page.waitForSelector("[data-reload-offer]")
  await settle(page)
})
shot("15-pull-request-merged", "pr_drafts", async (page) => {
  await act("merged")
  await act("check_forge")
  await page.waitForSelector("[data-pull-request-state]")
  await settle(page)
})
shot("15-pull-request-closed", "pr_drafts", async (page) => {
  await act("closed")
  await act("check_forge")
  await page.waitForSelector("[data-pull-request-state]")
  await settle(page)
})
shot("15-changes-shown-since-last-round", "local_second")
shot("15-changes-shown-everything", "local_second", everything)
shot("15-changes-shown-three-choices", "local_whole_branch")
shot("15-changes-shown-whole-branch", "local_whole_branch", (page) => click(page, button("Whole branch")))

// --- Search ---

const search = async (page, query) => {
  await page.keyboard.press("Control+f")
  await page.waitForSelector("#search-input")
  if (query) {
    await page.locator("#search-input").fill(query)
    await page.waitForTimeout(500)
  }
  await settle(page)
}
shot("16-search-empty-query", "local_first", (page) => search(page))
shot("16-search-matches", "local_first", (page) => search(page, "attempt"))
shot("16-search-current-match-further", "local_first", async (page) => {
  await search(page, "attempt")
  for (let i = 0; i < 4; i++) await click(page, 'button[aria-label="Next match"]')
})
shot("16-search-no-matches", "local_first", (page) => search(page, "zebra"))
shot("16-search-bar-crop", "local_first", (page) => search(page, "attempt"), { el: "#search-bar" })
shot("16-search-in-rendered-view", "local_first", async (page) => {
  await showAll(page)
  await click(page, `${file(README)} ${button("Rendered")}`)
  await search(page, "jitter")
  await scrollTo(page, file(README))
})

// --- General and Outdated ---

shot("17-general-no-threads", "local_untouched")
shot("17-general-and-outdated", "local_second", everything)
shot("17-general-composer-on-review", "local_untouched", (page) => click(page, button("Comment on the Review")))
shot("17-general-composer-on-file", "local_untouched", (page) => click(page, `[data-file-comment="${README}"]`))
shot("17-general-forge-threads-cant-be-shown", "pr_threads_fail")
shot("17-general-pull-request", "pr_drafts")

// --- the Changeset ---

shot("18-changeset-reading", "local_first", async () => {}, { js: false })
shot("18-changeset-cant-be-read", "local_unreadable")
shot("18-changeset-no-changes", "local_no_changes")
shot("18-files-waiting", "local_first", async () => {}, { neverNear: true })

// --- files ---

shot("20-files-stacked-full", "local_first", showAll, { full: true })
shot("20-files-side-by-side-full", "local_first", async (page) => {
  await layout(page, "side_by_side")
  await showAll(page)
}, { full: true })
shot("20-files-second-round-full", "local_second", everything, { full: true })
shot("20-files-pull-request-full", "pr_drafts", showAll, { full: true })
shot("20-files-pull-request-side-by-side-full", "pr_drafts", async (page) => {
  await layout(page, "side_by_side")
  await showAll(page)
}, { full: true })
shot("20-files-co-review-full", "local_co_review", showAll, { full: true })
shot("20-files-pull-request-co-review-full", "pr_co_review", showAll, { full: true })

const atFile = (path, more = async () => {}) => async (page) => {
  await showAll(page)
  await more(page)
  await scrollTo(page, file(path), 16)
}
shot("21-file-stacked", "local_untouched", atFile(RETRY))
shot("21-file-side-by-side", "local_untouched", async (page) => {
  await layout(page, "side_by_side")
  await atFile(RETRY)(page)
})
shot("21-file-folded", "local_untouched", atFile(RETRY, (page) => click(page, `[data-fold-toggle="${RETRY}"]`)))
shot("21-file-viewed", "local_untouched", atFile(RETRY, (page) => click(page, `[data-viewed-toggle="${RETRY}"]`)))
shot("21-file-added", "local_untouched", atFile("lib/relay/backoff.ex"))
shot("21-file-deleted", "local_untouched", atFile("lib/relay/legacy.ex"))
shot("21-file-binary", "local_untouched", atFile("docs/logo.png"), { el: file("docs/logo.png") })
shot("21-file-generated", "local_untouched", atFile("docs/package-lock.json"), { el: file("docs/package-lock.json") })
shot("21-file-generated-unfolded", "local_untouched", atFile("docs/package-lock.json", (page) => click(page, '[data-fold-toggle="docs/package-lock.json"]')), { el: file("docs/package-lock.json") })
shot("21-file-large", "local_untouched", atFile("priv/words.txt"), { el: file("priv/words.txt") })
shot("21-file-header-hover-fold", "local_untouched", atFile(RETRY, (page) => page.locator(`[data-fold-toggle="${RETRY}"]`).hover()), { el: `${file(RETRY)} h2` })
shot("21-file-header-markdown", "local_untouched", atFile(README), { el: `${file(README)} h2` })
shot("21-file-markdown-diff", "local_untouched", atFile(README))
shot("21-file-markdown-side-by-side", "local_untouched", async (page) => {
  await layout(page, "side_by_side")
  await atFile(README)(page)
})
shot("21-file-rendered", "local_untouched", atFile(README, (page) => click(page, `${file(README)} ${button("Rendered")}`)))
shot("21-file-rendered-crop", "local_untouched", atFile(README, (page) => click(page, `${file(README)} ${button("Rendered")}`)), { el: file(README) })
shot("21-file-ended-no-comment-button", "local_untouched", async (page) => {
  await approve(page)
  await atFile(RETRY)(page)
})

// --- lines ---

const inRetry = (more) => async (page) => {
  await showAll(page)
  await scrollTo(page, file(RETRY), 16)
  await more(page)
}
shot("22-line-button-hovered", "local_untouched", inRetry((page) => page.locator(line(RETRY, "new", 13)).hover()))
shot("22-line-selected-with-composer", "local_untouched", inRetry((page) => click(page, line(RETRY, "new", 13))))
shot("22-line-range-selected-with-composer", "local_untouched", inRetry(async (page) => {
  await click(page, line(RETRY, "new", 13))
  await page.locator(line(RETRY, "new", 16)).click({ modifiers: ["Shift"] })
  await settle(page)
}))
shot("22-line-old-side-selected", "local_untouched", inRetry((page) => click(page, line(RETRY, "old", 6))))
shot("22-line-composer-typed", "local_untouched", inRetry(async (page) => {
  await click(page, line(RETRY, "new", 13))
  await page.locator("#composer textarea").fill("Say what `:attempts` defaults to.")
}))
const sideBySide = (more) => async (page) => {
  await layout(page, "side_by_side")
  await inRetry(more)(page)
}
shot("22-line-side-by-side-wrapped", "local_untouched", sideBySide((page) => scrollTo(page, line(RETRY, "new", 18), 16)))
shot("22-line-side-by-side-button-hovered", "local_untouched", sideBySide((page) => page.locator(line(RETRY, "new", 13)).hover()))
shot("22-line-side-by-side-selected-with-composer", "local_untouched", sideBySide((page) => click(page, line(RETRY, "new", 13))))
shot("22-line-side-by-side-old-selected-with-composer", "local_untouched", sideBySide((page) => click(page, line(RETRY, "old", 12))))
shot("22-line-side-by-side-threads", "local_first", sideBySide((page) => scrollTo(page, thread("T2"), 200)))

// --- a Thread ---

const crop = (name, scenario, selector, steps = async () => {}, before = showAll) =>
  shot(name, scenario, async (page) => {
    await before(page)
    await steps(page)
    await scrollTo(page, selector, 200)
  }, { el: selector })

crop("23-thread-draft-with-suggestion", "local_first", thread("T1"))
crop("23-thread-draft-on-old-line", "local_first", thread("T2"))
crop("23-thread-draft-on-file", "local_first", thread("T3"))
crop("23-thread-draft-on-review", "local_first", thread("T4"))
crop("23-thread-draft-being-edited", "local_first", thread("T1"), (page) => click(page, `${thread("T1")} :text-is("Edit")`))
crop("23-thread-draft-link-hovered", "local_first", thread("T2"), (page) => page.locator(`${thread("T2")} :text-is("Edit")`).hover())
crop("23-thread-open-agent-replied-draft-reply", "local_second", thread("T1"), undefined, everything)
crop("23-thread-reply-typed", "local_second", thread("T6"), (page) => page.locator("#reply-T6 textarea").fill("Good, thanks."), everything)
crop("23-thread-open-on-review", "local_second", thread("T6"), undefined, everything)
crop("23-thread-resolved-by-agent-collapsed", "local_second", thread("T2"), undefined, everything)
crop("23-thread-resolved-by-agent-opened", "local_second", thread("T2"), (page) => click(page, `${thread("T2")} summary`), everything)
crop("23-thread-resolved-by-you-collapsed", "local_second", thread("T4"), undefined, everything)
crop("23-thread-resolved-by-you-opened", "local_second", thread("T4"), (page) => click(page, `${thread("T4")} summary`), everything)
crop("23-thread-reopened", "local_second", thread("T5"), undefined, everything)
crop("23-thread-outdated", "local_second", thread("T3"), undefined, everything)
crop("23-thread-draft-on-lines-second-round", "local_second", thread("T7"), undefined, everything)
crop("23-thread-agent-turn", "local_agent_turn", thread("T1"), undefined, async (page) => {
  if (await page.locator(button("Everything")).count()) await click(page, button("Everything"))
  await showAll(page)
})
crop("23-thread-agents-draft-with-suggestion", "local_co_review", thread("T1"))
crop("23-thread-agents-draft", "local_co_review", thread("T2"))
crop("23-thread-agents-draft-on-review", "local_co_review", thread("T3"))
crop("23-thread-agents-draft-being-edited", "local_co_review", thread("T1"), (page) => click(page, `${thread("T1")} :text-is("Edit")`))
crop("23-thread-agents-draft-kept", "local_co_review", thread("T2"), (page) => click(page, `${thread("T2")} :text-is("Keep")`))
crop("23-thread-pull-request-agents-draft-ask", "pr_co_review", thread("T1"))
crop("23-thread-pull-request-draft", "pr_drafts", thread("T1"))
crop("23-thread-published", "pr_drafts", thread("T1"), undefined, async (page) => {
  await publish(page)
  await showAll(page)
})
crop("23-thread-ended-read-only", "local_second", thread("T1"), undefined, async (page) => {
  await approve(page)
  await everything(page)
})
crop("23-composer", "local_untouched", "#composer", (page) => click(page, line(RETRY, "new", 13)))
crop("23-composer-on-review", "local_untouched", "#composer", (page) => click(page, button("Comment on the Review")))

shot("24-thread-in-diff-stacked", "local_second", async (page) => {
  await everything(page)
  await scrollTo(page, thread("T1"), 200)
})
shot("24-thread-in-diff-side-by-side", "local_second", async (page) => {
  await layout(page, "side_by_side")
  await everything(page)
  await scrollTo(page, thread("T1"), 200)
})
shot("24-thread-visited", "local_second", async (page) => {
  await everything(page)
  await click(page, '[data-visit="next"]')
  await page.waitForTimeout(400)
})

// --- a Thread of the Forge ---

crop("25-forge-thread-open", "pr", remote("PRT_1"))
crop("25-forge-thread-resolved", "pr", remote("PRT_2"))
crop("25-forge-thread-outdated", "pr", remote("PRT_3"))
crop("25-forge-thread-on-file", "pr", remote("PRT_4"))
crop("25-forge-thread-reply-form", "pr", remote("PRT_1"), async (page) => {
  await click(page, `${remote("PRT_1")} ${button("Reply")}`)
  await page.locator(`${remote("PRT_1")} textarea`).fill("Then say so in the moduledoc.")
})
crop("25-forge-thread-reply-draft-resolve-on-publish", "pr_drafts", remote("PRT_1"))
crop("25-forge-thread-reopen-on-publish", "pr_drafts", remote("PRT_2"))
crop("25-forge-thread-reply-draft-being-edited", "pr_drafts", remote("PRT_1"), (page) => click(page, `${remote("PRT_1")} :text-is("Edit")`))
crop("25-forge-thread-reply-published", "pr_drafts", remote("PRT_1"), undefined, async (page) => {
  await publish(page)
  await showAll(page)
})
shot("25-forge-threads-in-diff", "pr_drafts", async (page) => {
  await showAll(page)
  await scrollTo(page, remote("PRT_1"), 200)
})
shot("25-forge-threads-in-diff-side-by-side", "pr_drafts", async (page) => {
  await layout(page, "side_by_side")
  await showAll(page)
  await scrollTo(page, remote("PRT_1"), 200)
})

// --- running them ---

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
    // The Confirm's wrapper is `data-confirm={@what}`, which phoenix_html takes for a native
    // confirm("approve") or confirm("close") on every click inside it, Cancel included, before
    // the click reaches LiveView. This is an app bug (https://github.com/jkoestinger/akshually/issues/185),
    // not how the Window should behave. A page that is not told to accept the dialog dismisses it:
    // the click goes nowhere and the Session stays open, so the ended shots show an open Session.
    // This handler goes once #185 is fixed.
    page.on("dialog", (dialog) => dialog.accept())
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
