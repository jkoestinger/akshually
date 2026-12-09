# Phoenix LiveView and Ash behind our own Tauri shell

Akshually is rewritten as a Phoenix LiveView app whose review logic is an Ash domain on SQLite, shown in a Tauri window. Ash lets the domain's rules (whose Turn it is, what a Published Review still accepts, which Endings a Source allows) be declared and enforced in one place from the start, and LiveView with daisyUI replaces a Rune UI that was pre-release and that we were not convinced by. This supersedes [ADR 0001](0001-rune-behind-a-thin-ui-shell.md). A spike on #120 showed the stack working on Linux.

The `akshually` command stays one Rust binary. It is the Tauri shell, the CLI client agents call, and the updater. The Elixir backend listens on the same local socket and speaks the same line-JSON protocol, so [ADR 0002](0002-persistent-window-blocking-cli.md) holds and agents see no change. The backend is a plain `mix release`, built on each platform's own runner, embedded in the binary and unpacked on first run under a content hash. Release assets keep their names and shapes (one binary in a `.tar.gz` on Linux, `Akshually.app` in a `.zip` on macOS), so an install of the Rust app updates itself into the rewrite through the updater it already has, and [ADR 0003](0003-self-update-from-the-app.md) holds.

## Considered Options

- **Keep the Rust core and use Phoenix only for the UI**: two backends talking to each other, and the rules stay outside Ash.
- **A native CLI in Elixir**: a packaged BEAM takes about 1.5 s to start, where the Rust binary answers a call in about 80 ms, and agents call it constantly.
- **Burrito to wrap the release**: used in the spike, then archived upstream in November 2026. We already need our own unpack step to keep the Linux asset one file, and the release workflow builds natively on every target, so its cross-compilation buys nothing.
- **`ex_tauri` to generate the shell**: its generated `main.rs` needed hand edits, its token plug fails on WebKitGTK (a `SameSite=Strict` cookie is not sent on the redirect), and the shell is our CLI binary anyway.
- **Tauri's updater plugin**: it needs its own signed manifest, and `akshually update` must work from the CLI with no app running.
- **A JavaScript diff component**: it virtualises well, but Threads, Drafts and Anchors would live half outside LiveView.
- **Plain Elixir on the old JSON files, without Ash**: no data migration at the cutover, but the domain would not be modelled in Ash from the start, which is the point of the rewrite.

## Consequences

- Linux needs the system's `webkit2gtk-4.1`, which the Rune app did not. The updater of the Rust app cannot check for it, so the new binary checks at launch and says what to install.
- Phoenix serves the Window over loopback HTTP, which every program on the machine can reach. A per-launch token guards the pages and is also checked when the LiveView socket connects.
- Sessions open in the Rust app do not carry over. Its state files are left untouched, and the rewrite keeps its database beside them.
- The first Release of the rewrite has no Inbox and no Stacks. A Session can hold several Reviews in the data model, so the Stacks of [ADR 0004](0004-a-session-reviews-a-whole-stack.md) can return without a data migration.
- The rewrite ships as pre-releases (`0.1.0-rc.N`) first, since the update from a real Rust install can only be tested through the real channel.
