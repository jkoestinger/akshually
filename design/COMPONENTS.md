# Components

Part of [`DESIGN_SYSTEM.md`](DESIGN_SYSTEM.md). The design file holds one design component for each function component, class or piece of markup in the tables below. Each table lists the level's components, what each is, and its link (see [link kinds](DESIGN_SYSTEM.md#6-components)). Variants, properties and slots stay in `design/design.figcraft`.

A level's render is in [`renders/`](renders/): [tokens](renders/tokens.png), [atoms](renders/atoms.png), [molecules](renders/molecules.png), [organisms](renders/organisms.png), [templates](renders/templates.png) and [window-states](renders/window-states.png).

## Atoms

Seen on [`renders/atoms.png`](renders/atoms.png). The ten Icons are on [`renders/tokens.png`](renders/tokens.png).

| Component | What it is | Link |
|---|---|---|
| Button | A daisyUI button: neutral (the default), primary, ghost and error; sizes `btn-sm` and `btn-xs`; hover, focus, disabled and active states. | class `btn` (daisyUI) |
| Badge | A daisyUI badge: a small label in a colour, outlined or filled; sizes `badge-sm` and `badge-lg`. | class `badge` (daisyUI) |
| Alert | A daisyUI alert, drawn empty: what it says and its buttons are put in by what uses it. Info, warning, error, and the soft info one. | class `alert` (daisyUI) |
| Textarea | A daisyUI textarea, with placeholder, filled and focus states. | class `textarea` (daisyUI) |
| Input | A daisyUI `input-sm` text field, 288 px wide, with placeholder, filled and focus states. | class `input` (daisyUI) |
| Checkbox | A daisyUI `checkbox-xs`. | class `checkbox` (daisyUI) |
| Radio | A daisyUI `radio-sm`. | class `radio` (daisyUI) |
| Kbd | A key cap: `kbd-sm` on a `<kbd>`. | class `kbd` (daisyUI) |
| Link | A daisyUI link, underlined, with a focus state. | class `link` (daisyUI) |
| Loading | A daisyUI loading spinner. | class `loading` (daisyUI) |
| Modal box | A daisyUI modal box, with its Dialog title (an `h2`) at the top and the rest drawn empty: 512 px wide for the shortcuts, 672 px for the Publish dialog. | call `AkshuallyWeb.CoreComponents.modal_box/1`, which carries the title; each dialog draws its own outer element and its own backdrop and actions |
| Menu row | A row of a daisyUI menu (default, hover, active), drawn empty. | class `menu` (daisyUI) |
| Menu title | The title of a daisyUI menu. | class `menu-title` (daisyUI) |
| Join | A daisyUI join, which holds buttons side by side, drawn empty. | class `join` (daisyUI) |
| Card | A bordered box with `p-3`: on `base-100` for the Thread, the Forge's Thread and the Composer, and on `base-200` for the Draft card inside the Publish dialog; a File keeps the border without padding or fill. | class `rounded-box` (Tailwind) |
| Loading bar | The bar at the top of the Window while a page loads. | **pointer**: the topbar library, configured in `backend/assets/js/app.js` |
| Gutter | The line numbers and the `+` or `-` mark of a diff line, stacked or side by side. | class `viewer-line` (app.css; the gutter is its `::before`) |
| Line button | The invisible button over a line number that starts a Thread on that line; shows a primary `+` badge on hover and keyboard focus. | private `AkshuallyWeb.SessionLive.FileDiff.line_button/1` |
| Wrapped-line arrow | The arrow repeated in the gutter for each further visual line of a wrapped line. | class `viewer-sbs` (app.css; the arrow is the `::after` of a `viewer-code` inside it) |
| Search match | The outline laid over a line that holds a Search match; the current match is filled. | class (an attribute selector of `app.css`): `data-search="match"` or `data-search="current"` |
| Code text | Code in the mono font, one text layer per syntax colour. | class `viewer-code` (app.css) |
| Icon/bars-3 | The heroicons outline icon `hero-bars-3`. | call `AkshuallyWeb.CoreComponents.icon/1` |
| Icon/chevron-right | The heroicons outline icon `hero-chevron-right`. | call `AkshuallyWeb.CoreComponents.icon/1` |
| Icon/chevron-down | The heroicons outline icon `hero-chevron-down`. | call `AkshuallyWeb.CoreComponents.icon/1` |
| Icon/chevron-up | The heroicons outline icon `hero-chevron-up`. | call `AkshuallyWeb.CoreComponents.icon/1` |
| Icon/information-circle | The heroicons outline icon `hero-information-circle`. | call `AkshuallyWeb.CoreComponents.icon/1` |
| Icon/exclamation-circle | The heroicons outline icon `hero-exclamation-circle`. | call `AkshuallyWeb.CoreComponents.icon/1` |
| Icon/x-mark | The heroicons outline icon `hero-x-mark`. | call `AkshuallyWeb.CoreComponents.icon/1` |
| Icon/arrow-path | The heroicons outline icon `hero-arrow-path`. | call `AkshuallyWeb.CoreComponents.icon/1` |
| Icon/plus | The heroicons outline icon `hero-plus`, 16 px: the Line button draws it on hover and focus. | call `AkshuallyWeb.CoreComponents.icon/1` (no template calls it) |
| Icon/arrow-turn-down-right | The heroicons icon `hero-arrow-turn-down-right`, solid, 16 px: the Wrapped-line arrow draws it. | call `AkshuallyWeb.CoreComponents.icon/1` (no template calls it) |

