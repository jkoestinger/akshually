export const WINDOW = "http://127.0.0.1:4002"
export const CONTROL = "http://127.0.0.1:4003"
export const RETRY = "lib/relay/retry.ex"
export const README = "README.md"

export const control = async (path) => {
  const response = await fetch(CONTROL + path)
  if (!response.ok) throw new Error(`${path}: ${response.status} ${await response.text()}`)
  return response.json()
}

export const act = (name) => control("/act/" + name)

// Waits until the page has stopped changing: LiveView draws in several steps.
export const settle = (page, quiet = 300) =>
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

export const open = async (page, path) => {
  await page.goto(WINDOW + path)
  await page.waitForSelector(".phx-connected")
  await settle(page)
}

// Scrolls through the page so that every file is drawn, then back to the top.
export const showAll = async (page) => {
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

export const click = async (page, selector) => {
  await page.locator(selector).first().click()
  await settle(page)
}

export const button = (label) => `button:has-text("${label}")`
export const line = (path, side, number) => `button[data-anchor="${path}:${side}:${number}"]`
export const file = (path) => `[data-file="${path}"]`
export const thread = (name) => `[data-thread="${name}"]`
export const remote = (id) => `[data-remote-thread="${id}"]`

export const scrollTo = async (page, selector, offset = 120) => {
  await page.locator(selector).first().evaluate((el, offset) => {
    window.scrollTo(0, el.getBoundingClientRect().top + window.scrollY - offset)
  }, offset)
  await settle(page)
}

export const layout = (page, name) => click(page, `[data-layout-choice="${name}"]`)

export const everything = async (page) => {
  await click(page, button("Everything"))
  await showAll(page)
}

export const openPublish = async (page) => {
  await click(page, button("Publish…"))
  await page.waitForSelector("#publish-form, #publish .alert")
  await settle(page)
}

// Ends the Session: Approve and Close ask first (the Confirm), except an Approve with no Draft to
// hand over, which ends at once. The Ending badge in the header is what shows it has ended.
export const end = async (page, label) => {
  await click(page, button(label))
  // `.badge-lg` is the Ending badge (ending.ex), rendered only once the Session has ended; it has
  // no id or data attribute. A restyle shows up as a timed-out shot in the `failed` list.
  await page.waitForSelector("#confirm-end, .badge-lg")
  if (await page.locator("#confirm-end").count()) await click(page, "#confirm-end")
  await page.waitForSelector(".badge-lg")
  await settle(page)
}

export const approve = (page) => end(page, "Approve")
export const close = (page) => end(page, "Close")

export const publish = async (page) => {
  await openPublish(page)
  await page.locator("input[name=verdict]").first().check()
  await page.locator("textarea[name=summary]").fill("Two small things, then it is good to go.")
  await click(page, "#publish-form button[type=submit]")
}

export const createRegistry = () => {
  const shots = []
  const shot = (name, scenario, steps = async () => {}, options = {}) =>
    shots.push({ name, scenario, steps, options })
  const crop = (name, scenario, selector, steps = async () => {}, before = showAll) =>
    shot(
      name,
      scenario,
      async (page) => {
        await before(page)
        await steps(page)
        await scrollTo(page, selector, 200)
      },
      { el: selector },
    )
  return { shots, shot, crop }
}
