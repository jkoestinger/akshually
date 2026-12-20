# Coding standards

How code in this repo is written. Most of these rules describe what the code already does, and new code should match it. Tooling enforces some of them (see [Enforced by tooling](#enforced-by-tooling)); reviewers check the rest.

Read [`GLOSSARY.md`](GLOSSARY.md) and the ADRs in [`docs/adr/`](docs/adr/) first: several rules below point at them.

Akshually is a Phoenix LiveView and Ash app in a Tauri shell ([ADR 0005](docs/adr/0005-phoenix-and-ash-in-a-tauri-shell.md)). The Elixir backend in `backend/` is where the product lives. The two crates under `crates/` are the `akshually` binary that starts it (`akshually`) and the Window's shell (`akshually-shell`).

## Product rules

- **Akshually never launches agents.** Agents call the CLI, and the CLI stays agent-agnostic.
- **Use the glossary's terms** in identifiers, docs, error messages and CLI output: Session, Changeset, Round, Thread, Draft, Verdict, Publish, Forge, Pull Request, and so on. Don't use the synonyms it lists under _Avoid_ (MR, PR in prose, diff for a Changeset, …). The exceptions are quoting a Forge's own vocabulary (GitLab's "draft notes", "merge request") and short local variable names (`pr`).
- **Capitalise domain terms** as the glossary does ("the human's Turn", "a Draft"). Use lower case when you mean the ordinary word, such as an OS process or GitHub's pending review.
- **A new domain concept goes into `GLOSSARY.md` first** (see `/domain-modeling`), before code names it.
- **Write prose in British English**: recognise, colour, behaviour. Names that come from other libraries or APIs keep their own spelling (`color`).
- **Error messages are written for the person who reads them.** Start in lower case, end without a full stop, use domain terms, and when the reader can do something about it, say what: ``"no Session for #{url}; run `akshually review --pr #{url}` first"``.
- **Comments explain why, not what.** Write them for a constraint, a Forge or OS quirk, a workaround, or a decision, and point at the ADR or issue when one exists. Don't narrate code that reads plainly.
- **Name magic numbers.** A duration, limit or size becomes a named constant (a module attribute in Elixir, a `const` in Rust) whose comment says why it has that value.
- **Think twice before adding a dependency.** A short, tested function beats a new package. If it isn't obvious why a dependency is there, say so in a comment.

## Elixir and Ash (`backend/`)

### Architecture

- **The `Akshually.Reviewing` domain is the single entry point.** Its code interface is what LiveView and the socket call. Neither touches the repo, `Ecto` or the database, and there is no second path into the state ([ADR 0002](docs/adr/0002-persistent-window-blocking-cli.md), [ADR 0005](docs/adr/0005-phoenix-and-ash-in-a-tauri-shell.md)).
- **State changes only through actions named after the glossary's verbs**: hand over a Round, give a Verdict, Publish, reply, resolve, reopen, keep or discard a Draft, abandon, close. Turn and Ending are constrained attributes that only actions change. Rules about who may do what and when live in the resource (validations, changes, policies), not in the caller.
- **Changeset content is not stored.** It is computed from git or fetched from the Forge and cached in memory.
- **Forge details stay behind the Forge behaviour.** The GitHub and GitLab modules map their Forge's API to Forge-neutral types (`PullRequest`, `Changeset`, `RemoteThread`, `Review`). The domain never sees a GitHub or GitLab shape.
- **Shell out to `git`** rather than linking a git library, so Akshually gives the same answers as the user's git. Pass arguments as a list (`System.cmd/3`), never through a shell string.
- **SQLite has one writer.** The repo runs on a single connection with write transactions on (`Akshually.Repo`, `Akshually.Storage`). Don't open a second repo or pool, and don't work around AshSqlite's gaps (no locks, no `distinct`): report them.
- **The database path and the secrets are decided at runtime**, from the state directory (`Akshually.StateDir`). Never put either in `config/*.exs`, and never read a secret from the environment, with two exceptions, named so that no third one creeps in: the Forge tokens the user's own tools already export (`GITHUB_TOKEN`, `GH_ENTERPRISE_TOKEN`, `GITHUB_ENTERPRISE_TOKEN`, `GITLAB_TOKEN`, read by `Akshually.Forge.Credentials`), and the per-launch Window token (`AKSHUALLY_TOKEN`) that the shell hands to the backend, its own child process, so that only the Window can reach the pages. The state directory also holds the old app's files, which the backend never reads or changes.
- **The backend serves loopback only, over plain HTTP**, in every environment. Don't add `force_ssl`, a public host, `PHX_HOST` or any other server-style deployment config, and never bind beyond loopback. The release also starts no Erlang distribution (`rel/env.sh.eex`): by default it listens on every interface behind a cookie shared by every copy of the release. Stop it with a signal, not `bin/akshually stop`.
- **The pages answer only the Window.** A backend started without the shell's token (`akshually app --headless`) serves no page and no LiveView socket: they answer 401, as they do to a wrong token (`AkshuallyWeb.WindowToken`). The guard is on unless a config opts out with `window_guard: false`, which only `config/test.exs` and `config/dev.exs` do, so a missing token never unguards anything and a release can't run unguarded. Tests of the pages go through `Phoenix.LiveViewTest`; one that fetches a page from a real headless backend asserts the 401.
- **Don't block a process on the network or on `git`.** Slow work runs in a `Task` under a supervisor, and the caller is told when it's done.

### Style

- **`mix format` decides layout**, with the `.formatter.exs` in `backend/`. Don't hand-format against it.
- **Prefer plain functions and data to new abstractions.** Add a behaviour only for a real seam with more than one implementation or one that tests fake (the Forge behaviour, the notifier).
- **Prefer pattern matching and `with` to deep nesting.** Return `{:ok, value}` and `{:error, reason}` for what can fail; use a bang function (`ensure!`) only where failing is a bug or the app cannot start.
- **Alias nested modules at the top** and keep aliases in alphabetical order (`credo --strict` checks both).
- **Group a module's functions by concern and split it** when it holds more than one, as a resource splits its changes and validations into modules of their own.

### Errors

- **Return typed errors from the domain** (Ash errors, or a tagged tuple from a Forge call) and map them to a message at the edge: the Window, or the socket's reply. Don't `raise` for input, environment, disk or network.
- **Raise only for an invariant the code itself guarantees**, or when the app cannot start, and write the message for the reader (see the product rules).
- **Best-effort work logs and carries on.** When a failure must not undo or block what already happened, `Logger.warning` it and leave a comment saying why it doesn't fail.

### Documentation

- **Every module has a `@moduledoc`** saying what it is, in domain terms (`@moduledoc false` only for plumbing nobody calls, such as the application module).
- **Document every public function with `@doc` and a `@spec`.** Say what it does, including edge cases and constraints (blocks on the network, `nil` when HEAD is detached).
- **Name parameters and code in backticks** in docs and comments.

### Tests

ExUnit, through three seams. Everything a test pins is behaviour someone can observe.

- **The domain's code interface.** Call `Akshually.Reviewing` as LiveView and the socket do, against a real throwaway database. This is where the review rules are pinned.
- **LiveView tests.** Mount the Window's LiveViews with `Phoenix.LiveViewTest` and assert on what it shows and what a click or a keystroke does. They stay thin: a rule is pinned at the domain, not here.
- **End-to-end tests.** The real `akshually` binary against a headless backend (`akshually app --headless`): blocking, stdout, exit codes and attaching to the running instance. Cover only what the first two can't. They build the binary and the backend's release themselves, or use `AKSHUALLY_BIN` and `AKSHUALLY_RELEASE` when CI has built them (`Akshually.E2E`). `backend/test/release_smoke.sh` is the same idea one level down: the built release, with no mix, as a process.
- **Test control.** With `AKSHUALLY_TEST_CONTROL` set in the backend's environment, the socket answers two more ops, `test.state` and `test.human`, which stand in for the human: `test.state` reads the Sessions, the files they show and the backend's pid, and `test.human` approves or abandons a Session as the Window's buttons do. It works in a release, on purpose: the end-to-end tests and the packaging smoke test (`packaging/smoke_test.sh`) run the real binary and the built release, where no Window is open, and have no other way to act as the human. That is acceptable because whoever can set it already controls the app's environment, and whoever can send the ops already has the user's private runtime socket, so it gives them nothing they don't have. Don't make it do more than the human's own actions, and don't let it be switched on any other way.

Plus, for the pieces under them, the plain public function that owns the behaviour (`Akshually.StateDir.resolve/2`, `Akshually.InstallSecret.fetch!/1`). Don't test private functions.

- **Name a test after the behaviour it pins**, as a sentence: `"a second start with nothing to migrate succeeds"`.
- **One behaviour per test, laid out as arrange, act, assert**, with each part separated by a blank line.
- **Use real things where they're cheap.** Real throwaway git repositories, real temp directories (`@tag :tmp_dir`), the real database. There is no SQL sandbox: the database is the real one on its single connection, and `Akshually.DataCase` empties it before each test, so tests using it are not async. A socket path must stay short (macOS allows about 104 bytes), so use `Akshually.TestRepo.dir!/0`, not `@tag :tmp_dir`, for a directory that holds one. Fake only the boundaries: the Forge behaviour, the notifier, HTTP. A test never touches the network, real credentials, or the user's own config or state directories (the test env's state directory is a temp directory, see `config/test.exs`).
- **Don't sleep to synchronise.** Wait on a message or a condition with a timeout (`assert_receive`, a polling helper). A short sleep is fine only to prove that something does _not_ happen.
- **A bug fix starts with a failing test** at the seam where the bug shows.

## The UI (`backend/lib/akshually_web`)

The UI follows [`design/DESIGN_SYSTEM.md`](design/DESIGN_SYSTEM.md), which describes the design in `design/design.figcraft`.

- **Read `design/DESIGN_SYSTEM.md` before you write a template or CSS.** It holds the tokens, the rules for colour, text, spacing and components, and the table of every component with the function component or class that draws it.
- **Use the theme's tokens and the components the document lists**, not new one-off markup or a literal colour or size. A new component is placed by the document's three tests, and a new domain term goes into `GLOSSARY.md` first.
- **A change to the UI's looks changes `design/design.figcraft` in the same Pull Request**, with the render of each page that changed and, where it applies, the Components table and the component's link. The document says what counts as a change to looks. The reviewer checks it.

### Function components

A function component is named after its design component in snake_case, so the name in `design/DESIGN_SYSTEM.md`, lower-cased, is the function: the File header is `file_header/1`. It is private in the module that draws it when only that module uses it, and public where it is shared: in `CoreComponents` when it knows nothing of the domain, in `ThreadComponents` when it is part of the conversation.

#### Declarations

- **Every attr and slot is declared with a type, and `required: true` or a `default`.** `Layouts.window/1`, a layout fed by the socket, is the one exception.
- **A component takes domain values whole** (`session`, `thread`, `file`) and derives what it shows itself. There is no attr per field.
- **A domain struct is typed with the struct** (`attr :session, Akshually.Reviewing.Session`), not `:map`.
- **`attr :rest, :global` only on a shared component** whose callers pass differing HTML attributes.
- **`doc:` on an attr only where name and type don't say it.**
- **Declarations sit directly above the component**, before its `@doc`.

#### What a component may read besides its attrs

- **It may call pure functions**: its module's private helpers, and read-only functions of the domain on what it was given (`Reviewing.name/1`, `Viewing.viewed?/2`).
- **It may not receive its caller's whole `assigns`, or pass its own on.** It does not read the database, the Forge, the process or the socket, and it does not compute a value its caller also needs.
- **Events**: an organism or a molecule with one user writes its own event names and data attributes. A shared molecule gets them from its caller, as attrs or through `rest`. A `phx-target` is an attr, `target`.
- **Structure**: a component adds no wrapper element. Hooks and `app.css` read the markup by its structure (a Thread is a direct child of `div.viewer`), so its root is the element the design component is.

#### Documentation

- **Public**: a `@doc` whose first sentence names the design component as `design/DESIGN_SYSTEM.md` writes it and says what it draws, and `@spec name(map()) :: Phoenix.LiveView.Rendered.t()`.
- **Private**: no `@doc` and no `@spec`. A one-line comment only where there is a why to give.
- **The level (atom, molecule, organism) is written nowhere in the code**, only in `design/DESIGN_SYSTEM.md`. A `@moduledoc` lists nothing per component.

## Rust (the shell)

The `akshually` binary is one Rust program: the Tauri shell, the CLI client agents call, and the updater. It holds no review logic; it starts the backend, opens the Window, speaks the line-JSON protocol to the backend's socket and installs Updates.

- **Libraries return typed errors** (`thiserror`), wrapped upward with `#[from]`. The binary uses `anyhow` and adds `.context("can't …")` to every fallible call that the user's environment can break. Error messages follow the product rules.
- **Don't panic on input, environment, disk or network.** `unwrap()` is not allowed in production code. Use `expect("…")` only for an invariant the code guarantees, and write the message as the invariant.
- **The CLI is blocking.** There is no async runtime in the client: HTTP goes through `ureq`. Printed output and exit codes are a contract with agents, so a change to either needs a test.
- **Document public items with `///`** and start every module with a `//!` line. Use the narrowest visibility that works.
- **Declare every dependency once, in `[workspace.dependencies]`.**
- **Test through public interfaces**, in `tests/`, with real temp directories, and don't sleep to synchronise. `install.sh` is tested as a process by `packaging/install_test.sh`, against a `file://` copy of the Releases tree, a throwaway `HOME` and a fake `uname`.

## Commits

- **Start the message with a [gitmoji](https://gitmoji.dev)** that says what kind of change it is, as the emoji itself and not its `:code:`: 🐛 a bug fix, ✨ a feature, ✅ tests, ♻️ a refactor, 📝 documentation, 👷 CI, 🔖 a release. One per commit: a commit that needs two is two commits.
- **Then one sentence that says what changes and why**, with the issue in parentheses at the end: `🐛 Wait for a running disk check instead of starting it again on every tick, so that a check slower than the interval is still heard (#131)`.
- The commits from before this rule have no gitmoji, and stay as they are.

## Enforced by tooling

Tracked git hooks in `.githooks/` run fast checks locally on every commit. `mix setup` in `backend/` activates them by setting `git config core.hooksPath .githooks` (or set it directly from the repo root):

- `.githooks/pre-commit` checks staged files:
  - `.githooks/check_file_tokens.sh` runs on every commit and rejects any staged text file over 5,000 estimated tokens (20,000 bytes at ~4 bytes/token, excluding binary files, lockfiles, and `design/design.figcraft` / `design/figcraft.connect.json`), printing guidance on how to split it.
  - `backend/` changes run `mix precommit`, print its elapsed time, and emit a non-failing warning if it exceeds 4 seconds.
  - Rust changes run `cargo fmt --all --check` (not `cargo clippy`).
  - Shell script changes (`*.sh` and `.githooks/*`) run `shellcheck` on the staged scripts, or print a warning and skip when `shellcheck` is unavailable locally.
  - Unrelated files (such as documentation-only commits) run only the token check.
- `.githooks/commit-msg` requires the subject line to start with an official gitmoji followed by a space and non-empty text (with `(#issue)` optional), bypassing `Merge`, `Revert`, `fixup!`, `squash!`, and `amend!` messages.

CI (`.github/workflows/ci.yml`) runs the full checks below, and any warning fails the build. It runs them on macOS for main, and for a Pull Request only when it has the `ci:macos` label: GitHub's macOS runners are few, and a job that waits too long for one is cancelled. Give the label to a Pull Request that touches what differs between the platforms (the socket, paths, packaging, the shell).

In `backend/`:

- `mix precommit` runs the fast static checks in order (under a 4-second warm budget, no tests):
  - `mix deps.unlock --check-unused`.
  - `mix format --check-formatted`.
  - `mix compile --warnings-as-errors`, including the `:boundary` compiler enforcing architecture boundaries across library modules (`Akshually.Reviewing`, `Akshually.Forge`, `Akshually.PubSub`, `Akshually.Repo`, `Akshually.Storage`, `Akshually.Socket`, `AkshuallyWeb`).
  - `mix ash.codegen --check`, catching forgotten migrations or stale resource snapshots.
  - `mix credo --strict`, with `backend/.credo.exs` enabling `Credo.Check.Readability.Specs` and dev/test-only custom checks for public function `@doc` coverage, forbidding `System.shell`/`:os.cmd`, LiveView `attr`/`slot` declarations and atomic-design naming, and forbidding bare `Process.sleep` in tests.
- `mix check` runs `mix precommit` followed by `mix test --warnings-as-errors` (also run on Linux and macOS in CI).
- A release build (`MIX_ENV=prod mix release`) and `test/release_smoke.sh` against it: starts with no mix, creates and migrates its database, binds loopback only, leaves the old app's files alone, serves no page without the shell's token.

For the Rust code:

- `cargo fmt --all --check`, with `rustfmt.toml` (`max_width = 120`).
- `cargo clippy --workspace --all-targets --locked -- -D warnings`, with the lints in `[workspace.lints]` in `Cargo.toml`: `missing_docs`, no `unsafe`, no `dbg!`, `todo!` or `unimplemented!`, and no `pub` items that can't be reached.
- `clippy::unwrap_used` in the production crates, set at each crate root, so tests can still `unwrap()`.
- `cargo test --workspace --locked` on Linux and macOS.

For the scripts:

- `shellcheck install.sh packaging/install_test.sh packaging/package.sh packaging/payload.sh packaging/smoke_test.sh backend/test/release_smoke.sh .githooks/pre-commit .githooks/check_file_tokens.sh .githooks/commit-msg .githooks/hooks_test.sh`.
- `packaging/install_test.sh` on Linux and macOS, plus its `installs_a_real_build` against the built binary.
- `.githooks/hooks_test.sh` on Linux and macOS.

Run `mix check` in `backend/` and the Rust or script checks that cover what you changed before you push.