## Molecules

Seen on [`renders/molecules.png`](renders/molecules.png).

| Component | What it is | Link |
|---|---|---|
| Button group | A Join of `btn-sm` buttons: the Diff layout and Changes shown choices (one pressed), or Previous and Next Thread. | call `AkshuallyWeb.CoreComponents.button_group/1` for the two choices; Previous and Next Thread are written out in `AkshuallyWeb.SessionLive.ReadingAids.reading_aids/1` with the class `join` (daisyUI) |
| Comment form | A Textarea over two `btn-sm` Buttons: editing a Comment, replying, the Composer, and replying on the Forge. | private `AkshuallyWeb.ThreadComponents.comment_form/1` |
| Code excerpt | Code on `base-200` (`p-2`, `text-xs`, the field radius, no margin of its own), or `base-100` inside a Draft card: an Outdated Thread's code, a suggested change, a Forge Thread's hunk, a Draft card's suggestion. | call `AkshuallyWeb.CoreComponents.code_excerpt/1` |
| Comment | One Comment of a Thread: author label, Badges, body, suggested change, and the Keep, Edit and Discard links of a Draft. | private `AkshuallyWeb.ThreadComponents.comment/1` |
| Markdown body | The markdown of a Comment's body or a Walkthrough Step's body, in the Rendered view's styles at the surrounding text size (used in Threads, Draft cards, and Walkthrough Steps). | call `AkshuallyWeb.ThreadComponents.markdown_body/1`; its styles are `.markdown` in `backend/assets/css/app.css`, in the rules it shares with `.rendered` |
| Mermaid diagram | A fenced `mermaid` code block rendered client-side inside a Walkthrough Step's Markdown body: diagram viewport with Source toggle, raw source view with Diagram toggle, or inline error alert above the raw source fallback. | **pointer**: `MermaidDiagrams` LiveView hook in `backend/assets/js/mermaid_diagrams.js`, styled by `.mermaid-viewport` and `.mermaid-source` in `backend/assets/css/app.css` |
| Labelled control | A Checkbox or Radio with its label: Viewed on a file, a Verdict in the Publish dialog. | call `AkshuallyWeb.CoreComponents.labelled_control/1` (Viewed, and the Verdicts in `AkshuallyWeb.SessionLive.PublishDialog`) |
| Sidebar row | A Session in the Sidebar: its name, repository or title, and Badges for whose Turn it is or how it ended. | private `AkshuallyWeb.SessionLive.Sidebar.sidebar_row/1` |
| Flash | A message in the Window's corner: an Alert with an icon, the message, an optional title and a close button. | call `AkshuallyWeb.CoreComponents.flash/1` |
| File header | The sticky header of a file in the Changeset: fold button, path, status and Generated or Large file Badges, per-file `+N` / `-M` line counts, Rendered or Diff, Comment on file, Viewed. | private `AkshuallyWeb.SessionLive.FileDiff.file_header/1` |
| Draft card | A Draft in the Publish dialog: a `base-200` Card with where the Draft is, its Markdown body and its `base-100` suggestion Code excerpt (with `bg-base-100` markdown `<pre>` blocks). | private `AkshuallyWeb.SessionLive.PublishDialog.draft_card/1` |
| Shortcut row | A Kbd and what it does, in the Shortcuts dialog. | private `AkshuallyWeb.SessionLive.ReadingAids.shortcut_row/1` |
| Diff line | One line of a file in the stacked layout: Gutter, Line buttons and Code text; context, added, removed, hunk header and note. | private `AkshuallyWeb.SessionLive.FileDiff.diff_line/1` |
| Side by side row | One row of a file in the side by side layout: two cells with a rule between them; an empty cell, a wrapped line, a hunk header. | private `AkshuallyWeb.SessionLive.FileDiff.side_by_side_row/1` |
| Rendered block | One block of a markdown file's Rendered view: heading, paragraph, list, code, table or quote, tinted when it holds changed lines. | private `AkshuallyWeb.SessionLive.FileDiff.rendered_block/1`; its styles are `.rendered` in `backend/assets/css/app.css` |

## Organisms

Seen on [`renders/organisms.png`](renders/organisms.png).

