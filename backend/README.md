# Akshually backend

The Phoenix LiveView and Ash backend of Akshually ([ADR 0005](../docs/adr/0005-phoenix-and-ash-in-a-tauri-shell.md)). It serves the Window and the `akshually` CLI's socket. Read [`CODING_STANDARDS.md`](../CODING_STANDARDS.md) first.

Versions are pinned in `.tool-versions` (Erlang and Elixir; `mise install` or `asdf install`).

```sh
mix setup            # deps, assets, and tracked git hooks
mix test             # tests
mix precommit        # fast static checks: unused deps, format, warnings as errors, boundary, ash.codegen --check, credo --strict
mix check            # mix precommit plus tests: what CI runs
mix phx.server       # dev server on 127.0.0.1:4000 (AKSHUALLY_PORT changes the port)
```

State lives in the state directory (`AKSHUALLY_STATE_DIR`, else the platform's, see `Akshually.StateDir`). Dev and test use their own directories under `tmp/` and the system temp directory.

Release, as CI builds and smoke-tests it:

```sh
MIX_ENV=prod mix assets.deploy && MIX_ENV=prod mix release
test/release_smoke.sh
```
