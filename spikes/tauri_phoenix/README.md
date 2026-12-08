# Spike: Phoenix LiveView in a Tauri window

A test of the "Tauri + Burrito" option from
[akshually#120](https://github.com/jkoestinger/akshually/issues/120). It is a throwaway: one
LiveView page in a Tauri window, with no Ash and no database.

The app is a stock `mix phx.new` project (no Ecto) wired up with
[`ex_tauri`](https://hexdocs.pm/ex_tauri) 0.7.3, which generates the Tauri shell in `src-tauri/`
and runs the Phoenix app as its sidecar.

## Run it

Needs Elixir, Rust, and the [Tauri system libraries](https://v2.tauri.app/start/prerequisites/)
(`webkit2gtk-4.1` on Linux). A packaged build also needs Zig 0.16.0, which `mise.toml` pins.

```sh
mix setup
mix ex_tauri.install          # builds the Tauri CLI into _build/_tauri (about 2 minutes, once)
mix ex_tauri.dev              # window around `mix phx.server`, with live reload
```

A packaged build:

```sh
MIX_ENV=prod mix compile && MIX_ENV=prod mix assets.deploy
mise exec -- mix ex_tauri.build --bundles deb,appimage --ci
./src-tauri/target/release/tauri_phoenix
```

## What was tested

On Arch Linux (Hyprland, WebKitGTK 2.54), Elixir 1.20.2, OTP 29.0.3, Tauri 2.13, on 2026-12-08.

| Check | Result |
| --- | --- |
| LiveView page renders in the Tauri window (dev) | Works |
| Server pushes reach the window over the websocket (the clock) | Works |
| Closing the window stops the backend and frees the port | Works, in dev and packaged |
| Burrito wraps the release into one binary, with OTP 29 | Works |
| Packaged app starts the sidecar on a free port, on loopback | Works |
| `.deb` bundle | Builds, 23 MiB. Not installed |
| AppImage bundle | Builds, 121 MiB. Not run |
| The native menu bar is hidden on Linux | Works |
| `tauri_phoenix --update <value>` changes the value in the open window | Works: the second call returned in about 80 ms and opened no window |
| `--update <value>` on the launch that starts the app | Works |
| Only the window reaches the pages: a request without the launch token gets 401 | Works, in dev and packaged, with the spike's own plug |
| Clicking the counter and the notification button in the window | Not tested: nothing clicked the window. The counter is covered by `mix test` |
| macOS, Windows, auto-update, code signing | Not tested |

Sizes: the Burrito sidecar is 18 MiB and the Tauri shell binary 23 MiB. On first launch Burrito
unpacks 69 MiB to `~/.local/share/.burrito/`. The packaged app showed its page about 1.5 s after
launch, on a first launch that included that unpacking.

## What got in the way

- **`ExTauri.Token.Plug` answers 401 on Linux.** The plug is ex_tauri's guard that lets only the
  Tauri window reach the backend: it trades a per-launch token for a cookie and redirects. Its
  cookie is `SameSite=Strict`, and WebKitGTK does not send such a cookie on that redirect.
  Confirmed by changing nothing but the attribute: with `Strict` the redirected request
  arrived without the cookie, with `Lax` it arrived with it. The spike uses its own plug,
  `TauriPhoenixWeb.Plugs.WindowToken`, which sets `Lax`.
- **The guard does not cover the socket handshake or static files.** Phoenix serves both
  before the endpoint's plugs: a websocket handshake without the cookie got `101`, and
  `/assets/js/app.js` got `200`. Whether an outsider can do anything with that socket was not
  tested.
- **Killing the shell orphans the dev backend.** After `kill -TERM` on the Tauri process, the
  `mix phx.server` sidecar kept running and kept port 4000. Closing the window normally does not
  have this problem. Not tried against the packaged app.
- **The Zig version in Burrito's README is wrong.** It says 0.15.2; Burrito 1.6.0 refuses anything
  but 0.16.0.
- **ex_tauri says it needs OTP 27.** It warns on every start under OTP 29, but everything here
  worked: Burrito downloaded a prebuilt OTP 29.0.3 runtime.
- **`mix ex_tauri.install` stops if `:host` is not configured**, although its docs say it sets
  defaults. Add the `config :ex_tauri` block to `config/config.exs` first.
- **`mix assets.deploy` fails on a fresh checkout** until `MIX_ENV=prod mix compile` has run,
  because the colocated-hooks CSS is generated at compile time. `mix ex_tauri.build` does not
  build assets itself.
- **The generated `prod` config suits a server, not a desktop app.** It bound all interfaces and
  assumed HTTPS on port 443. `config/runtime.exs` and `config/prod.exs` here bind loopback and
  serve plain HTTP on the port the shell picks.
- **Burrito keeps running the old release after a rebuild.** It unpacks to a directory named
  after the release version, and reuses it. After rebuilding without changing `version` in
  `mix.exs`, the app showed the previous build until
  `~/.local/share/.burrito/tauri_phoenix_desktop_erts-*` was deleted.
- **The two changes to `src-tauri/src/main.rs` are hand edits to a file ex_tauri generates.**
  They are marked `Spike`. Whether `mix ex_tauri.install` overwrites them was not tried.
- **The Tauri crate sits inside the akshually Cargo workspace directory**, so
  `src-tauri/Cargo.toml` declares its own empty `[workspace]`.

## Updating the live value

```sh
./src-tauri/target/release/tauri_phoenix --update "some value"
```

With the app running, the second process hands its arguments to the first and exits
(`tauri-plugin-single-instance`). The shell sends the value to the backend as an `"update"`
event on ex_tauri's channel, `TauriPhoenix.LiveValue` receives it and broadcasts it, and the
page updates. With no app running, the same command starts it with that value.

In dev the executable is `src-tauri/target/debug/tauri_phoenix`.

## Where things are

- `lib/tauri_phoenix_web/live/spike_live.ex`: the page.
- `lib/tauri_phoenix/live_value.ex`: the value `--update` sets.
- `lib/tauri_phoenix_web/plugs/window_token.ex`: the guard that lets only the window in.
- `src-tauri/`: the Tauri shell, generated by ex_tauri. `src/main.rs` is about 1300 lines of
  sidecar lifecycle: port choice, heartbeat, restart and shutdown.
- `mix.exs`: the `tauri_phoenix_desktop` release and its Burrito target.
- `config/config.exs`: the `config :ex_tauri` block.
