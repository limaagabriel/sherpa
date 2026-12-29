# sherpa — agent instructions

sherpa is the plugin behind this repo: composable, opt-in skills, authored in Claude
Code's vocabulary but run under **Claude Code, Codex CLI, pi, and opencode**. The user composes
the workflow; sherpa offers the tools.

- **`/frame <task>`** (frame) — scout + bind a problem statement, ask questions as they arise.
- **`/shape <task>`** (shape) — draft the plan from five lens proposals, then critique it two ways before you
  approve it.
- **`/implement <task>`** (build) — build the plan (or the task as one implicit step), one
  reviewed step at a time.
- **Nothing in the repo unless asked** — `/persist` writes the in-context frame or plan into
  the repo (`.sherpa/` by default); there is no automatic run-state. Temp handoff files outside
  the repo are allowed (`protocols/handoff.md`), and the inventory keeps ticket state under
  `~/.config/sherpa/inventory` (a GitHub board: on GitHub) only when you run it.
- **`/analyze <branch or PR>`** — Pre-review analysis of changes; the report opens with a short
  context briefing, then lens findings checked by `analysis-reviewer`, plus a verdict.
- **`/triage <PR>`** — categorizes all PR review feedback and flags lessons for
  AGENTS.md.
- **`/restory`** — rewrites the current branch's commits into a clean, reviewable sequence.
- **`/invoke <name|path> [args]`** — runs a pack skill or any markdown file as a skill; no args
  lists them.
- **`sherpa init` / `sherpa loop <project>`** (inventory) — opt-in ticket board under
  `~/.config/sherpa/inventory/<project>/`; the loop runs each ticket's next stage headless and parks
  it at every gate. Three kinds (`backend.type`): `local`, where the ticket files are the tickets;
  `github-issues`, where GitHub issues are the tickets, the files are copies and a stage label sets
  the stage; and `github-projects`, the same issues, where the column of the issue's card on a GitHub
  project sets the stage. The push and trust rules differ. The agent is told never to push on any of
  them; on the two GitHub kinds the loop itself pushes the ticket's branch and its claim refs, and
  only writers' labels, card moves and comments count. Sherpa never moves a card. `sherpa board` shows
  a board; `sherpa release` frees an issue claimed by a machine that is off. See `docs/board.md`,
  `docs/board-github.md`, `docs/board-github-projects.md`, `docs/board-reference.md` and
  `docs/board-trust.md`.

## Where docs go

`README.md` is the start page: it indexes every user feature, and each feature is explained once, on
a topic page.

| Kind of text | Page |
|---|---|
| What sherpa is, quick install, one index row per user feature | `README.md` |
| Install steps per tool, models on pi and opencode | `docs/install.md` |
| A skill: when to use it, how to call it, what you get | `docs/skills.md` |
| Terms in a frame, plan or build report, the reviewers | `docs/reading-plans.md` |
| Board: what all kinds share, and the local kind | `docs/board.md` |
| Board on GitHub issues | `docs/board-github.md` |
| What a GitHub project board does differently | `docs/board-github-projects.md` |
| Board settings keys, commands, options, exit codes, variables | `docs/board-reference.md` |
| Board safety and trust | `docs/board-trust.md` |
| Project rules: packs, guardrails, pack skills | `packs/README.md` |
| Contributor notes | `AGENTS.md`, `scripts/README.md` (scripts) |
| Per-tool notes: Codex and pi roles, tool equivalents | `.codex/agents/README.md`, `.pi/agents/README.md`, `protocols/harness/` |

| Content | Format |
|---|---|
| A task to do | numbered steps, one action each, with the command in a code block |
| Options, keys, arguments, statuses | a table, one row per item |
| A skill | the fixed entry: **Use it when**, **Call it**, **Arguments**, **You get**, **Example** |
| How parts relate | one small plain-text diagram (readable in a terminal and by an agent; no Mermaid) |
| Safety | bullets, one risk each |
| Any `docs/` page | line 1 is the title, then one `For:` line naming the reader and what the page answers; a contents list when the page is over 100 lines; headings name a task or a thing |

1. A new user feature gets one row in the README index and one home for its detail.
2. Change the existing text; do not add a second telling.
3. Add a page only when no page owns the topic, and link it from the README.

CI checks (`scripts/ci/check-docs.sh`, `check-docs-coverage.sh`): relative links and anchors in
`README.md`, `AGENTS.md`, `packs/README.md` and `docs/*.md`; that the README links every `docs/`
page; that each user skill has its heading in `docs/skills.md`; that each command and `--option` in
the usage lines of `bin/sherpa` has its table row in `docs/board-reference.md`; that each user skill
and command (not `sherpa help`) is named under the README's `## Find a feature`; and that the README
is at most 150 lines. It does not check the formats, the three rules, or
`settings.yaml` keys: add a new key to `docs/board-reference.md` yourself. The limit of 150 leaves
room for new index rows but not for detail, because the README once grew from 123 to 894 lines that
way: at the limit, move text to its page instead of raising it.

## Versioning

Bump the plugin version on every new commit to `main`. CI enforces lockstep across four files,
five fields — `package.json` (`.version`), `.claude-plugin/plugin.json` (`.version`),
`.codex-plugin/plugin.json` (`.version`), and `.claude-plugin/marketplace.json` (both
`.metadata.version` and `.plugins[0].version`) — must all carry the **same** version string. See
`.github/workflows/ci.yml`.

## Running under Codex CLI

Read every Claude-specific tool mention (the Agent tool, `subagent_type`, `AskUserQuestion`,
model names) through the equivalence table in **`protocols/harness/codex.md`** — the intent is
identical, only the mechanism differs.

## Running under pi

Read every Claude-specific tool mention through the equivalence table in
**`protocols/harness/pi.md`**; pi gets a working bridge from `.pi/extensions/sherpa.ts`.

## Running under opencode

Read every Claude-specific tool mention through **`protocols/harness/opencode.md`**. opencode (v2
only) gets the roles, skills, commands and session context from the plugin in
`.opencode/sherpa.js`. It reads `agents/*.md` directly, so there are no opencode twins to build.

## Editing agents

Rule text shared across skills or agents (Authority, Questions, the read-only Bash rule, the
reviewer verdict shape, etc.) lives once in **`protocols/shared-rules.md`**, stamped into each
target file between `<!-- shared:<block> -->` / `<!-- /shared -->` markers. Editing shared rule
content means editing `protocols/shared-rules.md`, then re-running
`bash scripts/agents/build-rules.sh`. The `## Reviewers` table in `docs/reading-plans.md` is
stamped from the `reviewer-map` block in `protocols/shared-rules.md`; edit it there, never in
`docs/reading-plans.md`. Editing
role-specific content — anything outside the marker
regions — means editing the `agents/*.md` file directly, then running
`bash scripts/agents/build-twins.sh`. Run both generators after any `agents/*.md` edit, since
either kind of change can land there: `bash scripts/agents/build-rules.sh` first (in case a
marker moved or content drifted), then `bash scripts/agents/build-twins.sh` to refresh the
`.codex/agents`/`.pi/agents` twins, and commit the regenerated twins alongside it.
