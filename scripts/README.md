# scripts

Small bash scripts that keep sherpa's packs, agents and CI working, plus the tests of its harness
adapters.

## Layout

`scripts/<group>/<verb>[-<noun>].sh` — the folder is the noun, the file name is the action.

- `pack/` — project and layer context for sessions and subagents
- `agents/` — generated agent files
- `ci/` — repo checks run by CI
- `harness/` — tests of the harness adapters (such as `.pi/extensions/sherpa.ts`); JavaScript,
  because the adapters are: `node --test scripts/harness/test-*.mjs` (Node 24)
- `hooks/` — Claude Code hook entry points (`guard-bash.sh` keeps read-only agents from changing state; `guard-write.sh` keeps their writes inside the handoff dir)
- `inventory/` — inventory boards: tickets that wait, run or are queued per pack (`build-board.sh` writes `board.md`, `run.sh` runs one loop pass)
- `inventory/backends/<type>/` — where a board keeps its tickets, one folder per `backend.type`
  (`local`, `github-issues`, `github-projects`), picked by `inventory/backend.sh`. Its files are
  parts of one backend, so they need not follow the verb list. `github-projects/` loads the
  `github-issues` backend, which holds the code of both, and adds the GitHub project setup that only
  its boards use. `github-issues/read-project.sh` reads a GitHub project. `github-issues/fake-gh.sh`
  stands in for `gh` in tests. `github-issues/check-live.sh <owner/repo>` and
  `github-projects/check-live-project.sh <owner/repo>` write to real GitHub, so run them by hand,
  never in CI. The second one also needs `gh` with the `project` permission, and a person to drag a
  card in the browser
- `lib/` — sourced helpers with noun names; they define functions and are never run directly

`bin/` (outside `scripts/`) holds the user-facing `sherpa` CLI under the same rules.

A test sits beside its script as `test-<script name>.sh`. An adapter lives outside `scripts/`, so
its test is `harness/test-<harness>.mjs`.

## Verbs

Only these nine:

- `find` — print one path
- `ensure` — create one thing if missing, print its path
- `load` — print context for an agent
- `list` — print entries
- `run` — execute and report pass/fail
- `build` — write generated files (`--check` only compares)
- `check` — verify the repo, write nothing
- `guard` — refuse a tool call
- `test` — test a script

## Rules

- One job per script.
- Start with a header: `# Usage:`, input, output, exit codes.
- At most 80 lines.
- Use `set -euo pipefail`, except hook entry points whose contract is "never fail" (their header says so).
