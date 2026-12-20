# Design system

How the Window looks, and how that is kept true. This document is for whoever writes UI code in `backend/lib/akshually_web` (a human or an agent, who may never open FigCraft) and for whoever changes `design/design.figcraft`. The first reader needs sections 1 to 6. The second needs 7 and 8 too, and [`FIGCRAFT.md`](FIGCRAFT.md).

## 1. What this is

- **`design/design.figcraft`** is the design: every component of the UI, in the `dark` and the `light` theme, built as an atomic design system. It is a [FigCraft](FIGCRAFT.md) file. [`design/renders/`](renders/) holds one image of each of its pages, so the design can be read without FigCraft.
- **`backend/assets/css/app.css`** is the source of values: the colours, radii, sizes and fonts. The file holds the same values as variables and does not replace them.
- **The file is the source of looks**: what each component looks like, in which variants and states. It states the design as it should be. Where the app's code differs, the code is behind. This document lists no differences.
- **`design/figcraft.connect.json`** links each component of the file to the code that draws it (see [Components](#6-components)).
- **The capture scripts** in [`design/screenshots/`](screenshots/README.md) take the app's own screenshots, which the file was built from and is checked against.

### The same-Pull-Request rule

A change to the UI's looks changes `design/design.figcraft` in the same Pull Request. The Pull Request also carries:

- the render of each page that changed, in `design/renders/` (how: [Changing the file](#changing-the-file));
- the Components table of this document, if a component was added, renamed or removed;
- the component's link in `design/figcraft.connect.json`, and in the file, if a function component that has one was renamed, moved or given other attributes, or a class it links to changed. Links are written as [`FIGCRAFT.md`](FIGCRAFT.md#writing-the-links) says; `connect publish` is not safe on this file.

A change to looks is one of these:

- a new or changed token in `app.css`;
- a class or CSS change that alters how a component draws;
- a new component, variant or state;
- a new Window state.

Behaviour, text content, and code that catches up with what the file already shows are not changes to looks.

A new component is placed by [the three tests](#3-levels). A new domain term still goes into [`GLOSSARY.md`](../GLOSSARY.md) first. The reviewer checks all of this; no tooling does.

## 2. Vocabulary

The terms of atomic design live here and nowhere else. The product's terms are in [`GLOSSARY.md`](../GLOSSARY.md).

- **Atom, Molecule, Organism, Template**: the four levels a component can have. [Section 3](#3-levels) says how to tell them apart.
- **Window state**: in [`GLOSSARY.md`](../GLOSSARY.md). It stands for what atomic design calls a page; the glossary avoids that word.
- **Component**: a main component of the file: a set of variants, or a single one. Its **instances** are the copies placed elsewhere; they follow the main. The Components tables name every one.
- **Variant**, **property**: a variant is one version of a component, named `property=value` (`state=hover`). A property is what changes from instance to instance: a text, a boolean, a swapped icon, or a slot.
- **Slot**: a place inside a component that takes any content. A container such as the Card has a slot called `content`, which what is built on it fills. A boolean `sample` shows a slot's placeholder content, and is off where real content is put in.
- **Reference state**: one instance of a component in one situation the app can be in, named after the screenshot it was taken from (`23-thread-agents-draft`). A few have no screenshot.
- **Mode**: a variable has one value per mode, `dark` and `light`.
- **Token**: a value `app.css` declares as a custom property (`--color-base-100`, `--radius-field`, `--diff-added`), and its variable in the file.
- **Scale step**: a step of Tailwind's spacing, type, border-width or opacity scale that the app uses (`p-3`, `text-sm`, `border-l-4`, `opacity-70`), and its variable in the file.
- **Muted**: text in `base-content` at 70 %, set on the text and not on its element.
- **The four text roles**: section heading, label, page title and dialog title ([Text](#text)).
- **Link**: what ties a component to the code that draws it. Five kinds, in [section 6](#6-components). A **pointer** is a link that only says where the markup lives, because no template draws it: a library does.

A component name that is not a glossary term (Code excerpt, Card, Comment form) is defined by its line in the Components tables.

## 3. Levels

Ask three questions in order:

1. **Does it contain no other component?** Then it is an **Atom**: one element, styled by one daisyUI class or one CSS rule. A container with a slot (Alert, Card, Modal box) is an Atom too, drawn empty; what fills it is built one level up.
2. **Is it a whole unit that carries a glossary term or a Phoenix function component?** Then it is an **Organism**. Organisms may hold other Organisms (the Changeset holds Files; a File holds a Thread).
3. **Otherwise it is a Molecule**: a few Atoms doing one job, with neither a glossary term nor a function component of its own.

A **Template** is the arrangement of Organisms in the Window, with placeholder content, and is made of Organisms only. A **Window state** is a Template filled with one situation's content. What one part shows (a Thread, a line, a file) is not a Window state: the states of a part are variants or reference states of its component.

Two more rules:

- **One design component per function component**, and one shared component for markup that has none. Two function components that draw the same thing stay two components (the Thread and the Forge's Thread), with their differences drawn as they are.
- **Markup that no template draws is a component anyway**, named after its glossary term, with a pointer for its link. The Loading bar is the only one: the topbar library draws it.

The Icons are Atoms by these tests. They are built on the Tokens page, beside the variables they are drawn with, and their rows are in the Atoms table.

## 4. Tokens

The file has two variable collections.

**`theme`** has two modes, `dark` and `light`. It holds the tokens of `app.css`, named after their custom properties:

| Custom property | Variable |
|---|---|
| `--color-base-100`, `--color-primary-content`, ... | `color/base-100`, `color/primary-content`, ... (the 16 colours of each daisyUI theme the design uses) |
| `--radius-field`, `--radius-box`, `--radius-selector` | `radius/field`, `radius/box`, `radius/selector` |
| `--size-field`, `--size-selector`, `--border`, `--depth`, `--noise` | `size/field`, `size/selector`, `border`, `depth`, `noise` |
| `--diff-added`, `--diff-removed`, `--diff-hunk`, `--diff-gutter`, `--diff-empty` | `diff/added`, `diff/removed`, `diff/hunk`, `diff/gutter`, `diff/empty` |
| `--syn-keyword`, `--syn-string`, `--syn-comment`, ... | `syn/keyword`, `syn/string`, `syn/comment`, `syn/function`, `syn/type`, `syn/constant`, `syn/punctuation` |
| `--search-match`, `--search-current` | `search/match`, `search/current` |

The diff, syntax and Search colours are tokens of their own, with a value per theme; the rest of the colours are daisyUI's. `secondary` and `accent` are declared in `app.css` but no component uses them, so they are not variables.

`theme` also holds the **`derived/`** colours: those daisyUI computes from the theme and a component then draws, such as a button's border, hover and shadow, the soft alert, and `base-content` at a part of its strength. They are not custom properties. A `derived/` variable is added when an Atom needs one, with each mode's value read from the browser's computed style. `derived/base-content-70` is the muted text colour.

**`scale`** has one mode and holds the Tailwind steps the app uses, in px at a 16 px root:

| Tailwind | Variable |
|---|---|
| `gap-3`, `p-3`, `size-3`, `w-72`, ... | `spacing/<step>` |
| `max-w-2xl` | `container/2xl` |
| `text-sm` | `text/sm`, with its line height in `text/sm--line-height` |
| `border`, `border-l-4` | `border-width/1`, `border-width/4` |
| `opacity-70` | `opacity/70` |
| `font-sans`, `font-mono` | `font/sans`, `font/mono` (strings) |

**A token or a step enters the file only when the app uses it.** To add one, add it to `app.css` or the markup first, then to the file. There is no table of values here: read them in `app.css` or on the Tokens page, which prints each token with its `oklch` text beside the swatch.

**Text styles** are named `<family>/<size>` with an optional `/<weight>` or `/italic`: `sans/sm`, `sans/sm/semibold`, `mono/xs`, `mono/sm/italic`. Family and size are bound to the `font/*` and `text/*` variables. Two more groups:

- `rendered/*`: the Rendered view's headings and inline code (`rendered/h1`, `rendered/h2`, `rendered/code`).
- `daisy/*`: the sizes daisyUI sets inside its Atoms, at line height 1.5, which are off the type scale (`daisy/sans/2xs/semibold` is the 11 px of `btn-xs`).

A text role is a use of a style, not a style of its own. The Tokens page names the role on the row of its style.

**Icons** are heroicons, the 24 px outline set, drawn smaller (`size-3`, `size-4` and `size-5` are 12, 16 and 20 px), so their stroke is thinner. Each is a component `Icon/<name>` with a `size` variant for each size the app uses it at, and a stroke bound to `color/base-content`. The wrapped-line arrow is a solid 16 px icon filled with `diff/gutter`. The app's code draws an icon with `<.icon name="hero-x-mark" class="size-5" />`.

**Plain values** are the few that sit on no scale and are drawn as they are: the Rendered view's quote at opacity 0.8, button heights of 35, 28 and 21 px (`size/field` times 10, 8 and 6), and the shadows that come from `depth`. A CSS length that sits on a step binds to that step.

## 5. Rules for UI code

Write the class named here. Each rule says why in a clause.

### Colour and theme

- **Take colours from the theme.** In markup use the names (`bg-base-100`, `border-base-300`, `text-primary`); in CSS use `var(--color-base-200)`, `var(--diff-added)`, `var(--search-match)`. No hex, `rgb()` or `oklch()` literal outside the theme and the diff, syntax and Search tokens of `app.css`, so both themes stay in step.
- **Muted text is `text-base-content/70`, on the text only.** Not `opacity-70` or `opacity-60` on an element: opacity also dims what is inside it, such as the Badges of a Thread's header, which keep their full colour. There is one muted colour, so there is one value to change.
- **The one exception** is the detail line (repository or title) of the shown Session's row in the Sidebar. On the other rows it is `text-base-content/70`. On the shown row (`menu-active`) it is `opacity-70`, which dims that row's own `neutral-content` text, because the muted colour does not read on the neutral fill.
- **A radius you write comes from the theme**: `rounded-field` where a button or an input has it (a Code excerpt), `rounded-box` for a Card, `rounded-selector` for a selector control. In CSS use `var(--radius-field)`, not a length written by hand. daisyUI's own components already follow the theme.
- **Code is in the `font-mono` stack**, in markup and in CSS (`.rendered code` included), not a hand-written font list.
- **Buttons are default (`btn`), `btn-primary`, `btn-ghost` or `btn-error`.** "Hand over" and "Take the Turn back" are default. A Confirm's end is `btn-error`. `secondary` and `accent` stay in the theme, but no component uses them.

### Text

- **Sizes are Tailwind's**: `text-xs`, `text-sm`, `text-base`, `text-lg`, `text-xl`, `text-2xl`. The one exception is inline code in markdown, which is 0.875em of the text around it.
- **There are four text roles.** A heading or title is one of them; do not make a fifth.

  | Role | Classes | Where |
  |---|---|---|
  | Section heading | `text-sm font-semibold`, muted | General, Outdated, the shortcut groups, the Publish dialog's headings (no uppercase) |
  | Label | `text-xs font-semibold`, muted | the author label in a Thread, the anchor of a Draft card |
  | Page title | `text-xl font-semibold` | the title of a Session and of the page with no Session open |
  | Dialog title | `text-lg font-semibold` | the Shortcuts dialog and the Publish dialog |

- **An Alert has daisyUI's own text size.** No `text-sm` on it.
- **"Asking the Forge…" and the Verdict labels in the Publish dialog are `text-sm`**, like the rest of the dialog.
- **A Kbd is `kbd kbd-sm` on a `<kbd>`**, everywhere. A Shortcut row is 14 px and 20 px high, with `text-sm` set on the row itself and not inherited from the Reading aids.
- **Markdown in a Comment takes the Rendered view's styles**, at the Comment's text size: paragraphs and other blocks 8 px apart (`space-y-2`), lists with markers and a 24 px indent, links underlined, inline code at 0.875em, `h3` at `text-lg`, a quote with a 4 px rule (`border-l-4`). A code block is a Code excerpt.

### Spacing and layout

- **Gaps and paddings use the steps the file has**: 1, 2, 3, 4, 6 and 8; icons are `size-3`, `size-4` or `size-5`.
- **The file draws a component without a margin.** The place that uses it sets the space around it: the Thread's 4 px above and below, the Update notice's `m-2` and the Flash's corner belong to the Window or the page.
- **A column of Organisms has the same 16 px between each pair** (`space-y-4`). An element that shows nothing takes no gap.
- **An Alert with buttons has its text left and its buttons right** (`flex justify-between`): the Confirm, the reload offer and the Update notice. "Waiting for the agent" is the one soft Alert (`alert-info alert-soft`).
- **Flashes stack in one container** (`toast toast-top toast-end`), a gap apart, so two shown at once do not lie on each other.
- **In the diff**, a hunk header and a note start where the code starts, in both Diff layouts. An empty cell of the side by side layout has a background of its own (`--diff-empty`) and no opacity, so the rule between the halves stays visible.
- **A sent Comment has no row for a badge and links** when there is nothing to put in it. It ends at its text.

### Components

- **One Card**: `rounded-box border border-base-300 bg-base-100 p-3` for the Thread, the Forge's Thread and the Composer; the Composer differs only by `border-primary`. The Draft card uses `bg-base-200` instead of `bg-base-100`, so it stands off the `bg-base-100` Modal box in both themes. A File keeps the border and radius, without padding or fill.
- **One Code excerpt**: `bg-base-200 p-2 text-xs rounded-field`, no margin of its own. It is the code of an Outdated Thread, a suggested change and a Forge Thread's hunk. Inside a `bg-base-200` Draft card, both a suggestion Code excerpt and a fenced markdown code block (`<pre>`) use `bg-base-100` so they contrast with the card.
- **One look for the Thread and the Forge's Thread.** Both cards are `min-w-0 break-words`. The header centres and wraps. The author label is the label role. The excerpt of an Outdated Thread has a margin below only. The Reply opener and Resolve / Reopen are `btn btn-ghost btn-sm`; the send Reply (Reply, Ask) is `btn btn-primary btn-sm`. A Resolved Thread collapses (`<details>`) and its summary is the `badge-success` Badge "Resolved by …". A Draft's body is markdown.
- **"Generated file" and "Large file" in a File header are `badge-outline`.**

## 6. Components

The file holds one design component for each function component, class or piece of markup in the list below. Each table has the level's components, what each is, and its link. A level's render is in [`renders/`](renders/): [tokens](renders/tokens.png), [atoms](renders/atoms.png), [molecules](renders/molecules.png), [organisms](renders/organisms.png), [templates](renders/templates.png) and [window-states](renders/window-states.png). Variants, properties and slots stay in the file.

The **link** of a component is in the file's code connect and in `design/figcraft.connect.json`. It has one of five kinds:

| Kind | When | The link holds |
|---|---|---|
| call | a public function component | the call as the code writes it, every attribute |
| LiveComponent | a LiveComponent | the `<.live_component module={...} id={...} ... />` call |
| private | a `defp` function component | its call inside its module; it can't be called from elsewhere |
| class | an element with a daisyUI or Tailwind class, or a class or attribute selector of `app.css` | the markup to write, with variants and sizes mapped to classes |
| **pointer** | markup that no template draws | a HEEx comment saying where the markup lives |

A pointer is for what the Phoenix code does not draw but configures. Window states have no link: they are Templates with content.

### Atoms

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
### Molecules

Seen on [`renders/molecules.png`](renders/molecules.png).

| Component | What it is | Link |
|---|---|---|
| Button group | A Join of `btn-sm` buttons: the Diff layout and Changes shown choices (one pressed), or Previous and Next Thread. | call `AkshuallyWeb.CoreComponents.button_group/1` for the two choices; Previous and Next Thread are written out in `AkshuallyWeb.SessionLive.ReadingAids.reading_aids/1` with the class `join` (daisyUI) |
| Comment form | A Textarea over two `btn-sm` Buttons: editing a Comment, replying, the Composer, and replying on the Forge. | private `AkshuallyWeb.ThreadComponents.comment_form/1` |
| Code excerpt | Code on `base-200` (`p-2`, `text-xs`, the field radius, no margin of its own), or `base-100` inside a Draft card: an Outdated Thread's code, a suggested change, a Forge Thread's hunk, a Draft card's suggestion. | call `AkshuallyWeb.CoreComponents.code_excerpt/1` |
| Comment | One Comment of a Thread: author label, Badges, body, suggested change, and the Keep, Edit and Discard links of a Draft. | private `AkshuallyWeb.ThreadComponents.comment/1` |
| Markdown body | The markdown of a Comment's body, in the Rendered view's styles at the Comment's text size (used in Threads and Draft cards). | call `AkshuallyWeb.ThreadComponents.markdown_body/1`; its styles are `.markdown` in `backend/assets/css/app.css`, in the rules it shares with `.rendered` |
| Labelled control | A Checkbox or Radio with its label: Viewed on a file, a Verdict in the Publish dialog. | call `AkshuallyWeb.CoreComponents.labelled_control/1` (Viewed, and the Verdicts in `AkshuallyWeb.SessionLive.PublishDialog`) |
| Sidebar row | A Session in the Sidebar: its name, repository or title, and Badges for whose Turn it is or how it ended. | private `AkshuallyWeb.SessionLive.Sidebar.sidebar_row/1` |
| Flash | A message in the Window's corner: an Alert with an icon, the message, an optional title and a close button. | call `AkshuallyWeb.CoreComponents.flash/1` |
| File header | The header of a file in the Changeset: fold button, path, status and Generated or Large file Badges, Rendered or Diff, Comment on file, Viewed. | private `AkshuallyWeb.SessionLive.FileDiff.file_header/1` |
| Draft card | A Draft in the Publish dialog: a `base-200` Card with where the Draft is, its Markdown body and its `base-100` suggestion Code excerpt (with `bg-base-100` markdown `<pre>` blocks). | private `AkshuallyWeb.SessionLive.PublishDialog.draft_card/1` |
| Shortcut row | A Kbd and what it does, in the Shortcuts dialog. | private `AkshuallyWeb.SessionLive.ReadingAids.shortcut_row/1` |
| Diff line | One line of a file in the stacked layout: Gutter, Line buttons and Code text; context, added, removed, hunk header and note. | private `AkshuallyWeb.SessionLive.FileDiff.diff_line/1` |
| Side by side row | One row of a file in the side by side layout: two cells with a rule between them; an empty cell, a wrapped line, a hunk header. | private `AkshuallyWeb.SessionLive.FileDiff.side_by_side_row/1` |
| Rendered block | One block of a markdown file's Rendered view: heading, paragraph, list, code, table or quote, tinted when it holds changed lines. | private `AkshuallyWeb.SessionLive.FileDiff.rendered_block/1`; its styles are `.rendered` in `backend/assets/css/app.css` |
### Organisms

Seen on [`renders/organisms.png`](renders/organisms.png).

| Component | What it is | Link |
|---|---|---|
| Thread | A Thread: header, the excerpt of an Outdated one, its Comments, and the reply form; a Resolved one collapses to a Badge saying who resolved it. | call `AkshuallyWeb.ThreadComponents.thread/1` |
| Forge's Thread | A Thread already on the Forge, with the Thread's look; the human's reply Drafts sit under its Comments. | private `AkshuallyWeb.ThreadComponents.forges_thread/1`, reached through `AkshuallyWeb.ThreadComponents.thread/1` |
| Composer | The form a new Thread's first Comment is written in, on a Card with a primary border. | call `AkshuallyWeb.ThreadComponents.composer/1` |
| General | The section of Threads on the whole Review, with the Composer and the Comment on the Review button. | private `AkshuallyWeb.SessionLive.Show.general/1` |
| Outdated | The section of Threads whose code is gone from the Changeset, each with its excerpt. | private `AkshuallyWeb.SessionLive.Show.outdated/1` |
| File | One file of the Changeset: its File header, any whole-file Threads or Composer, and, unless folded, lines, rows, a Rendered view, or a note that it is binary or waiting to be drawn. | LiveComponent `AkshuallyWeb.SessionLive.FileDiff` |
| Changeset | The changes under review: while they are read, the error when they can't be read, a note when there are none, or the Files. | private `AkshuallyWeb.SessionLive.Show.changeset/1` |
| Diff layout choice | The choice between the stacked and the side by side Diff layout, with "Reading the changes" beside it while the Changeset is read. | private `AkshuallyWeb.SessionLive.Show.diff_layout_choice/1`, which calls the Button group; the words are the Changeset's |
| Sidebar | The Window's list of Sessions, and the button that collapses it. | call `AkshuallyWeb.SessionLive.Sidebar.sidebar/1` |
| Update notice | An Update on offer, being installed, installed, or failed. | call `AkshuallyWeb.UpdateNotice.update_notice/1` |
| Flash group | The Flashes in the Window's top right corner, stacked in one container. | call `AkshuallyWeb.Layouts.flash_group/1` |
| No-Session text | What the Window says with no Session open: how to start a Review. | private `AkshuallyWeb.SessionLive.Index.no_session_text/1` |
| Session header | A Session's title and subtitle, whose Turn it is and its actions, or once ended its Ending badge. | private `AkshuallyWeb.SessionLive.Show.session_header/1` |
| Waiting for the agent | The soft info Alert shown while it is the agent's Turn. | private `AkshuallyWeb.SessionLive.Show.waiting_for_the_agent/1` |
| Confirm | The question before an Approve or a Close that can't be undone, with Cancel and the end itself. | call `AkshuallyWeb.SessionLive.Confirming.confirm/1` |
| Reading aids | The Changeset's totals, Previous and Next Thread, and the Shortcuts button. | call `AkshuallyWeb.SessionLive.ReadingAids.reading_aids/1` |
| Reload bar | The Pull Request's state on its Forge, the reload offer, and the Changes shown choice. | call `AkshuallyWeb.SessionLive.Reloading.reload_bar/1` |
| Search bar | The sticky bar Search opens: the field, the count of matches, Previous, Next and Close. | call `AkshuallyWeb.SessionLive.SearchBar.search_bar/1` |
| Shortcuts dialog | The keyboard shortcuts, in a native dialog inside the Reading aids. | private `AkshuallyWeb.SessionLive.ReadingAids.shortcuts_dialog/1` |
| Publish dialog | The plan for Publishing a Pull Request's review: Drafts that go out and are left out, Threads to resolve or reopen, the Verdict, the summary. | LiveComponent `AkshuallyWeb.SessionLive.PublishDialog` |
### Templates

Seen on [`renders/templates.png`](renders/templates.png).

| Component | What it is | Link |
|---|---|---|
| Window | The Window at 1280 × 800: the Sidebar, the Update notice, a slot for the page, and the Flash group. | call `AkshuallyWeb.Layouts.window/1` (the layout of `live_session :window`; no template calls it) |
| No Session | The Window with no Session open: the centred column (672 px) with the No-Session text. | call `AkshuallyWeb.Layouts.app/1`, rendered by `AkshuallyWeb.SessionLive.Index` |
| Session | The Window with a Session open: the full-width column with the Session's organisms in their order. | call `AkshuallyWeb.Layouts.app/1` with `wide`, rendered by `AkshuallyWeb.SessionLive.Show` |
### Window states

Seen on [`renders/window-states.png`](renders/window-states.png). A Window state is a Template filled with one situation, at 1280 × 800, once in `dark` and once in `light`, named after its screenshot without the number: no Session open (and with the sidebar collapsed); local work on your Turn, with Drafts, on the agent's Turn, and a local co-review; a Pull Request, and a co-review on your Turn and on the agent's; each Ending (approved, abandoned, closed as a co-review, closed as a Pull Request, published); with a Confirm, the Shortcuts dialog, the Publish dialog, a reload offer, a merged Pull Request or Search with matches; the Changeset being read, unreadable, empty, and shown stacked and side by side; and the frame (an Update on offer, an error Flash, a Session with the sidebar collapsed).

## 7. The file

### Conventions

- **One page per level**: Tokens, Atoms, Molecules, Organisms, Templates, Window states.
- **A section for each component** (a few for a group of them), with a note in words saying what it is and what its properties do. Keep the note true when the component changes.
- **Mains in a `dark` frame, instances in a `light` one.** In each section the main components stand in a frame set to the `dark` mode, with one instance of each beside them in a frame set to `light`. Organisms add their reference states under that, in a `dark` and a `light` column.
- **Reference states are named after their screenshots** (`23-thread-agents-draft`). Window states drop the number (`local-your-turn`). A state that no screenshot shows, such as `two-flashes`, is named for what it shows.
- **Variants are `property=value`**, properties are lower case with spaces (`show label`, `reply form`). A nested component's own properties are exposed on the parent, so an instance sets them without opening it.
- **Widths are set by the place that uses a component.** A main has the width of its commonest place; the place that uses it overrides it.
- **The file is drawn at one Window size, 1280 × 800**, the size the Window opens at. A responsive class shows only its value at that width. A page taller than the Window is cut at 800.
- **Dialogs are laid over a Template** in a 1280 × 800 frame named `window`, with the backdrop (`oklch(0 0 0 / 0.4)`, in both themes). They are not part of the Templates.

### The screenshots

[`design/screenshots/`](screenshots/README.md) holds the scripts that take a screenshot of every Window state of the real app, in both themes, from a backend with fixture data. The file was built from these shots and is checked against them: export a state at 2× (the shots are 2560 × 1600) and compare the two images. The images themselves are not on this branch (they are on the branch `reference/window-states`, or `node capture.mjs` takes them again). The README says how, and what a shot cannot show.

### Changing the file

Read [`FIGCRAFT.md`](FIGCRAFT.md) first: some changes to a main lose content elsewhere in the file without saying so.

1. Change the main, and its note. Its instances follow.
2. Compare the file with a copy of it from before the change, kept outside the repo: `figcraft-cli diff before.figcraft design/design.figcraft` counts what each holds, and `figcraft-cli info` gives each page's node count. A page you did not mean to change must have the same count.
3. Render each page that changed, into `design/renders/`: `figcraft-cli render design/design.figcraft --page Atoms --scale 2 --out design/renders/atoms.png`. Tokens, Atoms and Molecules are rendered at `--scale 2`, and Organisms, Templates and Window states at 1, since a side is capped at 16384 px and a larger render is scaled down silently. A page's name is quoted when it has a space: `--page "Window states"`.
4. Change the Components table if a component was added, renamed or removed, and the link if the code it points at changed.

## 8. Where the file can't match the browser

These differences are standing. A single state that differs for its own reason is noted on its page.

- **Fonts.** The app bundles none: `font-sans` and `font-mono` are system stacks. The file uses Liberation Sans (Regular and Bold only, so `font-semibold` draws Bold and `font-medium` draws Regular) and Liberation Mono, which is 0.6em wide as the mono font of the screenshots is: 1ch is 8.4 px at 14 px. The shapes of the glyphs and the `->` ligature differ.
- **Colours are sRGB.** FigCraft stores sRGB, where `app.css` has `oklch`. A colour outside sRGB holds the value the browser draws, read from the screenshots, and the Tokens page says so on its row.
- **Plain values** off the scales, listed under [Tokens](#4-tokens), have no variable.
- **`ch`, `tab-size` and calculated heights.** Variables can't calculate. The diff's gutter is 11ch, 6ch, 4ch or 5ch wide in the CSS, and is a fixed 92.4, 50.4, 33.6 or 42 px in the file, which holds only while the mono font is 0.6em wide. Tabs in the samples are written as spaces.
- **Code is one text layer per token**, at `column × 8.4`, since a variable can't be bound to a range of a text. A wrapped line is one comment line in a single layer.
- **Hover and focus are variants**, forced in the browser to draw them. The focus ring is two shadows whose gap is `base-100`, not transparent.
- **Text widths round up** to whole pixels, so a button can be 1 px wider than in the browser.
- **No scrolling and no native parts.** A scrolling area is a clip, the spinner is static, a textarea has no resize handle, and a checkbox's faint inner shadows are reduced to one.
- **The engine differs.** The shots are Chromium's; the app's window is WebKitGTK, whose scrollbars and form controls can differ.
