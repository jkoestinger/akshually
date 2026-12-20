import {
  README,
  RETRY,
  act,
  approve,
  button,
  click,
  close,
  createRegistry,
  everything,
  file,
  line,
  open,
  openPublish,
  publish,
  scrollTo,
  settle,
  showAll,
  thread,
} from "./helpers.mjs"

const { shots, shot } = createRegistry()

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
shot("11-ended-published", "pr_drafts", publish)
shot("11-ended-published-full", "pr_drafts", async (page) => {
  await publish(page)
  await showAll(page)
}, { full: true })

shot("12-confirm-approve", "local_first", (page) => click(page, button("Approve")))
shot("12-confirm-abandon", "local_first", (page) => click(page, button("Close")))
shot("12-confirm-close-co-review", "local_co_review", (page) => click(page, button("Close")))
shot("12-confirm-close-pull-request", "pr_drafts", (page) => click(page, button("Close")))
shot("12-confirm-crop", "local_first", (page) => click(page, button("Approve")), { el: "[data-confirm-end]" })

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

export default shots
