# Elixir and Ash testing standards

Part of [`CODING_STANDARDS.md`](../CODING_STANDARDS.md). How ExUnit tests in `backend/` are structured and what seams they exercise.

## Seams

ExUnit, through three seams. Everything a test pins is behaviour someone can observe.

- **The domain's code interface.** Call `Akshually.Reviewing` as LiveView and the socket do, against a real throwaway database. This is where the review rules are pinned.
- **LiveView tests.** Mount the Window's LiveViews with `Phoenix.LiveViewTest` and assert on what it shows and what a click or a keystroke does. They stay thin: a rule is pinned at the domain, not here.
- **End-to-end tests.** The real `akshually` binary against a headless backend (`akshually app --headless`): blocking, stdout, exit codes and attaching to the running instance. Cover only what the first two can't. They build the binary and the backend's release themselves, or use `AKSHUALLY_BIN` and `AKSHUALLY_RELEASE` when CI has built them (`Akshually.E2E`). `backend/test/release_smoke.sh` is the same idea one level down: the built release, with no mix, as a process.
- **Test control.** With `AKSHUALLY_TEST_CONTROL` set in the backend's environment, the socket answers two more ops, `test.state` and `test.human`, which stand in for the human: `test.state` reads the Sessions, the files they show and the backend's pid, and `test.human` approves or abandons a Session as the Window's buttons do. It works in a release, on purpose: the end-to-end tests and the packaging smoke test (`packaging/smoke_test.sh`) run the real binary and the built release, where no Window is open, and have no other way to act as the human. That is acceptable because whoever can set it already controls the app's environment, and whoever can send the ops already has the user's private runtime socket, so it gives them nothing they don't have. Don't make it do more than the human's own actions, and don't let it be switched on any other way.

Plus, for the pieces under them, the plain public function that owns the behaviour (`Akshually.StateDir.resolve/2`, `Akshually.InstallSecret.fetch!/1`). Don't test private functions.

## Conventions

- **Name a test after the behaviour it pins**, as a sentence: `"a second start with nothing to migrate succeeds"`.
- **One behaviour per test, laid out as arrange, act, assert**, with each part separated by a blank line.
- **Use real things where they're cheap.** Real throwaway git repositories, real temp directories (`@tag :tmp_dir`), the real database. There is no SQL sandbox: the database is the real one on its single connection, and `Akshually.DataCase` empties it before each test, so tests using it are not async. A socket path must stay short (macOS allows about 104 bytes), so use `Akshually.TestRepo.dir!/0`, not `@tag :tmp_dir`, for a directory that holds one. Fake only the boundaries: the Forge behaviour, the notifier, HTTP. A test never touches the network, real credentials, or the user's own config or state directories (the test env's state directory is a temp directory, see `config/test.exs`).
- **Don't sleep to synchronise.** Wait on a message or a condition with a timeout (`assert_receive`, a polling helper). A short sleep is fine only to prove that something does _not_ happen.
- **A bug fix starts with a failing test** at the seam where the bug shows.

## Mutation testing

`mix muex` is available on demand in `backend/` when writing or hardening tests to spot untested branches or edge cases. It is not part of `mix precommit`, `mix check`, or CI.

- **Scope runs with `--files` and `--test-paths`.** Because tests exercise public seams, static dependency analysis misses most internal modules and would otherwise fall back to running the full suite.
- **Relax the optimiser on small pattern-matched modules.** Pass `--no-optimize` or `--optimize-level conservative`; the default `balanced` optimiser can prune every mutant.
- **Check a whole branch** with `mix muex --since main --preset ash --deadline-minutes 3 --timeout 60000`.
- **Pin gaps at the public seams.** When a surviving mutant exposes a missing behaviour, add a test at the seam that owns it — don't add unit tests for internal modules just to kill a mutant.
