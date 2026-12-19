## Agent skills

### Issue tracker

Issues are tracked in GitHub Issues for jkoestinger/akshually, managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Uses the five default triage labels (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`). See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.

### Coding standards

Code follows `CODING_STANDARDS.md` at the repo root. Read it before writing code, and read `design/DESIGN_SYSTEM.md` before changing UI templates or CSS. Run the checks in the last section of `CODING_STANDARDS.md` (`mix check` in `backend/`, plus Rust fmt, clippy and tests, and `shellcheck` / `.githooks/hooks_test.sh` where relevant) before you push.
