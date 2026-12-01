---
name: frame
description: Frame layer. Turns a fuzzy task into the frame — scout, problem statement, open questions, no solution bound. Writes no repo files. Triggers - "/frame <task>", "frame this", "what's the shape of X". Counterparts - /shape, /implement.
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
- **Harness:** under Codex/pi, read Claude-specific tool mentions per
  `${CLAUDE_PLUGIN_ROOT}/protocols/harness/codex.md` / `pi.md`.
- **Pack:** forward `configPath` to every subagent; each resolves it itself via
  `bash scripts/pack/load-layer.sh <configPath> <layer>`. `configPath=none` counts as announced —
  forward it verbatim.
<!-- /shared -->
<!-- shared:unattended -->Args start with `--unattended` → read `${CLAUDE_PLUGIN_ROOT}/protocols/unattended.md` first; it overrides every ask/wait in this skill.
<!-- /shared -->

# /frame — discover, then bind the problem

Produce **the frame** for `<task>`: the right problem, well-framed, with discovery and the open
questions named. Never binds a solution. The frame lives **in context** (printed, not in the repo);
persisting it is the opt-in `/persist` skill — never automatic.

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
1. **Discover.** Dispatch the `codebase-explorer` agent (task, target dir, breadth `quick`/`medium`/`very
   thorough` scaled to surface) before asking the user anything. A `/shape` plan already in
   context counts as bound discovery — its Block 3 precedent citations and its Block 1
   rabbit holes are a known constraint; scout only the surface the plan doesn't cover.
2. **Draft the problem statement** — one sentence, five bound slots:
   > `<who>` cannot `<capability>` because `<obstacle>`; costs `<consequence>`; done signal is
   > `<observable>`.

   | Slot | Rule |
   |---|---|
   | Who | A concrete named party, never "the user". |
   | Capability | Their goal, never the feature that grants it. |
   | Obstacle | The present-tense root cause, not the absence of a fix. |
   | Costs | What breaks if unsolved, not a restatement of the obstacle. |
   | Done signal | What an observer sees flip, never the mechanism producing it. |

   Bind each unbound slot evidence-first from the codebase-explorer. A slot that needs a preference is asked
   right then, one at a time, never assumed.
3. **Compose the frame** — contract, discovery (file:line landmarks, precedent, constraints),
   open questions (problem/scope residue only), design questions (for /shape) (solution-shaped
   residue, one line each).

   **No-mechanism check.** Apply it to the done signal before presenting: every noun and verb in
   it must already appear in who/capability/obstacle, or be observable before any change is made.
   A noun that exists only once a particular solution is built, or a verb naming HOW the change
   happens (self-heals, auto-retries, caches, migrates), is mechanism leakage — rewrite the slot.
   > Fail: "no tracked file references the old skill name" — "old skill name" presumes the rename.
   > Pass: "a frame-layer run produces discovery that still supports more than one direction".

   **Design-question check.** Classify each candidate open question: one about who/capability/obstacle/
   costs/done signal, or the task's boundary, stays an open question. One whose answer picks a
   mechanism, a technology, or an implementation angle becomes one line in **design questions (for
   /shape)** instead — resolving it would bind a solution, `/shape`'s job, not frame's.
   > Problem/scope: "which system is the source of truth for X?" stays an open question.
   > Solution-shaped: "should X be cached or recomputed?" routes to design questions.

   **Ordering check** (open questions only; design questions are exempt and keep their order). List
   open questions by how many contract slots — who, capability, obstacle, costs, done signal —
   change across the question's plausible answers, most first; ties keep discovery order. An open
   question whose every plausible answer leaves all five slots unchanged is dropped — it is not
   scope residue.
   > Fail: "should the error message be capitalized?" — no plausible answer changes any slot; kept in the list anyway.
   > Pass: "which system is the source of truth for X?" (changes obstacle and done signal) listed before "what should the log line say?" (changes none, so dropped instead of trailing).
4. **Premortem (silent).** Imagine this frame already caused a failure; name the most likely
   reason. Fold the answer into discovery, open questions, or design questions — never an inline
   hedge.
5. **Critique.** Dispatch `frame-reviewer` (one shot) with the frame, the verbatim
   task-initiating request, and `configPath`. Label the dispatch with its `## Reviewers` row's
   bold words: `frame-reviewer → problem statement`. Fix what `frame-reviewer` found and you can close
   yourself before the human ever sees the frame, and record each finding closed this way as one
   line in Details `Review changes` (none → "none"). A hole only the human can close stays open —
   don't hide it, carry it into the next step.
6. **Present** the frame once, in sections scaled to complexity. Present it **Summary first**,
   then **Details** (the composed frame). The **Summary** for a frame carries, in plain words and
   about 15 lines plus up to 3 per open question: the problem in one sentence (who is stuck, on
   what, and why), the findings the problem rests on (2-3 plain lines restating items already in
   Details' discovery, no file paths), how we'll know it's solved, and the open questions you need
   answered (not the design questions), each with its *found* line and its options per the
   Questions rule, at most 3 lines each. Add up to 2 lines "the review changed: …" restating
   Details `Review changes`. No sherpa-internal names in it — no slot names, block numbers,
   anchors or verdict words. It only restates Details, never adds to it; a point you can't say
   plainly means Details is unclear — fix Details. An open `GAPS` finding: its framing line goes in the Summary, the quoted finding
   under Details; the framing line names what it blocks in the reader's terms, and the finding is
   quoted exactly. Then ask for confirmation — once, after critique, not per-section during
   composition. Revise on feedback.

## Don't
- Bind an `Outcome` — that's `/shape`'s job, once the plan is drafted.
- Name a mechanism — noun or verb — in any slot, including the done signal.
- Defer a problem question to `/shape`. If it's about the problem, resolve it here.
- Put a solution-shaped question in open questions — route it to design questions instead.

## Done when
The frame is composed, critiqued, and presented (with any open GAPS finding shown alongside it).
Hand off to `/shape` (it reads the frame from
context), or offer `/persist` if the user wants it on disk.
