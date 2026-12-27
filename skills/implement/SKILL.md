---
name: implement
description: Build layer. Builds an approved plan from /shape (or a bare task arg drafted into one step and gated on human approval) one step at a time, step-builder plus acceptance-reviewer and correctness-reviewer per step. Triggers - "/implement", "/implement <task>", "build the plan", "implement this". Counterparts - /frame, /shape.
---
<!-- shared:skill-rules -->- **Authority:** the human decides at the human gates each skill lists; the driver decides and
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
<!-- /shared -->
<!-- shared:plugin-root -->- **Sherpa root.** `<sherpa root>` is sherpa's install directory: the first of these that is an
  absolute path — `${CLAUDE_PLUGIN_ROOT}` as it reads in this text; the `SHERPA_ROOT` given in your
  prompt or session context; `$SHERPA_PLUGIN_ROOT`; `$CLAUDE_PLUGIN_ROOT`; the installed sherpa
  plugin directory. A call to one of sherpa's scripts with no root resolved, or that script missing
  there: stop and return `SHERPA ROOT UNRESOLVED`. Never run one of sherpa's scripts by a path
  relative to the current directory. The user repo's own scripts are unaffected.
<!-- /shared -->
<!-- shared:unattended -->Args start with `--unattended` → read `${CLAUDE_PLUGIN_ROOT}/protocols/unattended.md` first; it overrides every ask/wait in this skill.
<!-- /shared -->

# /implement — build, with pressure per step

Build to completion. Match the layer to how clear the task is — for a one-obvious-change task,
start here directly. Pressure lives per step (acceptance + correctness); a Validate phase then audits the whole run.

## Operating rules
- **Never push.** The step-builder makes exactly one commit per step; the driver adds none.

## Reviewers

<!-- shared:reviewer-map -->Each reviewer guards one aspect of its stage; the bold words name it.

| Reviewer | Guards | Runs |
|---|---|---|
| `frame-reviewer` | **problem statement** — the right problem, discovery done, open questions named, no solution bound | /frame, every run; /shape, only when there is no frame |
| `structure-reviewer` | **plan structure** — steps trace to the goal, sound order, nothing missing, no overlap; each step has a clear goal tied to the plan goal, does one job, is testable, names a real risk | /shape, every plan |
| `engineering-reviewer` | **plan engineering** — reuse, simplicity, architecture, readability, commit history | /shape, every plan |
| `acceptance-reviewer` | **right thing** — every acceptance criterion and promised output met, nothing beyond the step, docs updated | /implement, every step |
| `correctness-reviewer` | **done right** — correct on normal and edge cases, real tests, no regression, small and simple, fits the architecture, secure when the step touches risky areas | /implement, every step |
| `code-reviewer` | **one lens** — one angle of review (correctness, security, …), whichever it is given | /analyze, one run per lens that applies |
| `analysis-reviewer` | **findings** — confirmed, disproved or unverified | /analyze, once after the lens runs, when there are findings (not on a trivial change) |
<!-- /shared -->

