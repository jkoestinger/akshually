# The backend with fixture data, for the reference screenshots (see README.md beside this file).
#
#     cd backend && MIX_ENV=test mix run --no-start ../design/screenshots/fixtures.exs
#
# It serves the Window on 127.0.0.1:4002 (the test env: fake Forge, throwaway state directory)
# and a control port on 4003 for `capture.mjs`:
#
#     GET /scenario/<name>   empties everything, builds the scenario, answers {"path": ...}
#     GET /act/<name>        something happens in the scenario built last (see Shots.Acts)

# The test env serves no pages (config/test.exs): here it does.
endpoint = Application.fetch_env!(:akshually, AkshuallyWeb.Endpoint)
Application.put_env(:akshually, AkshuallyWeb.Endpoint, Keyword.merge(endpoint, server: true, check_origin: false))
# The page looks at the disk and the Forge this often, so that a change is offered quickly.
Application.put_env(:akshually, :disk_check_ms, 300)
{:ok, _} = Application.ensure_all_started(:akshually)
{:ok, _} = Akshually.Forge.Fake.start_link([])

Code.require_file("fixtures/server.exs", __DIR__)
Code.require_file("fixtures/content.exs", __DIR__)
Code.require_file("fixtures/scenarios.exs", __DIR__)
Code.require_file("fixtures/acts.exs", __DIR__)

Application.put_env(:akshually, :forges, %{github: Shots.Forge, gitlab: Shots.Forge})

{:ok, _} = Shots.State.start_link([])
{:ok, _} = Bandit.start_link(plug: Shots.Control, ip: {127, 0, 0, 1}, port: 4003)
IO.puts("fixtures: the Window on http://127.0.0.1:4002, control on http://127.0.0.1:4003")
Process.sleep(:infinity)
