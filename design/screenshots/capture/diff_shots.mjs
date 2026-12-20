import {
  README,
  RETRY,
  approve,
  button,
  click,
  createRegistry,
  everything,
  file,
  layout,
  line,
  publish,
  remote,
  scrollTo,
  settle,
  showAll,
  thread,
} from "./helpers.mjs"

const { shots, shot, crop } = createRegistry()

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

export default shots