| Component | What it is | Link |
|---|---|---|
| Thread | A Thread: header, the excerpt of an Outdated one, its Comments, and the reply form; a Resolved one collapses to a Badge saying who resolved it. | call `AkshuallyWeb.ThreadComponents.thread/1` |
| Forge's Thread | A Thread already on the Forge, with the Thread's look; the human's reply Drafts sit under its Comments. | private `AkshuallyWeb.ThreadComponents.forges_thread/1`, reached through `AkshuallyWeb.ThreadComponents.thread/1` |
| Composer | The form a new Thread's first Comment is written in, on a Card with a primary border. | call `AkshuallyWeb.ThreadComponents.composer/1` |
| General | The section of Threads on the whole Review, with the Composer and the Comment on the Review button. | call `AkshuallyWeb.SessionLive.Sections.general/1` |
| Outdated | The section of Threads whose code is gone from the Changeset, each with its excerpt. | call `AkshuallyWeb.SessionLive.Sections.outdated/1` |
| File | One file of the Changeset: its File header, any whole-file Threads or Composer, and, unless folded, lines, rows, a Rendered view, or a note that it is binary or waiting to be drawn. | LiveComponent `AkshuallyWeb.SessionLive.FileDiff` |
| Changeset | The changes under review: while they are read, the error when they can't be read, a note when there are none, or the Files. | call `AkshuallyWeb.SessionLive.Sections.changeset/1` |
| Diff layout choice | The choice between the stacked and the side by side Diff layout, with "Reading the changes" beside it while the Changeset is read. | call `AkshuallyWeb.SessionLive.Sections.diff_layout_choice/1`, which calls the Button group; the words are the Changeset's |
| Sidebar | The Window's list of Sessions, and the button that collapses it. | call `AkshuallyWeb.SessionLive.Sidebar.sidebar/1` |
| Update notice | An Update on offer, being installed, installed, or failed. | call `AkshuallyWeb.UpdateNotice.update_notice/1` |
| Flash group | The Flashes in the Window's top right corner, stacked in one container. | call `AkshuallyWeb.Layouts.flash_group/1` |
| No-Session text | What the Window says with no Session open: how to start a Review. | private `AkshuallyWeb.SessionLive.Index.no_session_text/1` |
| Session header | A Session's title and subtitle, whose Turn it is and its actions, or once ended its Ending badge. | call `AkshuallyWeb.SessionLive.Sections.session_header/1` |
| Waiting for the agent | The soft info Alert shown while it is the agent's Turn. | call `AkshuallyWeb.SessionLive.Sections.waiting_for_the_agent/1` |
| Confirm | The question before an Approve or a Close that can't be undone, with Cancel and the end itself. | call `AkshuallyWeb.SessionLive.Confirming.confirm/1` |
| Reading aids | The Changeset's totals, Previous and Next Thread, and the Shortcuts button. | call `AkshuallyWeb.SessionLive.ReadingAids.reading_aids/1` |
| Reload bar | The Pull Request's state on its Forge, the reload offer, and the Changes shown choice. | call `AkshuallyWeb.SessionLive.Reloading.reload_bar/1` |
| Search bar | The sticky bar Search opens: the field, the count of matches, Previous, Next and Close. | call `AkshuallyWeb.SessionLive.SearchBar.search_bar/1` |
| Shortcuts dialog | The keyboard shortcuts, in a native dialog inside the Reading aids. | private `AkshuallyWeb.SessionLive.ReadingAids.shortcuts_dialog/1` |
| Publish dialog | The plan for Publishing a Pull Request's review: Drafts that go out and are left out, Threads to resolve or reopen, the Verdict, the summary. | LiveComponent `AkshuallyWeb.SessionLive.PublishDialog` |

## Templates

Seen on [`renders/templates.png`](renders/templates.png).

| Component | What it is | Link |
|---|---|---|
| Window | The Window at 1280 × 800: the Sidebar, the Update notice, a slot for the page, and the Flash group. | call `AkshuallyWeb.Layouts.window/1` (the layout of `live_session :window`; no template calls it) |
| No Session | The Window with no Session open: the centred column (672 px) with the No-Session text. | call `AkshuallyWeb.Layouts.app/1`, rendered by `AkshuallyWeb.SessionLive.Index` |
| Session | The Window with a Session open: the full-width column with the Session's organisms in their order. | call `AkshuallyWeb.Layouts.app/1` with `wide`, rendered by `AkshuallyWeb.SessionLive.Show` |

## Window states

Seen on [`renders/window-states.png`](renders/window-states.png). A Window state is a Template filled with one situation, at 1280 × 800, once in `dark` and once in `light`, named after its screenshot without the number: no Session open (and with the sidebar collapsed); local work on your Turn, with Drafts, on the agent's Turn, and a local co-review; a Pull Request, and a co-review on your Turn and on the agent's; each Ending (approved, abandoned, closed as a co-review, closed as a Pull Request, published); with a Confirm, the Shortcuts dialog, the Publish dialog, a reload offer, a merged Pull Request or Search with matches; the Changeset being read, unreadable, empty, and shown stacked and side by side; and the frame (an Update on offer, an error Flash, a Session with the sidebar collapsed).
