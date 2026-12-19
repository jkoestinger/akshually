# Inventory of the render side

Research for #201 (child of the map #198). Date: 2026-12-19.

## Sources and how to read this file

The only source is the repo at `origin/main`, commit `e6f428f1` (after the eleven clean-ups). Paths
without a directory are under `backend/lib/akshually_web/`:

| Short name | Path |
|---|---|
| `show.ex` | `live/session_live/show.ex` |
| `index.ex` | `live/session_live/index.ex` |
| `file_diff.ex` | `live/session_live/file_diff.ex` |
| `publish_dialog.ex` | `live/session_live/publish_dialog.ex` |
| `reading_aids.ex` | `live/session_live/reading_aids.ex` |
| `reloading.ex` | `live/session_live/reloading.ex` |
| `sidebar.ex` | `live/session_live/sidebar.ex` |
| `search_bar.ex`, `confirming.ex`, `ending.ex` | `live/session_live/…` |
| `update_notice.ex` | `live/update_notice.ex` |
| `thread_components.ex`, `remote_thread_components.ex`, `core_components.ex`, `layouts.ex` | `components/…` |

`app.css` is `backend/assets/css/app.css`, `connect.json` is `design/figcraft.connect.json`.
Component names and levels are those of `design/DESIGN_SYSTEM.md` section 6.

