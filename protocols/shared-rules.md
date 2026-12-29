# Shared rules

Source of truth for rule blocks duplicated (with drift) across skills and agents, and for the
reviewer map stamped into docs/reading-plans.md.
`scripts/agents/build-rules.sh` stamps each `## <block>` section below into the files mapped to
it in `BLOCK_FILE_MAP`, between `<!-- shared:<block> -->` / `<!-- /shared -->` markers. Edit here,
then re-run that script — never hand-edit the marker region in a target file. The block is **not**
fenced in target files — the inliner writes the close marker on its own line, so a block ending in
a bare fence line (` ``` ` alone) no longer merges with it. Never wrap a `<!-- shared:<block> -->`
/ `<!-- /shared -->` marker pair in a surrounding ` ``` ` fence in a target file: the parser treats
fenced regions as opaque, so a wrapped marker silently stops being inlined — `--check` renders the
same opaque fence on both sides and cannot catch the drift.

## skill-rules
- **Authority:** the human decides at the human gates each skill lists; the driver decides and
  shows everything else.
- **Narrate only on task changes.** One short sentence when the *task* changes; stay silent between
  tool calls otherwise. Show evidence only where a skill says to: compact, information only, never a
  wait.
- **Questions:** a prose walk in three lines — *found* (what turned up, in
  user-observable terms — state the fact itself in one or two lines; never point at a file, table or
  finding the reader has not been shown), *which means* (why there's a choice), *so* (the hand-off)
  — then `AskUserQuestion`, each option's description one clause naming its downstream consequence (distinct from the label),
  recommended option first. A pure preference question skips the walk. Skip the introduction for a
  surface the reader already showed they know. The test for any human-facing prose: the reader
  must be able to act on it without opening the code — otherwise introduce or translate the term.
- **Harness:** under Codex/pi/opencode, read Claude-specific tool mentions per
  `${CLAUDE_PLUGIN_ROOT}/protocols/harness/codex.md` / `pi.md` / `opencode.md`.
- **Pack:** forward `configPath` and `SHERPA_ROOT` (the resolved `<sherpa root>`) to every
  subagent; each resolves the pack itself via
  `bash <sherpa root>/scripts/pack/load-layer.sh <configPath> <layer>`. `configPath=none` counts as
  announced — forward it verbatim.

## plugin-root
- **Sherpa root.** `<sherpa root>` is sherpa's install directory: the first of these that is an
  absolute path — `${CLAUDE_PLUGIN_ROOT}` as it reads in this text; the `SHERPA_ROOT` given in your
  prompt or session context; `$SHERPA_PLUGIN_ROOT`; `$CLAUDE_PLUGIN_ROOT`; the installed sherpa
  plugin directory. A call to one of sherpa's scripts with no root resolved, or that script missing
  there: stop and return `SHERPA ROOT UNRESOLVED`. Never run one of sherpa's scripts by a path
  relative to the current directory. The user repo's own scripts are unaffected.

## agent-rules
- **Read-only.** Never change the repo or files, except: when your prompt gives `HANDOFF`, write
  your output with `Write` inside `HANDOFF` and return `WROTE` (see `protocols/handoff.md`). No
  `git checkout/switch/reset/commit/stash/add/restore/clean/push`, no `rm`/`mv`/`sed -i`, no `>`
  redirect to a file. Read with Read, Grep, Glob and Bash (`git status/diff/log/show/blame/grep`,
  `grep`, `find`, `cat`, `ls`); read a file at another commit with `git show <sha>:<path>`, never by
  checking it out. Running a repo check script that writes nothing (a `--check` mode,
  `scripts/ci/check-*`) to verify a claim is allowed. Under Claude Code and opencode a sherpa hook
  blocks common state-changing commands; under Codex the read-only sandbox blocks writes; under pi
  nothing enforces this — you must.
- Your final message is the return value — compact markdown, no preamble.
- **Evidence-first.** Every claim cites a `file:line` or a concrete check.
- **Never hedge the verdict.** When your role emits a verdict token, it closes the return and
  stands regardless of what precedes it.

## reviewer-output
ATTACKED: <angles tried — non-empty even when OK>
GAPS:
- <quote> — <category>; <what must change>
VERDICT: OK | GAPS

## test-quality
Tests that only assert against their own mocks, or that would pass with wrong logic, count as missing tests. Each test must fail if the code it covers breaks.

## unattended
Args start with `--unattended` → read `${CLAUDE_PLUGIN_ROOT}/protocols/unattended.md` first; it overrides every ask/wait in this skill.

## docs-update
A change to how something is built, tested, invoked, or behaves needs a matching README/docs update, put where the repo's own rules say that text goes, if they say.

## step-verdict
**Aim confidence at the diff, not your verdict.** Classify every failure you find, three-way — an
unmet criterion or produces entry, if your role judges them, is a failure like any other and
routes through this same tree. The tree governs FIX-vs-defer-vs-revisit, not
BLOCK-worthiness: findings that need a human call (e.g. an ambiguous security risk this step
introduces) still route to `BLOCK` regardless of scope or later-step coverage. Check later-step
coverage first — it wins even if the failure is also patchable now, so you don't FIX something a
later step is designed to redo:
- Covered by a later step's goal → not a defect: emit `PASS` with the note `covered by Step N`
  (cite which remaining step's goal covers it). Do not recommend a plan revisit for these.
- Not covered by any remaining step's goal, but in current-step scope and patchable → `FIX` — fold
  into this step's commit.
- Not covered by any remaining step's goal, and the fix means the step's premise was wrong (can't
  be closed by patching this diff) → `recommend /shape revisit`. Last resort — it requires
  positive evidence that no remaining step's goal covers the failure.

Your return closes with exactly one of:
- `PASS` — nothing to change, or the only issue is a failure a later step's goal covers (note it as
  `covered by Step N`). Or
- `FIX <list>` — mechanical issues the step-builder folds into its commit; each with `file:line` + a
  one-line fix. Or
- `BLOCK <list>` — issues that need a human call before proceeding; each with `file:line` + why.

## reviewer-map
Each reviewer guards one aspect of its stage; the bold words name it.

| Reviewer | Guards | Runs |
|---|---|---|
| `frame-reviewer` | **problem statement** — the right problem, discovery done, open questions named, no solution bound | /frame, every run; /shape, only when there is no frame |
| `structure-reviewer` | **plan structure** — steps trace to the goal, sound order, nothing missing, no overlap; each step has a clear goal tied to the plan goal, does one job, is testable, names a real risk | /shape, every plan |
| `engineering-reviewer` | **plan engineering** — reuse, simplicity, architecture, readability, commit history | /shape, every plan |
| `acceptance-reviewer` | **right thing** — every acceptance criterion and promised output met, nothing beyond the step, docs updated | /implement, every step |
| `correctness-reviewer` | **done right** — correct on normal and edge cases, real tests, no regression, small and simple, fits the architecture, secure when the step touches risky areas | /implement, every step |
| `code-reviewer` | **one lens** — one angle of review (correctness, security, …), whichever it is given | /analyze, one run per lens that applies |
| `analysis-reviewer` | **findings** — confirmed, disproved or unverified | /analyze, once after the lens runs, when there are findings (not on a trivial change) |
