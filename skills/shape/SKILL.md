---
name: shape
description: Shape layer. Gathers five lens proposals, drafts one plan, then reviews it two ways (structure, engineering) before the human approves. Frameless-tolerant. Triggers - "/shape", "/shape <problem>", "brainstorm directions".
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

# /shape — the plan

Produce **the plan** for the problem. **Framed:** a frame in context supplies `PROBLEM` as-is;
`/shape` never re-narrows it — reopening it re-does work already critiqued. **Frameless:** run a
quick `codebase-explorer` agent first, then draft an INLINE problem statement from the task + that
codebase-explorer's evidence — the same five-slot sentence `who` cannot `capability` because
`obstacle`; costs `consequence`; done signal is `observable` — applying the no-mechanism check to
the done signal (every noun and verb in it must already appear in who/capability/obstacle, or
be observable before any change). That codebase-explorer's output feeds the inline contract, the
step budget anchoring, the contributors' proposals (step 2), and the `shape-builder` draft (step 3).

## Inputs
- `PROBLEM` — the problem statement to draft the plan from: a frame's, as-is, or the driver's own
  inline one.
- `TARGET_DIR` — absolute path to explore. Default: current working directory.
- `DIRECTION` — optional; the human's own settled solution direction, carried verbatim. Bound only
  from the human's own words marking it settled — ask when unclear, never inferred. Forwarded to
  `shape-builder`; never rewrites a contract slot.
- `REVISIT` — optional; the framing line, the finding quoted exactly, and the stopped step's Goal
  that an `/implement` run emitted when it stopped, carried verbatim. Forwarded to `shape-builder`
  and to `structure-reviewer` as a trap to avoid, never as direction; never rewrites a contract
  slot.

## design questions (for /shape)
When the frame carries `## design questions (for /shape)` (one-line solution-shaped tradeoffs it
left open): for each one, `shape-builder` — while drafting the plan (step 3) — picks a resolution and
records that resolution plus a one-line why in the plan's Block 3, alongside the precedent/
rationale that also lands there. No frame, or a frame that carries none: no-op.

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

