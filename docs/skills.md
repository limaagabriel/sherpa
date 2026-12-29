# Sherpa skills

For: anyone who uses the skills. Which skill do I call, and how do they work together?

## Choose a skill

| Skill | Does | Start here when |
|---|---|---|
| `/frame <task>` | Scout, bind a problem statement, ask questions as they arise, compose + present a frame, get a cold-eyes critique. | the task is fuzzy or has design calls |
| `/shape <task>` | Five lens contributors each sketch a light proposal, `shape-builder` weighs them into one plan — step budget stated up front — then it gets critiqued two ways (structure, engineering) in parallel, and waits for your one approval. | the problem's framed (or clear enough) |
| `/implement <task>` | Build each step (step-builder + acceptance and correctness reviewers), with pressure per step. | it's one obvious change |
| `/persist` | Write the in-context frame or plan to disk so a later session can resume. | you want to save or resume |
| `/analyze` | Pre-review analysis of a branch's changes or a GitHub PR; opens with a short context briefing, then each lens's findings checked by `analysis-reviewer`, plus a verdict. | you want a pre-PR or pre-merge second opinion |
| `/triage` | Categorize all PR review feedback (makes sense / questionable / push back / needs clarification), flag lessons for AGENTS.md. | you got PR feedback and want to sort it before acting |
| `/restory` | Rewrite the current branch's messy commits into a clean, logical sequence; same end tree, fewer/better commits. | your branch history needs tidying before a PR |
| `/invoke <name\|path> [args]` | Run a pack skill (`skills/<name>/SKILL.md`) or any markdown file as a skill; no args lists the pack skills. | a project pack ships a skill you want to run |

Each skill is a standalone entry point: it uses the upstream artifact if it's in context, else
does the minimum to proceed — never re-running the layer above.

## How it works

`/frame` scouts, binds a problem statement, and asks questions as they arise — after first reading
the wider context the task sits in; `frame-reviewer` attacks the framing. `/shape` has five `shape-contributor` agents (direct, minimality, correctness, robustness, naive) each sketch a light proposal, then `shape-builder` weighs them into one plan, which gets attacked in parallel by
`structure-reviewer` (how the steps relate and each step's own contract) and
`engineering-reviewer` (plan-level engineering quality) — a gap only you can close waits on you
(human gate 1) — before presenting the plan and waiting for **your explicit approval (human
gate 2)**, the one gate every run hits. `/implement` then builds one step at a time:
`step-builder` commits, then `acceptance-reviewer` (did it do the right thing) and
`correctness-reviewer` (is it done right) check it in parallel. A `BLOCK` or a terminal `UNMET`/`FIX` surfaces to you verbatim; everything else continues
automatically. Each reviewer's aspect is in [Reviewers](reading-plans.md#reviewers).

## Components

- **`/frame`** (frame) — scout + bind a problem statement; `frame-reviewer` gives it cold eyes.
- **`/shape`** (shape) — `shape-contributor` agents sketch proposals and `shape-builder` drafts the plan (the contributors are skipped when you state a direction); `structure-reviewer`
  and `engineering-reviewer` critique it in parallel.
- **`/implement`** (build) — runs approved steps; `step-builder` builds and commits each one,
  `acceptance-reviewer` and `correctness-reviewer` check it in parallel.
- **Reviewers** — one aspect each, listed under [Reviewers](reading-plans.md#reviewers).
- **`codebase-explorer`** / **`/persist`** — cross-cutting: codebase discovery (dispatched directly by
  `/frame` and `/shape`, not a standalone skill), and opt-in persistence: nothing lands in the repo unless you call `/persist`.
- **`/analyze`** — Pre-review analysis of a branch's changes or a GitHub PR;
  `code-reviewer` does the independent, isolated look, `analysis-reviewer` checks each finding; the report opens with a short context briefing and ends with a verdict.
- **`/triage`** — categorizes all PR review feedback and flags lessons for AGENTS.md;
  strictly analytical, never edits code or replies on the PR.
- **`/restory`** — rewrites the current branch's commits into a clean, reviewable sequence; pure
  git, never pushes.
- **`/invoke`** — runs a pack skill or any markdown file as a skill; runs with your permissions,
  unsandboxed.