## Steps
1. **Get context.** Plan in context → build its steps. **A persisted plan file path given as the
   arg** — read it back and consume it exactly as an in-context artifact (already approved
   elsewhere, no gate needed here). **No plan, bare `<task>` arg** — this is /implement's own human
   gate: draft ONE step (`Goal` + `Acceptance criteria`, the same shape a `/shape`-produced step
   would have — see `/shape`'s own `## Human gates`), present it, and wait for explicit approval
   before dispatching `step-builder`. If it's large enough to want a plan instead, offer `/shape` in
   one declinable line before drafting. Once approved, proceed exactly as step 2 below. Track one
   step `in_progress` at a time (TaskCreate/TaskUpdate when available, else a plain in-message
   checklist); flip a step done only when it is built (its commit landed, or it is a `NO-COMMIT`
   step). Record the **run base** (`git rev-parse HEAD`) and the first `UNCOMMITTED BEFORE STEP` before any dispatch.
2. **Per step.**
   - Keep a **run ledger**, one row per step: `pre` (HEAD before dispatch), pre-flight result, final
     SHA, review rounds, one verdict column per reviewer (acceptance, correctness), the last
     `ACCEPTANCE`/`PRODUCES` and `DEEP-PASS` lines, the step's verdict, and the `Guardrails:` line
     from the step-builder. After every fold-in re-check, replace the row's final
     SHA with the new one. Record the **full** SHA (`git rev-parse <sha>` on the step-builder's short
     one) after `BUILT` and after each re-check, so it matches `git log --format=%H`. `NO-COMMIT`
     replaces the SHA only when the step's own Change says it commits nothing (edits outside the
     repo, a regen with no diff); any other step without a commit fails the audit.
   - Ask any step-scoped question first, per Operating rules — the step-builder never asks the user.
   - **Pre-flight STALE check.** For each of the step's `consumes` entries: if the entry does not
     start with a `<path>` in anchor form (i.e. it's `none`, or predates this format), print
     `UNANCHORED <entry>` and continue treating it as before (no gate). Otherwise run
     `git cat-file -e HEAD:<path>` to confirm the path exists; when the anchor carries a
     `::literal`, also run `git grep -q -F -e "<literal>" HEAD -- "<path>"` (pass the literal as a
     `-e` argument, never interpolated inside a quoted string, so a literal containing an
     apostrophe or shell metacharacter doesn't break the check or become an injection vector). Any
     miss — path absent, or literal absent when required — makes the anchor stale; see verdict e.
   - Dispatch `step-builder` with the step's `task` + `Goal` + `Interfaces` + `Acceptance criteria`
     + `UNCOMMITTED BEFORE STEP` (`git status --short` run before this step's dispatch) + `configPath`
     when announced. A **mechanical step** — its Change is entirely one of: pure codegen (a
     mechanical transform, no design judgment), docs-only (prose/comments, no behavior change),
     config-only (a config/manifest value, no code-path change), or pure wiring (connecting two
     already-built pieces, no new logic) — dispatches `step-builder` at model haiku; any non-trivial
     logic, even small, makes it normal and dispatches at the default model. When in doubt, normal.
   - On `BUILT`, dispatch `acceptance-reviewer` and `correctness-reviewer` in parallel over the
     step's commit range, for every step alike (mechanical and normal).
     Label each dispatch with its `## Reviewers` row's bold words: `acceptance-reviewer → right thing`,
     `correctness-reviewer → done right`.
     Brief both with the step's `Goal`, `Change` and `Interfaces`, the current step index, the remaining steps' goals (so each can tell
     whether a failure is covered by a later step), and `configPath` when announced.
     `acceptance-reviewer` also gets the step's `Acceptance criteria` and the `acceptance` lens;
     `correctness-reviewer` gets the `correctness`, `architecture` and `minimality` lenses. Inject
     each lens as content, never paths, per the section map in
     `${CLAUDE_PLUGIN_ROOT}/protocols/lenses/README.md` (`## In scope`, `## Out of scope`,
     `## Severity`, `## Deep-pass triggers`, whichever exist). Each dispatch carries its own
     `deep-pass: <lenses that hit>|none` line; the routing below is evaluated before both dispatches.
     `acceptance-reviewer` always returns one `ACCEPTANCE: MET|UNMET` line per acceptance criterion
     and one `PRODUCES: MET|UNMET` line per declared `produces` entry; each reviewer closes with
     `PASS|FIX|BLOCK`.
   - **Deep-pass routing.** On `BUILT`, read the `## Deep-pass triggers` section of
     `${CLAUDE_PLUGIN_ROOT}/protocols/lenses/correctness.md` and `acceptance.md`, plus the "Runs only
     when the diff touches" list in `security.md`, and check them against the step's own range,
     `git diff <pre>..HEAD` (`pre` from the run ledger). One sentence per reviewer:
     - `correctness-reviewer` gets the `correctness` deep pass on non-mechanical steps when its
       triggers hit, and the `security` lens (also a deep pass) on any step when its list hits.
     - `acceptance-reviewer` gets the `acceptance` deep pass on non-mechanical steps when its
       triggers hit.
   - **Skill guardrails** (every step, mechanical ones too — a guardrail is the user's rule, not a risk
     call). On `BUILT`, when `configPath` is announced, run `/invoke <skill> <args>` for each `skill` entry from
     `bash <sherpa root>/scripts/guardrails/list.sh <configPath> step skill`, with the step's range. A skill that
     fails (its report names any failure or blocking finding) joins the fold-in brief as a `Blocking`
     item. The ledger records `GUARDRAIL <name>: pass|fail`.
3. **Verdicts.** The step's verdict is the worse of the two reviewers': `BLOCK > FIX > PASS`.
   a. An `ACCEPTANCE: UNMET` or `PRODUCES: UNMET` line, a `FIX` from either reviewer, or a failed
      skill guardrail → relay all of them to the step-builder in one fold-in brief, deduped by
      `file:line`, each item naming its source; the step-builder folds them into its commit.
      Re-check once: re-dispatch **both** reviewers every time (a fix for one can change code the
      other had passed), and re-run `/invoke` for each skill guardrail that failed, updating its
      ledger `GUARDRAIL` line. Still failing after that → stop: print the Run report Summary, then one framing line naming what it blocks, then
      the finding quoted exactly; offer `/shape` in one declinable line, passing the framing line,
      the quoted finding, and the step's Goal as `REVISIT`.
   b. `BLOCK` from either reviewer → stop the same way: the Run report Summary, one framing line, then the finding quoted exactly; offer `/shape`
      in one declinable line, passing the framing line, the quoted finding, and the step's Goal
      as `REVISIT`.
   c. Every `ACCEPTANCE: MET` + both reviewers `PASS` → next step.
   d. Any reviewer output containing `recommend /shape revisit` → stop, surface the same way (Run report Summary first), offer
      `/shape` in one declinable line, passing the framing line, the quoted finding, and the step's
      Goal as `REVISIT`.
   e. `STALE <anchor>` (a pre-dispatch miss from the pre-flight check above) → stop the same way:
      the Run report Summary, one framing line naming what it blocks, then the finding quoted exactly; no `step-builder`
      dispatch happens for that step; offer `/shape` in one declinable line, passing the framing
      line, the quoted finding, and the step's Goal as `REVISIT`.
4. **Validate.** Once every step is built with no open `BLOCK`, run these in order. Any fail →
   stop: print the Run report Summary, then one framing line, then the quoted output; offer a one-step fix as `/implement <fix>` (its
   own approval gate) in one declinable line.
   1. **Process audit.** Every plan step has a ledger row ending `PASS` with all lines `MET`.
      `git log --reverse --format=%H <base>..HEAD` equals the ledger's final SHAs in order,
      skipping `NO-COMMIT` rows (no missing, extra or reordered commit). `git status --short` equals
      the run's first `UNCOMMITTED BEFORE STEP`. Any `Guardrails: setup error` row fails. Record
      `PROCESS: pass|fail <reason>` and the ledger table for the Run report Details.
   2. **Guardrails**, when `configPath` is announced. Run
      `bash <sherpa root>/scripts/guardrails/run.sh <configPath> end` (exit 1 and exit 2 both fail).
      Then run `/invoke <skill> <args>` for each `skill` entry from
      `bash <sherpa root>/scripts/guardrails/list.sh <configPath> end skill`; a skill fails when its report names any failure or blocking finding. Record
      `GUARDRAIL <name>: pass|fail` per skill and `GUARDRAILS: pass|fail` overall for the Run report
      Details.
   3. **Goal check.** Run the plan's Block 3 "how it's verified" once — execute whatever part of the
      test plan is re-runnable as-is; treat anything that needs a human to observe the end state as
      a manual checklist item. Never fabricate a pass for something you didn't actually check. Then
      also run the plan goal statement's own `done when` check (the goal statement has the shape
      `<Outcome> for <consumers> because <motivation>; done when <verification>` per `/shape`). If
      that check is textually the same command/check as one already run for Block 3, don't run it
      twice — run it once and print a note saying so, e.g. "same check as Block 3, ran once." A
      `done when` check that is manual (per `/shape`'s own "manual only with a stated reason"
      allowance) routes to the same manual-checklist-item handling used above. Record the result as
      `GOAL: <check> → pass|fail` for the Run report Details.
   Bare-task runs do 1 and 2, skip 3 (no plan goal statement to check).

## Done when
Every step built, no open `BLOCK` or `STALE`, and Validate passed: process audit, end
guardrails, and (with a plan) the goal check. Print the Run report; offer `/persist` if wanted.

## Run report
Print one **Run report** at the end and at every stop, **Summary first** (under `--unattended`,
after the `STATUS:` line), then **Details**. The run's printed output is this report plus, at a
stop, its framing line and quoted finding. At a stop the order is: Summary, framing line, quoted
finding, then Details (a stop before Validate has only the ledger).
- **Summary** (about 12 lines, plain words, no sherpa-internal names — no slot names, block
  numbers, anchors, ledger terms or verdict words): the progress line; one line per step — what it
  changed and its short SHA — failed or stopped steps first; what differed from the plan (a
  fold-in, a deviation), else "everything else matched the plan"; what is left to
  check by hand. It only restates Details, never adds to it.
- **Progress line**, one of: `<k> of <N> steps accepted; stopped at step <k+1> (committed, not
  accepted | not started): <its Goal in plain words>.` at a step stop (verdicts a, b, d, e);
  `All <N> steps accepted; stopped at validation: <check>.` at a Validate stop;
  `All <N> steps accepted; validation passed.` at the end.
- **Details**: the ledger table, the `PROCESS`, `GUARDRAIL` and `GOAL` lines Validate recorded,
  and the manual checklist items.
- The stop's finding is quoted exactly.