## Procedure
1. **Establish `PROBLEM`.**
   1. **Frame in context** — read its contract as-is, and its landscape when it carries one: the
      landscape travels with the discovery summary to contributors and `shape-builder`.
   2. **No frame** — run the quick scout, draft the inline contract. Then dispatch
      `frame-reviewer` (one shot) against the just-drafted contract, the verbatim
      task-initiating request, and `configPath` — the same single-pass critique `/frame` runs
      before presenting, since no `/frame` ran here to supply it. Label the dispatch with its
      `## Reviewers` row's bold words: `frame-reviewer → problem statement`. `OK` → proceed. `GAPS` the
      driver can close itself (e.g. reword a mechanism-leaking word) → fix and re-check once.
      `GAPS` only the human can close (e.g. a genuine missing question) → one framing line
      naming what it blocks, then the finding quoted exactly, and wait.

   **Re-verify `REVISIT`** when bound. Check each `file:line` or `path::literal` the finding cites
   against HEAD — `git cat-file -e HEAD:<path>`, and `git grep -q -F -e "<literal>" HEAD -- "<path>"`
   when a literal is cited (pass the literal as a `-e` argument, never interpolated inside a quoted
   string) — the same shape as `/implement`'s pre-flight STALE check. All cited anchors hold → print
   `REVISIT HOLDS` and carry it. Any miss → print `STALE REVISIT <finding>` in one line and continue
   as an un-revisited run. No checkable anchor at all → print `UNANCHORED REVISIT` and carry it
   marked as an unverified claim.

   Bind `DIRECTION` when the human has one (ask when unclear). Then STATE the step budget —
   anchored on the discovery in hand (frame's, or the frameless quick scout): name what it covers
   and what it leaves out; the human may change it — before drafting begins.
2. **Contributors.** Create `HANDOFF` per `${CLAUDE_PLUGIN_ROOT}/protocols/handoff.md`. When
   `DIRECTION` is bound, say in one line that contributors were skipped and go to step 3.
   Otherwise dispatch five `shape-contributor` agents via Agent, in parallel, one per lens:
   direct, minimality, correctness, robustness, naive. Each gets `PROBLEM` (with its no-gos and rabbit
   holes), the discovery summary (with the frame's landscape when there is one), `HANDOFF`,
   `configPath`, and its lens: its name, the `Owns` line and
   the `## Proposing` section of `${CLAUDE_PLUGIN_ROOT}/protocols/lenses/<lens>.md`, read per the
   section map in `${CLAUDE_PLUGIN_ROOT}/protocols/lenses/README.md` and injected as content, never
   a path. Read each proposal file once, then print a `Directions considered` table before
   dispatching the builder: one row per lens, columns Lens | Idea | Main cost, cells condensed from
   that file's `Idea:` and `Cons:` lines (at most 15 words, adding nothing). A missing, empty or
   unreadable file still gets its row, marked `(not shown)`. A proposal returned inline (handoff
   fallback) fills its row from the inline text and is kept for step 3. Information only, no
   wait: dispatch the builder in the same turn. Skip the table when `DIRECTION` skipped the
   contributors, and under `--unattended`.
3. **Draft.** Dispatch `shape-builder` via Agent with `PROBLEM`, the discovery summary (with the frame's landscape when
   there is one),
   `TARGET_DIR`, the design questions, the step budget (stated in step 1), `DIRECTION` when bound,
   `REVISIT` when carried, the proposals (the paths from the `WROTE` lines, or the inline
   proposals; none when step 2 was skipped), `HANDOFF` and `configPath`. It weighs each
   proposal (the `direct` one included), settles the design questions and writes the plan's Blocks 1–3.
   Read `<HANDOFF>/shape-builder.md` once. A plan returned inline (handoff fallback): report it
   in one line and use it.
4. **Plan.** Keep what is the driver's own. Answer each `OPEN` question the builder returned:
   1. **A frame is in context** — stays `/frame`'s job and is left open, not answered here;
      reopening it here would re-narrow a contract already critiqued.
   2. **Frameless** — no `/frame` exists to hand the question to, so `/shape` answers a problem
      question needed for its own problem statement, when nothing else can answer it.

   Then check the draft against the grammar below, run the silent self-review, and edit the
   in-context plan to close what they find.
   Goal statement —
   `<Outcome> for <consumers> because <motivation>; done when <verification>` — from the draft's
   solution field: Outcome an observable end-state, every noun bound; `for` names ≥2 consumers or a
   stated concrete value; `because` must not restate the Outcome; `done when` names a re-runnable
   check, manual only with a stated reason. Grammar:
   - **Block 1** — the plan goal statement, a before/after table, a step budget note comparing the
     dispatched step budget to the plan's final step count, and the draft's no-gos and rabbit
     holes as an explicit list.
   - **Block 2** — one block per step: **Goal** (a step goal statement, traces to the plan goal);
     **Change** (the concrete delta, this step only); **Interfaces** —
     `consumes: <path[::literal] — what is relied on>; produces: <path[::literal] — what later
     steps rely on>`. Anchor grammar: `<literal>` must occur verbatim in `<path>` at HEAD
     (checkable with `git grep -F`), OR be created by an earlier step's own `produces` entry (not
     yet at HEAD, but will be by the time this step runs). Multi-file work: list one anchor per
     file (`path1::lit1`, `path2::lit2`, ...), or use a path-only anchor (`path` with no
     `::literal`) when no single literal captures it. No file behind the entry at all (a
     convention, a decision, a design constraint): `none — <prose>`. **Acceptance criteria** —
     `done = <X>, confirmed by <re-runnable check>`, manual only with a stated reason; **Risk** —
     the one real risk that would sink this step, or `none — <why>`.
   - **Block 3** — its precedent/rationale (what the draft's solution field cites), plus any
     design-question resolutions the draft made, each written `chose <X> over <Y> — <why>` and
     naming where `<Y>` came from (a lens, the frame, or the builder's own draft), how it's
     verified (end state + test plan), Contributions — one row per proposal (lens,
     took/partly/dropped, why; a dropped row names the frame slot that outweighed it; no
     proposals: no rows), and `Review changes` — one line per plan-review finding the driver
     closed itself (none → "none").
   Silent self-review before presenting: placeholder scan, consistency, scope, earns-its-keep,
   premortem (imagine this plan already failed; name the most likely reason, fold it in),
   interface closure (every `consumes` produced by an earlier step, every `produces` has a
   consumer or a stated reason), risk substance (no boilerplate `none`), and the eight
   engineering-quality lenses (reusability, simplicity, minimality, readability, commit-history
   cleanliness, forward-looking architectural risk, architectural soundness, code style) — done
   independently of `engineering-reviewer`'s later check in step 5.
5. **Adversarial plan review, then plan approval.** Dispatch `structure-reviewer` and `engineering-reviewer`
   via Agent, in parallel, always, once. Label each dispatch with its `## Reviewers` row's bold
   words: `structure-reviewer → plan structure`, `engineering-reviewer → plan engineering`.
   `structure-reviewer` gets the plan goal, the full step list (each Goal, Change, Interfaces,
   Acceptance criteria and Risk), the problem statement, the plan's no-gos/rabbit holes, and
   `configPath`, plus `REVISIT` when carried. `engineering-reviewer` gets the plan goal, the
   full step list, the problem statement, the plan's no-gos/rabbit holes, `REVISIT` when carried,
   and `configPath`, plus the `## Plan review` sections of `minimality.md`, `readability.md` and
   `architecture.md` under `${CLAUDE_PLUGIN_ROOT}/protocols/lenses/` — you read them per the
   section map in `${CLAUDE_PLUGIN_ROOT}/protocols/lenses/README.md` and inject their content,
   never paths. Both `OK` → present. Any `GAPS` → fix what you can, and record each finding closed this way as one line in
   Block 3 `Review changes`; a hole only the
   human can close (human gate 1) → one framing line naming what it blocks, then the finding
   quoted exactly, and wait. Present the plan **Summary first**, then **Details** (Blocks 1–3).
   The **Summary** for a plan carries, in plain words and about 12 lines plus the choice lines:
   one line per step saying what it changes, what the plan deliberately leaves alone, the one
   risk worth the reader's attention, and that approving starts `/implement`. Add a choices part:
   one plain line per resolution, `chose <X> over <Y> — <why>`, source name dropped, at most 5
   (the rest stay in Details). Add up to 2 lines "the review changed: …" restating Block 3
   `Review changes`. No sherpa-internal names in it — no lens names, slot names, block numbers,
   anchors or verdict words. It only restates Details, never adds to it; a
   point you can't say plainly means Details is unclear — fix Details. A finding the human chose to
   leave open at gate 1: its framing line goes in the Summary, the quoted finding under Details.
   Then wait for **explicit** approval (human gate 2) — "approved", "go", "lgtm"; a question or
   critique is not approval. Rejecting here ends the run.

## Human gates
Exactly two points wait on the human; everything else is the driver deciding and showing its
work (see `Authority` above).
1. **Plan-review GAPS only the human can close** (step 5) — a `structure-reviewer`
   or `engineering-reviewer` finding the driver can't fix on its own.
2. **Plan approval** (step 5) — explicit "approved"/"go"/"lgtm"; the plan stays rejectable here.

The step budget (step 1) is stated up front, and the human may change it at any point — but that
is not a third gate; there's no formal wait on it.

## Output
The plan, presented once at plan approval, Summary first, then Details. Nothing in the repo;
persisting it is `/persist`'s job. Delete `HANDOFF` (`rm -rf "$HANDOFF"`) when the run ends,
approved or rejected.

## Done when
An approved plan exists in context, or the human rejected at any human gate before a plan was
approved. Hand off to `/implement`, or offer `/persist`.
</content>
