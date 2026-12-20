# Design system

How the Window looks, and how that is kept true. This document is for whoever writes UI code in `backend/lib/akshually_web` (a human or an agent, who may never open FigCraft) and for whoever changes `design/design.figcraft`. The first reader needs this document and [`COMPONENTS.md`](COMPONENTS.md). The second needs [`DESIGN_FILE.md`](DESIGN_FILE.md) and [`FIGCRAFT.md`](FIGCRAFT.md) too.

## 1. What this is

- **`design/design.figcraft`** is the design: every component of the UI, in the `dark` and the `light` theme, built as an atomic design system. It is a [FigCraft](FIGCRAFT.md) file. [`design/renders/`](renders/) holds one image of each of its pages, so the design can be read without FigCraft.
- **`backend/assets/css/app.css`** is the source of values: the colours, radii, sizes and fonts. The file holds the same values as variables and does not replace them.
- **The file is the source of looks**: what each component looks like, in which variants and states. It states the design as it should be. Where the app's code differs, the code is behind. This document lists no differences.
- **`design/figcraft.connect.json`** links each component of the file to the code that draws it (see [Components](#6-components)).
- **The capture scripts** in [`design/screenshots/`](screenshots/README.md) take the app's own screenshots, which the file was built from and is checked against.

### The same-Pull-Request rule

A change to the UI's looks changes `design/design.figcraft` in the same Pull Request. The Pull Request also carries:

- the render of each page that changed, in `design/renders/` (how: [Changing the file](DESIGN_FILE.md#changing-the-file));
- the Components tables in [`COMPONENTS.md`](COMPONENTS.md), if a component was added, renamed or removed;
- the component's link in `design/figcraft.connect.json`, and in the file, if a function component that has one was renamed, moved or given other attributes, or a class it links to changed. Links are written as [`FIGCRAFT_CODE_CONNECT.md`](FIGCRAFT_CODE_CONNECT.md#writing-the-links) says; `connect publish` is not safe on this file.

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
- **Markup that no template draws is a component anyway**, named after its glossary term, with a pointer for its link. The Loading bar (drawn by the topbar library) and the Mermaid diagram (drawn by the `MermaidDiagrams` hook) are the two.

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

The file holds one design component for each function component, class or piece of markup in [`COMPONENTS.md`](COMPONENTS.md). A level's render is in [`renders/`](renders/): [tokens](renders/tokens.png), [atoms](renders/atoms.png), [molecules](renders/molecules.png), [organisms](renders/organisms.png), [templates](renders/templates.png) and [window-states](renders/window-states.png). Variants, properties and slots stay in the file.

The **link** of a component is in the file's code connect and in `design/figcraft.connect.json`. It has one of five kinds:

| Kind | When | The link holds |
|---|---|---|
| call | a public function component | the call as the code writes it, every attribute |
| LiveComponent | a LiveComponent | the `<.live_component module={...} id={...} ... />` call |
| private | a `defp` function component | its call inside its module; it can't be called from elsewhere |
| class | an element with a daisyUI or Tailwind class, or a class or attribute selector of `app.css` | the markup to write, with variants and sizes mapped to classes |
| **pointer** | markup that no template draws | a HEEx comment saying where the markup lives |

A pointer is for what the Phoenix code does not draw but configures. Window states have no link: they are Templates with content.

See [`COMPONENTS.md`](COMPONENTS.md) for the full component tables:

- [Atoms](COMPONENTS.md#atoms)
- [Molecules](COMPONENTS.md#molecules)
- [Organisms](COMPONENTS.md#organisms)
- [Templates](COMPONENTS.md#templates)
- [Window states](COMPONENTS.md#window-states)

## 7. The file and browser differences

Conventions for editing `design/design.figcraft`, checking it against the reference screenshots, and the standing differences between the file and the browser live in [`DESIGN_FILE.md`](DESIGN_FILE.md). Working notes on FigCraft itself live in [`FIGCRAFT.md`](FIGCRAFT.md).