Everything below was read in the code. Nothing was run: no test, no app, no screenshot, and
`design/design.figcraft` was not opened (levels come from the tables of `DESIGN_SYSTEM.md`).
[What was not verified](#what-was-not-verified) lists the claims that rest on something else than
the code.

## The facts that decide most

1. **The count holds**: `connect.json` has 67 links: 23 call, 2 LiveComponent, 5 private, 22 class,
   15 pointer, as #184 says, with the same 15 names and the same 5 private links.
2. **`connect.json` is behind the code in five notes or templates** (it was last changed in #188;
   the clean-ups #189 to #197 changed markup it describes). See [Stale links](#stale-links).
3. **Six textareas, five of them the Comment form.** The five differ in ten small ways (id, event,
   hidden input's name, rows, placeholder, focus, initial text, second button, where the margin
   sits, whether the form is the Card). The sixth is the Publish dialog's summary, which is not a
   form of its own.
4. **The two modals share only three classes** (`modal`, `modal-box`, `modal-action`) and the title
   classes. One is a native `<dialog>` the browser opens and LiveView ignores; the other is a `<div>`
   the server renders or not, with no backdrop and a LiveComponent target on its buttons.
5. **Three joins, two alike.** The Diff layout choice and the Changes shown choice are the same
   markup with other names. Previous / Next Thread is a different thing with the same two classes:
   no `phx-click`, no `role`, no pressed state, icons, a `title`.
6. **The Thread and the Forge's Thread have the same article, header and excerpt classes, character
   for character**, and differ in everything that carries behaviour: ids, data attributes, events,
   how a Comment's author, badges and links are drawn, and the whole reply area.
7. **Two JS hooks and two CSS rules depend on the Threads' and the Composer's structure**, not just
   their ids. A wrapper element added by a new component would break them. See
   [What holds the markup in place](#what-holds-the-markup-in-place).
8. **Colocated hooks are named after the module they are written in.** Four `<script>` hooks sit
   inside markup that this map moves or wraps.
9. **The five slices overlap in two places, on the very same lines**: the Diff layout choice
   (slice 1) is a button group (slice 4), `show.ex:587-598`; the Shortcuts dialog (slice 4) is a
   modal (slice 5), `reading_aids.ex:140-157`. Three molecules with a class link (Button group,
   Code excerpt, Labelled control) and the Comment are in no slice by name.

## 1. The pointer links

A link in `connect.json` ties a design component to code. `DESIGN_SYSTEM.md` section 6 names five
kinds. Four point at something that draws the component: a **call** (a public function component),
a **LiveComponent**, a **private** (`defp`) function component, a **class**. A **pointer** points at
nothing callable: its `template` is a HEEx comment and the first line of its `notes` starts with
`inline in`. It only says where the markup lives.

Counted from the first line of each link's `notes`: 23 call, 2 LiveComponent, 5 private, 22 class,
15 pointer (67). This equals #184's resolution. The five private links are Comment
(`ThreadComponents.conversation/1`), Diff line, Side by side row (`FileDiff.row/1`), Line button
(`FileDiff.hit/1`) and Draft card.

By level the pointers are 8 organisms, 6 molecules and 1 atom (the Loading bar, which the map keeps
as a pointer).

### Organisms

**Session header** — `show.ex:439-497`, in `Show.render/1`.
- Reads `@session` (`source`, `title`, `branch`, `repo`, `turn`, `agent`) and `@threads`.
- Calls `Reviewing.name/1`, `Reviewing.outcome/1`, `Reviewing.to_hand_over/1`, and two private
  functions of `Show`: `agent_turns?/1` (`show.ex:381`) and `hand_over_label/1` (`show.ex:429-433`).
- Events, all to the page: `hand_over_round` (`:464`), `take_turn_back` (`:471`), `ask_close`
  (`:475`), `open_publish` (`:480`), `ask_approve` (`:491`). No JS command, no hook.
- Renders `Ending.badge/1` (`:496`), which draws nothing while the Session is open; the actions
  (`:450-495`) are drawn only while it is open. `data-turn` is on the Turn Badge (`:453`).

**Waiting for the agent** — `show.ex:521-531`. A `<p data-waiting class="alert alert-info
alert-soft">`, with no `role`. Reads `@session`; calls `agent_turns?/1` and `Reviewing.outcome/1`.
No events.

**General** — `show.ex:535-565`, `section#general.flex.flex-col.gap-1`.
- Reads `@remote_threads`, `@replies`, `@replying`, `@session`, `@threads`, `@editing`, `@composer`,
  `@changeset`.
- Calls private functions of `Show`: `general_threads/1` (`:350`), `remote/4` (`:362-377`),
  `reviewable?/1` (`:384`), `unplaced?/2` (`:416-426`).
- Event: `comment_on_review` (`:561`).
- Renders `<.thread>` (`:537`), an `.async_result` whose only content is the `:failed` warning Alert
  (`:546-552`), `<.composer>` (`:553`), and the "Comment on the Review" button in a bare `<div>`
  (`:560-564`).

**Outdated** — `show.ex:567-584`, `section#outdated.flex.flex-col.gap-1`, drawn only when a Thread
is Outdated. Reads `@remote_threads`, `@replies`, `@replying`, `@session`, `@threads`, `@editing`;
calls `outdated_threads/1` (`:354`), `remote/4`, `reviewable?/1`. No events of its own. Renders
`<.thread>` (`:575`).

**Diff layout choice** — `show.ex:587-598`, a `div.join`, the first child of `div#diffs`
(`:586`). Reads `@diff_layout`. Event: `layout` with `phx-value-layout` (`:593-594`).
`data-layout-choice` (`:592`) is read by the `.KeepPlace` hook on `#diffs` (`:633`).
The design component also holds "Reading the changes" beside the choice. In the code those words
are the `:loading` slot of the Changeset's `.async_result` (`show.ex:600`), the next sibling in
`#diffs`. So this component and the Changeset both claim line 600: the Changeset's link notes
name "the loading state (Loading and the words Reading the changes)" too.

**Changeset** — `show.ex:599-621`, an `.async_result` over `@changeset`, the second child of
`div#diffs`.
- Reads `@changeset`, `@diff_layout`, `@generation`, `@view`, `@composer`, `@editing`, `@session`,
  `@viewed`. It also passes the whole `assigns` to `file_threads/2` (`:615`, `:617`), which reads
  `remote_threads`, `replies`, `replying`, `session`, `threads` and `view` (`show.ex:386-392`).
- Calls `composer_in/2`, `editing_in/2`, `reviewable?/1`, `Viewing.viewed?/2`.
- No events of its own. Draws the `:loading` slot (`:600`), the `:failed` error Alert (`:601-603`),
  "There are no changes to review." (`:604-606`) and one File LiveComponent per file (`:607-620`).
- The wrapper `div#diffs` (`:586`, `phx-hook=".KeepPlace"`, `space-y-4`) is neither component's:
  it holds both.

**No-Session text** — `index.ex:16-21`, in `Index.render/1`: an `h1`, two `p`, two `kbd`. Reads no
assign (the `Layouts.app` around it reads `@flash`, `:15`). No events.

**Shortcuts dialog** — `reading_aids.ex:140-157`, inside `ReadingAids.bar/1`: `dialog#shortcuts.modal`
with `phx-update="ignore"`. Reads `@shortcuts`, which `bar/1` assigns from a module attribute
(`:76-100`, `:105`). No `phx-*` event. Opened by the `.ReadingKeys` hook with
`document.getElementById("shortcuts").showModal()` on a click on `[data-shortcuts-open]` (`:175`)
or the `?` key (`:219`); closed natively by its two `form[method=dialog]` (`:152-156`). The button
that opens it (`:132-138`) is outside the dialog, in the Reading aids.

### Molecules

**Comment form** — five places, see [The textarea forms](#the-textarea-forms). The link names
`ThreadComponents.composer/1` and lists the other four.

**Markdown body** — three places, all `<div class="markdown break-words">` holding
`Phoenix.HTML.raw(Akshually.Markdown.to_html(body))`:

| Where | Lines | Body |
|---|---|---|
| a Comment of a Thread | `thread_components.ex:113-115` | `comment.body` |
| a Forge's Comment | `remote_thread_components.ex:43` | `comment.body` |
| the human's reply Draft in a Forge's Thread | `remote_thread_components.ex:67` | `draft.body` |

The copies differ only in source layout: the first is written over three lines, so its HTML has
whitespace inside the `div`. No event. The styles are `:is(.rendered, .markdown)` and three
`.markdown > …` rules (`app.css:250-270`), which act on the direct children of the `div`. The
link's notes name the second place but not the third. The Draft card does not use it: its body is
`<p class="whitespace-pre-wrap">{comment.body}</p>` (`publish_dialog.ex:240`).

**Sidebar row** — `sidebar.ex:134-156`, in `Sidebar.window/1`: an `<li>` holding a `<.link navigate>`.
Reads `row` (`row.session.id`, `source`, `title`, `repo`; `row.attention`) from `@sessions`, and
`@shown`. Calls `Reviewing.name/1` and the private `label/1` (`sidebar.ex:164-170`), which uses
`Reviewing.outcome/1` and `Ending.label/1`. No `phx-click`: the row navigates
(`~p"/sessions/#{id}"`). `data-session`, `data-attention`.

**File header** — `file_diff.ex:87-138`, the `<h2>` of the File's `<section>`, in `FileDiff.render/1`.
- Reads `@file` (`path`, `status`, `generated?`), `@folded`, `@rendered`, `@open?`, `@viewed?`,
  `@myself`. Calls the private `large?/1` (`:65-68`) and `markdown?/1` (`:246-249`).
- Events: `toggle_fold` with `phx-target={@myself}` (`:91-92`, handled by the LiveComponent, `:71`);
  `toggle_rendered` (`:112`), `comment_on_file` (`:121`) and `toggle_viewed` (`:132`), each with
  `phx-value-path` and no target, so they go to the page.
- `data-fold-toggle`, `data-file-comment`, `data-viewed-toggle`. Renders `<.icon>` (`:97`).

**Shortcut row** — `reading_aids.ex:147-148`: a `<dt class="text-sm">` holding a Kbd and a
`<dd class="text-sm">`, written in a `for` over the keys of a group (`:146-149`). Reads `{key, what}`.
No event. The row is two sibling elements with no element around them: they are the two cells of
the `dl`'s two-column grid (`:145`).

**Rendered block** — `file_diff.ex:198-206`: `div.rendered-block` with `data-block`, `data-changed`
and `data-search`, holding `Phoenix.HTML.raw(block.html)`. Reads `block` (`changed?`, `html`,
`first`, `last`) and `@marks`; calls the private `block_mark/2` (`:257-265`). No event. Its container
(`div.rendered.space-y-2.p-4`, `:194`) and the "N lines removed" note (`:195-197`) are the File's.
The link's `source` is `app.css`, not the markup.

### Atom

**Loading bar** — no markup. `backend/assets/js/app.js:38-47` configures the topbar library.

### Stale links

`connect.json` says these, and the code now says otherwise:

| Link | `connect.json` | Code |
|---|---|---|
| File header, notes | "badge-outline in the design, badge-ghost in the code today" | `badge-outline` (`file_diff.ex:104-105`) |
| Markdown body, notes | "The class .markdown has no rules in app.css yet" | it has (`app.css:250-270`) |
| Code excerpt, template | `overflow-x-auto bg-base-200 p-2 text-xs` | plus `rounded-field`, in all four copies |
| Textarea, template | `textarea textarea-bordered w-full` | `textarea w-full`, in all six |
| Input, template | `input input-sm input-bordered w-72` | `input input-sm w-72` (`search_bar.ex:39`) |

## 2. The duplications

### The textarea forms

A search for `<textarea` finds six. All have `class="textarea w-full"`.

| | A. Composer | B. Edit, Thread | C. Reply, Thread | D. Edit, Forge's Thread | E. Reply, Forge's Thread | F. Summary |
|---|---|---|---|---|---|---|
| Lines | `thread_components.ex:200-218` | `thread_components.ex:98-110` | `thread_components.ex:154-190` | `remote_thread_components.ex:52-64` | `remote_thread_components.ex:90-109` | `publish_dialog.ex:194-199` |
| Drawn when | always (the caller decides) | `@editing == comment.id` | `@thread.open? and Reviewing.sent?(@thread)` | `@editing == draft.id` | `@thread.replying?` | the plan is read |
| Form `id` | `composer` | `edit-<comment id>` | `reply-<Thread name>` (`T1`) | `edit-<draft id>` | `reply-<Forge thread id>` | none: inside `#publish-form` |
| `phx-submit` | `start_thread` | `save_comment` | `reply` | `save_comment` | `save_reply` | `publish`, of the whole form, to `@myself` |
| Hidden input | none | `_id` = comment id | `thread` = Thread id | `_id` = draft id | `_id` = Forge thread id | none |
| Form class | `my-1 flex flex-col gap-2 rounded-box border border-primary bg-base-100 p-3 font-sans text-sm` | `flex flex-col gap-2` | `flex flex-col gap-2`, in a `div.mt-2.flex.flex-col.gap-2` that holds nothing else | `flex flex-col gap-2` | `mt-2 flex flex-col gap-2` | n/a |
| Before the textarea | `<p>` "New Thread on …" | hidden input | hidden input | hidden input | hidden input | n/a |
| `name` | `body` | `body` | `body` | `body` | `body` | `summary` |
| `data-enter-sends` | yes | yes | yes | yes | yes | no |
| `rows` | 3 | 3 | 2 | 3 | 3 | 3 |
| Placeholder | "Write a Comment (markdown)" | none | "Ask the agent (markdown)" on a Pull Request, else "Reply (markdown)" | none | "Reply (markdown)" | "Summary (optional, markdown): the review body" |
| Initial text | none | `Reviewing.write_suggestion(comment.body, comment.suggestion)` | none | `draft.body` | none | `@summary` |
| `phx-mounted` | `JS.focus()` | none | none | none | `JS.focus()` | none |
| Submit button | "Comment" | "Save" | "Ask" on a Pull Request, else "Reply" | "Save" | "Reply" | "Publish …", `btn btn-primary` in the `modal-action` |
| Second button | "Cancel", `cancel_composer` | "Cancel", `cancel_edit` | **"Resolve"** (`resolve`) or **"Reopen"** (`reopen`), with `phx-value-id` | "Cancel", `cancel_edit` | "Cancel", `cancel_reply` | "Cancel", `btn btn-ghost`, `cancel` to `@myself` |

What A to E share exactly: the textarea's `data-enter-sends name="body" class="textarea w-full"`, the
button row `<div class="flex gap-2">`, the submit `<button type="submit" class="btn btn-primary
btn-sm">` and the second `<button type="button" class="btn btn-ghost btn-sm">`.

- **B and D are the same markup** but for the initial text and the variable's name.
- **A is also the Card**: the form element carries the Composer's border, padding and margin.
- **C has no Cancel** and is always open; its second button acts on the Thread. E opens from a
  "Reply" button (`remote_thread_components.ex:111`) and is closed by Cancel.
- **The margin above sits in three places**: on the form (E), on a wrapper (C), or on the Comment's
  `div` around the form (B: `mt-1`, `thread_components.ex:96`; D: `mt-2 border-l-2 border-primary
  pl-2`, `remote_thread_components.ex:50`).
- **The handlers match on these names** (`show.ex:99-132`): `start_thread` takes `body`;
  `save_comment` and `save_reply` take `_id` and `body`; `reply` takes `thread` and `body`.
- A writes `Phoenix.LiveView.JS.focus()` in full (`thread_components.ex:212`) though the module
  aliases `JS`.
- **F is not a Comment form**: no form of its own, no `data-enter-sends`, buttons of the default
  size in a `modal-action`, and a `phx-change` on the form around it (`publish_dialog.ex:133-139`).

### The two modals

A search for `modal` finds two, and no third. The Confirm is an Alert (`confirming.ex:62`).

| | Shortcuts dialog | Publish dialog |
|---|---|---|
| Lines | `reading_aids.ex:140-157` | `publish_dialog.ex:119-221` |
| Drawn by | the function component `ReadingAids.bar/1` | the LiveComponent's `render/1`: the modal is its root element |
| Outer element | `<dialog id="shortcuts" phx-update="ignore" class="modal">` | `<div id="publish" class="modal modal-open" role="dialog" aria-modal="true">` |
| In the DOM | always | only while `@publishing` and the Session is open (`show.ex:506-511`) |
| Opened by | the browser: `showModal()` from the `.ReadingKeys` hook (`reading_aids.ex:175`, `:219`) | the server: `open_publish` sets `publishing` (`show.ex:128-129`) |
| Closed by | `form[method=dialog]`: "Done", a click on the backdrop, Escape (native) | `phx-click="cancel" phx-target={@myself}`, which sends `{PublishDialog, :closed}` to the page (`publish_dialog.ex:69-72`, `show.ex:337-338`); or a Publish that went through |
| Backdrop | `<form method="dialog" class="modal-backdrop"><button>close</button></form>` (`:156`) | none |
| Box | `modal-box` | `modal-box max-w-2xl` |
| Title | `<h2 class="text-lg font-semibold">` | `<h3 class="text-lg font-semibold">` |
| Actions | `<form method="dialog" class="modal-action">` with `<button class="btn">Done</button>` | `<div class="modal-action">` inside `#publish-form` with "Cancel" (`btn btn-ghost`, `type="button"`) and the submit (`btn btn-primary`); in the failed state a bare `<button class="btn">Close</button>` outside any `modal-action` (`:128`) |
| Content | static: the shortcut groups | an `.async_result` over `@plan`: loading, failed, or the form |
| Patched by LiveView | no (`phx-update="ignore"`) | yes |

The Publish dialog's actions are inside its `<form>`, because the submit button submits it. The
Shortcuts dialog's actions are a form of their own.

### The button groups

A search for `join` finds three.

| | Diff layout choice | Changes shown | Previous / Next Thread |
|---|---|---|---|
| Lines | `show.ex:587-598` | `reloading.ex:395-410` | `reading_aids.ex:114-131` |
| In | `Show.render/1` | `Reloading.bar/1` | `ReadingAids.bar/1` |
| Container | `<div class="join" role="group" aria-label="Diff layout">` | the same with `aria-label="Changes shown"`, and `:if={@since_available or @base_available}` | `<div class="join">`: no `role`, no `aria-label` |
| Buttons | a `:for` over two `{layout, label}` | a `:for` over `views/2` (two or three) | two, written out |
| Button class | `["btn btn-sm join-item", @diff_layout == layout && "btn-active"]` | `["btn btn-sm join-item", @view == view && "btn-active"]` | `"btn btn-sm join-item"` |
| `aria-pressed` | yes | yes | no |
| `type` | none | none | `button` |
| Event | `phx-click="layout"`, `phx-value-layout` | `phx-click="show_changes"`, `phx-value-view` | none: the `.ReadingKeys` hook hears the click on `[data-visit]` and pushes `visit_thread` with `direction` and `from` (`reading_aids.ex:172-174`, `:245-247`) |
| Other attributes | `data-layout-choice` (read by `.KeepPlace`) | none | `data-visit`, `title` |
| Content | the label | the label | `<.icon>` and the label |

The first two are one piece of markup with other values. The third shares the two classes only.

`reloading.ex` has `use Phoenix.Component` (`:18`), not `use AkshuallyWeb, :html`, so
`CoreComponents` and the `Layouts` alias are not imported there. The same holds for
`thread_components.ex` and `remote_thread_components.ex`.

### The Thread and the Forge's Thread

`ThreadComponents.thread/1` (`thread_components.ex:43-74`) has two clauses. The first matches an
`Akshually.Forge.RemoteThread` and calls `RemoteThreadComponents.remote_thread(assigns)` as a plain
function (`:43-44`); nothing else calls `remote_thread/1`. `RemoteThreadComponents` in turn calls
`ThreadComponents.describe/1` (`remote_thread_components.ex:32`), so the two modules depend on each
other. Both declare the same three attrs (`thread`, `editing`, `open?`) with the same defaults.

| Part | Thread (`thread_components.ex`) | Forge's Thread (`remote_thread_components.ex`) |
|---|---|---|
| `<article>` class | `my-1 min-w-0 break-words rounded-box border border-base-300 bg-base-100 p-3 font-sans text-sm` (`:51`) | identical (`:29`) |
| `id` | `thread-<id>` (`:49`) | `remote-thread-<id>` (`:26`) |
| Data attributes | `data-thread` = the Thread's name (`:50`) | `data-remote-thread` = its id, `data-state` = `outdated`, `resolved` or `open` (`:27-28`, `state/1` `:161-163`) |
| `<header>` class | `mb-1 flex flex-wrap items-center gap-2 text-xs` (`:53`) | identical (`:31`) |
| Name | `<span class="font-semibold text-base-content/70">` with `T1` (`:54`) | none |
| Anchor | `describe(Reviewing.anchor(@thread))` (`:55`) | `ThreadComponents.describe(anchor(@thread))`, with a private `anchor/1` that maps `start_line` and `end_line` and has no clause for a whole-Review Thread (`:32`, `:165-168`) |
| Outdated Badge | `data-outdated`, `badge badge-sm badge-warning` (`:56`) | no `data-outdated`, `badge badge-warning badge-sm` (`:33`) |
| Reopened Badge | `badge badge-sm badge-outline` (`:57`) | none; a pending resolution shows in the reply row instead |
| Resolved collapse | `<details>` inline, and `<.conversation>` written twice, inside it and beside it (`:59-71`) | the private `collapsed_when_resolved/1` with a slot, two clauses (`:35`, `:132-149`) |
| `<details>` `id` | `resolved-<Thread name>` (`:61`) | `remote-resolved-<id>` (`:142`) |
| `<details>` JS | `phx-mounted={JS.ignore_attributes("open")}` | the same |
| `<summary>` | `cursor-pointer text-xs`, Badge `badge badge-success badge-sm` (`:64-65`) | identical classes (`:143-144`) |
| Summary text | "Resolved by the agent" or "Resolved by you" (`resolved_by` is an atom, `:66`) | "Resolved by" and `resolved_by` as it is, a Forge user's name (`:144`) |
| Excerpt | `<pre class="mb-1 overflow-x-auto rounded-field bg-base-200 p-2 text-xs">` of `@thread.excerpt` (`:88-91`) | identical classes, of `@thread.diff_hunk` (`:37-40`) |
| A Comment's wrapper | one loop: `<div id="comment-<id>" data-author class="mt-1">` (`:92-97`) | two loops: the Forge's Comments in `<div class="mt-1">` with no id (`:41`), then the reply Drafts in `<div id="comment-<id>" data-reply-draft class="mt-2 border-l-2 border-primary pl-2">` (`:46-51`) |
| Author label | "Agent", only when `comment.author == :agent` (`:112`) | always: `comment.author`, a string (`:42`); "You" on a reply Draft (`:66`). Same classes: `text-xs font-semibold text-base-content/70` |
| Body | Markdown body (`:113-115`) | Markdown body (`:43`, `:67`) |
| Suggested change | a label and a Code excerpt (`:116-117`) | none |
| Badge and links row | `mt-1 flex items-center gap-2 text-xs`, drawn only `:if={editable?(comment) or comment.published_at}` (`:118-121`) | the same classes, on a reply Draft only, drawn always (`:68`); a Forge's Comment has no row |
| Badges | Draft, Agent's Draft, Published (`:122-126`) | Draft, Published (`:69-70`) |
| Links | Keep (`keep_comment`), Edit (`edit_comment`), Discard (`discard_comment`), the last two when `@open? and editable?(comment)` (`:127-150`) | Edit, Discard, when `@open? and Reviewing.draft?(draft)` (`:71-86`); no Keep |
| Edit form | form B | form D |
| Reply area | form C, always open while `@thread.open? and Reviewing.sent?(@thread)` | a row `mt-1 flex items-center gap-2` while `@thread.repliable? and not @thread.replying?` (`:110-126`), or form E while `@thread.replying?` |
| Resolve, Reopen | the second button of form C: `resolve` or `reopen`, done at once (`:170-187`) | a button of the row: `ask_resolution` with `phx-value-resolved`, labelled "Resolve", "Reopen", "Keep open" or "Keep resolved" (`:115-122`, `:152-159`); then a Badge `data-pending-resolution` "Resolve on Publish" or "Reopen on Publish" (`:123-125`) |
| Events | `save_comment`, `cancel_edit`, `keep_comment`, `edit_comment`, `discard_comment`, `reply`, `resolve`, `reopen` | `save_comment`, `cancel_edit`, `edit_comment`, `discard_comment`, `reply_in_forge`, `save_reply`, `cancel_reply`, `ask_resolution` |
| Private components | `conversation/1`: the excerpt, every Comment and the reply form (`:83-192`) | `collapsed_when_resolved/1`; the rest is inline in `remote_thread/1` |

No event of either has a `phx-target`, so inside a File (a LiveComponent) they still reach the page.

The private link "Comment" points at `conversation/1`, which draws more than a Comment: the
excerpt, all Comments and the reply form. No function draws one Comment, in either module.

### Further duplication the ticket does not name

| What | Copies | How they differ |
|---|---|---|
| **Code excerpt** (`<pre>`) | `thread_components.ex:88-91`, `:117`; `remote_thread_components.ex:37-40`; `publish_dialog.ex:241-247`; and the `pre` rule for markdown, `app.css:258` | Classes `overflow-x-auto rounded-field bg-base-200 p-2 text-xs` in all four; the two excerpts add `mb-1`; the Draft card's is a class list that adds `text-base-content/70` when not sent |
| **The Resolved collapse** (`<details>` and its summary) | `thread_components.ex:59-70`, `remote_thread_components.ex:140-148` | the `id` and the summary's words, as in the table above |
| **A Comment's badge and links row** | `thread_components.ex:118-151`, `remote_thread_components.ex:68-87` | as in the table above |
| **The Card's classes** | `thread_components.ex:51`, `remote_thread_components.ex:29` (identical); `thread_components.ex:203` (Composer: `border-primary`, `flex flex-col gap-2`, no `min-w-0 break-words`); `publish_dialog.ex:234` (Draft card: no `my-1`, `min-w-0 break-words` or `font-sans`); `file_diff.ex:85` (File: `rounded-box border border-base-300` only) | as listed |
| **Section heading** (`text-sm font-semibold text-base-content/70`) | `show.ex:536` and `:574` (`h2`), `reading_aids.ex:144` (`h3`), `publish_dialog.ex:148` (`h3`, with `mt-2`), `:178` (`legend`) | the element, and one margin |
| **The General and Outdated sections** | `show.ex:535-545`, `:567-584` | the same `<section>`, heading and `<.thread :for>`; the filter (`general_threads/1`, `outdated_threads/1`), the `:if`, and what General adds after the Threads |
| **The list of all Threads** `remote(@remote_threads, @replies, @replying, @session) ++ @threads` | `show.ex:540`, `:569`, `:578`, and in `file_threads/2` (`:388-389`, with `Reloading.placed/2`) | computed again at each place, in the template |
| **An Alert with its text left and buttons right** (`alert … flex justify-between`) | `confirming.ex:62` (warning), `reloading.ex:390` (info), `update_notice.ex:74` (info, `m-2`, `role="status"`) | the buttons' wrapper: `<span class="flex gap-2">`, none (one button), `<div class="flex gap-2">` |
| **Label role** (`text-xs font-semibold text-base-content/70`) | `thread_components.ex:112`, `remote_thread_components.ex:42`, `:66`, `publish_dialog.ex:236` | none |
| **Labelled control** | `file_diff.ex:127-136` (`gap-1 text-xs`, a Checkbox, `phx-click`), `publish_dialog.ex:179-188` (`gap-2 text-sm`, a Radio, no event of its own) | as listed |
| **Loading and its words** | `show.ex:600`, `publish_dialog.ex:124` | the second is inside a `span.text-sm` |
| **The words for a Turn** ("Your Turn", "Agent's Turn") | `show.ex:456`, `sidebar.ex:166-167` | both on a `badge badge-outline`; the Sidebar's is `badge-sm`. The words for an Ending are shared (`Ending.label/1`) |
| **The two reconnect Flashes** | `layouts.ex:76-89`, `:91-104` | `id`, `title` and the selectors built from the id |

### What holds the markup in place

These read the structure of the markup above, so they constrain how it can be wrapped or moved.

- **`.ReadingKeys`** (`reading_aids.ex:158-277`):
  - `unresolved()` selects `#diffs article[id^="thread-"], #diffs article[id^="remote-thread-"]`
    and drops those with a `<details>` as a **direct child** of the article (`:scope > details`),
    a `[data-outdated]` inside, or `data-state` `resolved` or `outdated` (`:240-244`).
  - `escape()` finds the Composer by `document.getElementById("composer")` and its first `textarea`
    (`:224-232`).
  - `enter()` acts on `textarea[data-enter-sends]` and submits `text.form` (`:184-196`).
  - `copyPicked()` reads `#diffs .viewer-line-selected` (`:200`).
- **`ReadingAids.dom_id/1`** builds `thread-<id>` and `remote-thread-<id>` (`reading_aids.ex:70-71`).
- **`.KeepPlace`** (`show.ex:624-673`) reads `[data-layout-choice]`, `[data-side]`, `[data-file]`,
  `[data-row]`, `[data-line]`, `[data-kind]`.
- **`app.css:145`**: `.viewer:not(.viewer-sbs) > :not(.viewer-line) { max-width: 100cqw; }` holds a
  Thread or the Composer to the visible width in the stacked layout. It needs them to be direct
  children of `div.viewer`, which `FileDiff.annotations/1` gives them (`file_diff.ex:291-296`).
- **`app.css:178-179`**: `.viewer-sbs .viewer-row > .annot-old` and `.annot-new` place a Thread
  under its side (`file_diff.ex:281`, `:284`).
- **`app.css:268-270`**: `.markdown > …` spaces the direct children of the Markdown body.
- **Colocated hooks.** Four are written in markup as `<script :type={Phoenix.LiveView.ColocatedHook}>`:
  `.KeepPlace` and `.NearViewport` (`show.ex:624`, `:675`), `.ReadingKeys` (`reading_aids.ex:158`),
  `.SearchKeys` (`search_bar.ex:69`), `.SearchScroll` (`file_diff.ex:209`). A name with a leading dot
  belongs to the module it is written in: `FileDiff` uses the page's hook by its full name,
  `phx-hook="AkshuallyWeb.SessionLive.Show.NearViewport"` (`file_diff.ex:151`).
- **Tests and the capture script select on ids**: `#composer` (seven test files and
  `design/screenshots/capture.mjs`), `#publish`, `#publish-form`, `#shortcuts`, `#general`,
  `#reply-…`, `#resolved-…`, `#comment-…`, `#diffs`, `#sidebar`, `#update-notice`, `#flash-group`,
  `#confirm-end`, `#reading-aids`, `#search-bar`. `reading_aids_live_test.exs:321-336` pins the
  Shortcuts dialog's elements and classes (`#shortcuts dt.text-sm kbd.kbd-sm`, `#shortcuts
  h2.text-lg.font-semibold`).

## 3. The function components today

Twenty-three functions take assigns and render `~H`, not counting the three `render/1` callbacks.
Fifteen are public, eight private. Every one declares its attrs and slots but `Layouts.window/1`.

### Public

| Component | Attrs and slots | Called from | Modules |
|---|---|---|---|
| `CoreComponents.flash/1` (`core_components.ex:36`) | `id`, `flash`, `title`, `kind`, `rest` (global); slot `inner_block` | `layouts.ex:73`, `:74`, `:76`, `:91` | 1 |
| `CoreComponents.icon/1` (`:89`) | `name`, `class` | `core_components.ex:52`, `:53`, `:60`; `layouts.ex:88`, `:103`; `file_diff.ex:97`; `reading_aids.ex:121`, `:129`; `sidebar.ex:126` | 5 |
| `Layouts.window/1` (`layouts.ex:17`) | **none declared**; reads `@sidebar_sessions`, `@sidebar_collapsed`, `@shown_session`, `@update_notice`, `@update_error`, `@inner_content` | the router, as the layout of `live_session :window` (`router.ex:18`) | 1 |
| `Layouts.app/1` (`:47`) | `flash`, `wide`; slot `inner_block` | `index.ex:15`, `show.ex:438` | 2 |
| `Layouts.flash_group/1` (`:70`) | `flash`, `id` | `layouts.ex:55`; and `layouts_test.exs` directly | 1, its own |
| `ThreadComponents.thread/1` (`thread_components.ex:43`, `:46`) | `thread`, `editing`, `open?` | `show.ex:537`, `:575`; `file_diff.ex:142`, `:282`, `:293` | 2 |
| `ThreadComponents.composer/1` (`:198`) | `anchor` | `show.ex:553`; `file_diff.ex:285`, `:294` | 2 |
| `RemoteThreadComponents.remote_thread/1` (`remote_thread_components.ex:23`) | `thread`, `editing`, `open?` | `thread_components.ex:44`, as a function call | 1 |
| `UpdateNotice.notice/1` (`update_notice.ex:68`) | `notice`, `error` | `layouts.ex:24` | 1 |
| `Sidebar.window/1` (`sidebar.ex:114`) | `sessions`, `collapsed`, `shown`; slot `inner_block` | `layouts.ex:19` | 1 |
| `Confirming.confirm/1` (`confirming.ex:60`) | `what`, `session`, `drafts` | `show.ex:499` | 1 |
| `Ending.badge/1` (`ending.ex:27`) | `session` | `show.ex:496` | 1 |
| `SearchBar.bar/1` (`search_bar.ex:21`) | `search` | `show.ex:533` | 1 |
| `ReadingAids.bar/1` (`reading_aids.ex:104`) | `changeset` (declared at `:73`, above the `@shortcuts` attribute) | `show.ex:505` | 1 |
| `Reloading.bar/1` (`reloading.ex:380`) | `offered`, `view`, `since_available`, `base_available`, `source`, `pull_request_state` | `show.ex:513` | 1 |

`Layouts` also has `root/1`, embedded from `components/layouts/root.html.heex` (`layouts.ex:11`),
the root layout of the router (`router.ex:8`). It is not counted above.

- **Used from two modules or more**: `icon/1`, `thread/1`, `composer/1`, `Layouts.app/1`.
- **Public, used from one module only**: the other eleven.
- **Used nowhere**: none.
- `Ending.badge/1` has no link of its own in `connect.json`: the Session header's pointer names it.
- Not components, though they take `assigns`: `PublishDialog.button_label/1` and `chosen/1`
  (`publish_dialog.ex:97-114`) return a string and a Verdict. `ErrorHTML.render/2` returns text.
  `CoreComponents.show/2` and `hide/2` are JS commands.

### Private

All eight are used from their own module only, as a `defp` must be.

| Component | Attrs and slots | Called from | Link |
|---|---|---|---|
| `ThreadComponents.conversation/1` (`thread_components.ex:83`) | `thread`, `editing`, `open?` | `:69`, `:71` | Comment (private) |
| `RemoteThreadComponents.collapsed_when_resolved/1` (`remote_thread_components.ex:137`, `:140`) | `thread`; slot `inner_block` | `:35` | none |
| `FileDiff.annotations/1` (`file_diff.ex:276`, `:291`) | `threads`, `composer`, `numbers`, `editing`, `open?`, `sbs?` | `:167`, `:184` | none |
| `FileDiff.row/1` (`:305`, `:313`) | `row`, `path`, `open?`, `composer` | `:182` | Side by side row (private) |
| `FileDiff.cell/1` (`:328`, `:334`) | `line`, `side`, `path`, `open?`, `composer` | `:317`, `:318` | none (named in the Side by side row's notes) |
| `FileDiff.diff_line/1` (`:368`) | `line`, `path`, `open?`, `composer` | `:161`, `:309` | Diff line (private) |
| `FileDiff.hit/1` (`:394`) | `path`, `side`, `number` | `:347`, `:380` (twice) | Line button (private) |
| `PublishDialog.draft_card/1` (`publish_dialog.ex:229`) | `thread`, `comments`, `sent` | `:141`, `:151` | Draft card (private) |

### The two LiveComponents

- **`FileDiff`** (`file_diff.ex`), the File. Rendered at `show.ex:607-620` with `id`
  `"file-" <> path`. Its own state: `coloured`, `rendered`, `marks`, `folded`, set by
  `send_update` from `show.ex:197`, `:244`, `:286`, `:293`, `reloading.ex:329`, `viewing.ex:61` and
  `searching.ex:115`. It handles one event, `toggle_fold`. It imports `ThreadComponents`.
- **`PublishDialog`** (`publish_dialog.ex`), the Publish dialog. Rendered at `show.ex:506-511` with
  `id="publish"`. Its own state: `plan` (async), `verdict`, `summary`, `error`, `busy`. It handles
  `change`, `publish` and `cancel`, all with `phx-target={@myself}`, and tells the page
  `{PublishDialog, :closed}`.

### Design components whose function has another name

The map's destination names each component after its design component. Today:

| Design component | Function |
|---|---|
| Comment (molecule) | `ThreadComponents.conversation/1`, private, which draws more than one |
| Line button (atom) | `FileDiff.hit/1` |
| Side by side row | `FileDiff.row/1` |
| Forge's Thread | `RemoteThreadComponents.remote_thread/1` |
| Sidebar | `Sidebar.window/1` |
| Update notice | `UpdateNotice.notice/1` |
| Reading aids, Reload bar, Search bar | `ReadingAids.bar/1`, `Reloading.bar/1`, `SearchBar.bar/1` |
| Confirm | `Confirming.confirm/1` |
| File | the LiveComponent `FileDiff` |
| Button group, Code excerpt, Labelled control (molecules) | none: a class link |

## 4. The five slices

### What each slice holds

| Slice | Components | Markup | Files |
|---|---|---|---|
| 1. The Session page | Session header, Waiting for the agent, General, Outdated, Changeset, Diff layout choice, No-Session text | `show.ex:439-497`, `:521-531`, `:535-565`, `:567-584`, `:586-621`; `index.ex:16-21` | `show.ex`, `index.ex` |
| 2. The diff | File header, Rendered block | `file_diff.ex:87-138`, `:198-206` | `file_diff.ex` |
| 3. The conversation | Thread, Forge's Thread, Comment form, the textarea forms, Markdown body | all of `thread_components.ex` and `remote_thread_components.ex`; `publish_dialog.ex:194-199` if the summary counts | `thread_components.ex`, `remote_thread_components.ex`, perhaps `publish_dialog.ex` |
| 4. The frame and aids | Sidebar row, Shortcut row, Shortcuts dialog, the button groups | `sidebar.ex:134-156`; `reading_aids.ex:147-148`, `:140-157`, `:114-131`; `show.ex:587-598`; `reloading.ex:395-410` | `sidebar.ex`, `reading_aids.ex`, `show.ex`, `reloading.ex` |
| 5. The dialogs | one modal | `reading_aids.ex:140-157`, `publish_dialog.ex:119-221` | `reading_aids.ex`, `publish_dialog.ex` |

The cut names each of the fourteen pointers that are to go exactly once (7, 2, 2, 3, 0).

### Where slices meet

**The same lines in two slices**

- `show.ex:587-598` is the Diff layout choice (slice 1) and a button group (slice 4).
- `reading_aids.ex:140-157` is the Shortcuts dialog (slice 4) and a modal (slice 5). The Shortcut
  row (slice 4) is inside it.
- `publish_dialog.ex:194-199`, the summary textarea, is inside the Publish dialog (slice 5) and is
  a textarea form if slice 3 counts it.

**Files in more than one slice**

| File | Slices |
|---|---|
| `show.ex` | 1, 4 |
| `reading_aids.ex` | 4, 5 |
| `publish_dialog.ex` | 5, and 3 if the summary or the Draft card's Code excerpt is merged there |
| `thread_components.ex`, `remote_thread_components.ex` | 3 |
| `file_diff.ex` | 2 |
| `sidebar.ex`, `reloading.ex` | 4 |
| `index.ex` | 1 |

**A component of one slice drawn inside another's**

- General and Outdated (1) draw `<.thread>` and `<.composer>` (3), through their public entries:
  `show.ex:537`, `:553`, `:575`.
- The Changeset (1) draws the File (2): `show.ex:607`.
- The File (2) draws `<.thread>` and `<.composer>` (3): `file_diff.ex:142`, `:282`, `:285`, `:293`,
  `:294`. It also uses slice 1's `.NearViewport` hook by the page's module name (`file_diff.ex:151`).
- The Reload bar and the Reading aids, which no slice names, each hold a button group (4).
- The Publish dialog (5) holds the Draft card with a Code excerpt, a Labelled control and a
  textarea.
- The Session header (1) draws `Ending.badge/1`, whose words the Sidebar row (4) shares through
  `Ending.label/1`.

**Private functions the markup calls**

The seven components of slice 1 in `show.ex` call private functions of `Show`: `agent_turns?/1`,
`hand_over_label/1`, `general_threads/1`, `outdated_threads/1`, `remote/4`, `reviewable?/1`,
`unplaced?/2`, `file_threads/2`, `composer_in/2`, `editing_in/2` (`show.ex:350-433`). The File
header calls `large?/1` and `markdown?/1` of `FileDiff`; the Rendered block calls `block_mark/2`;
the Sidebar row calls `label/1` of `Sidebar`. `remote/4` with the two lists is evaluated three
times in the template and once more per file.

**Hooks and selectors across slices**

The `.ReadingKeys` hook, written in the Reading aids (4), reads slice 3's markup: `#composer`,
`article[id^="thread-"]`, `:scope > details`, `[data-outdated]`, `data-state`,
`textarea[data-enter-sends]`. The `.KeepPlace` hook, written in `Show.render/1` beside slice 1's
markup, reads `[data-layout-choice]` on the Diff layout choice (1, 4) and the File's lines (2).

### In no slice by name

- **Code excerpt**: four copies, three in slice 3's files and one in the Publish dialog.
- **Labelled control**: one copy in the File header (2), one in the Publish dialog (5).
- **Comment**: no function draws one; `conversation/1` and the two loops of `remote_thread/1` do.
- **Draft card**, **Diff line**, **Side by side row**: private function components already.
- The duplications of the table [above](#further-duplication-the-ticket-does-not-name) that no
  slice names: the Resolved collapse, the badge and links row, the Section heading, the Alert with
  buttons, the list of all Threads.
- The organisms whose function has another name (the table above).

### Reading

**The cut holds for slices 2 and 3.** Each has files of its own that no other slice edits
(`file_diff.ex`; the two Thread modules), and the others reach them only through `thread/1`,
`composer/1` and the File LiveComponent, whose calls do not change. Slice 3 is the one whose
markup two hooks and two CSS rules read by structure.

**It holds for slice 1 except for one component.** The Diff layout choice is at once slice 1's
component and one of slice 4's button groups, on the same twelve lines, and it shares line 600
with the Changeset. The No-Session text touches nothing else.

**It does not hold between slices 4 and 5.** The Shortcuts dialog is named in slice 4 and is one
of the two modals of slice 5; the Shortcut row is inside it. Without the Shortcuts dialog and the
Diff layout choice, slice 4 is the Sidebar row and two joins in two bars; slice 5 without the
Shortcuts dialog is the shell of the Publish dialog.

**What is shared is used by more than one slice**: the button group by slice 1 and by two bars;
the modal by the Shortcuts dialog and the Publish dialog; the Code excerpt by slices 3 and 5; the
Labelled control by slices 2 and 5; a textarea form by slice 3 and, if the summary counts, slice 5.

The evidence does not say whether the shared pieces come first, come with their first user, or
form a slice. That is for "The slices and their order".

## What was not verified

- **Pixels.** Whether two copies with the same classes draw the same, and whether the copies'
  differences (an `h2` or an `h3`, the order of a Badge's classes, whitespace inside a `div`) show,
  was not looked at: nothing was rendered.
- **Colocated hook names.** That a dot-prefixed hook takes the name of the module it is written
  in, so moving a `<script>` to another module renames it, is inferred from `file_diff.ex:151`
  and from what I know of Phoenix LiveView; it was not tried.
- **`design/design.figcraft`** was not opened. Levels and names are those of `DESIGN_SYSTEM.md`;
  that the links stored in the file equal `connect.json` was not checked.
- **The Forge's Thread's badge and links row** is drawn for every reply Draft
  (`remote_thread_components.ex:68`). Whether one can be neither a Draft nor published, which
  would leave the row empty, depends on what `show.ex:364-365` puts in `drafts`, and was not
  followed into the domain.
- **Tests**: which selectors the tests use was found by a search for ids, not by reading each test.
