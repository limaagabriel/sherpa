# Sherpa

Sherpa is a [Claude Code](https://docs.claude.com/en/docs/claude-code/overview) plugin made of skills.
You call them one at a time.

The three main skills work in order:

- `/frame` understands the problem and states it clearly.
- `/shape` writes a step-by-step plan and gets it reviewed.
- `/implement` builds the plan, one reviewed step at a time.

Other skills: `/persist`, `/analyze`, `/triage`, `/restory`, and `/invoke`.

Sherpa also bundles helper agents: codebase-explorer, shape-contributor, shape-builder, step-builder, code-reviewer, analysis-reviewer, engineering-reviewer, and the reviewers listed under [Reviewers](#reviewers).

Sherpa offers the tools. You decide the workflow. It is opt-in: nothing runs until you call a skill.
It keeps nothing in the repo unless you call `/persist`. The optional inventory, a ticket board
that no skill writes to, keeps its state outside the repo; a GitHub board keeps it on GitHub, as
issues, claim refs and ticket branches (see
[Ticket board](#ticket-board-optional)). Your project's rules go in an optional YAML file called a
"pack", so the core stays general and knows nothing about your repo.

## Install

Requires `jq` and `yq` (v4+) on `PATH`. `jq` serves the SessionStart pack resolver (without it the
hook stays silent) and the read-only Bash and Write guards (without it, sherpa's read-only agents
cannot run Bash or write handoff files); without `yq` the resolver still loads but skips project packs.

Sherpa is a Claude Code plugin. From inside Claude Code:

```
/plugin marketplace add limaagabriel/sherpa
/plugin install sherpa@sherpa
```

Or point at a local clone:

```
git clone https://github.com/limaagabriel/sherpa.git
/plugin marketplace add /path/to/sherpa
/plugin install sherpa@sherpa
```

Then open `/hooks`, review and **trust** sherpa's two hooks: `SessionStart` (it detects your
project pack) and `PreToolUse` (it blocks state-changing Bash, and any Write or Edit outside the per-run handoff
dir, in the read-only agents), and start a new thread. Verify with `/frame` — if the skill shows up, you're set.

### opencode

opencode v2 only. From a shell:

```sh
opencode plugin add github:limaagabriel/sherpa
```

This adds sherpa to your global opencode config. The commands start with `sherpa-`: `/sherpa-frame`,
`/sherpa-shape`, `/sherpa-implement` and so on, so read `/frame` in this README as `/sherpa-frame`.

Known gaps:

- No unattended runs, so the [inventory](#ticket-board-optional) ticket loop cannot run on opencode.
- Waiting for the reviewers to report is an instruction to the model. The plugin does not enforce it.
- The shell guard for read-only agents is a list of patterns, not a sandbox (same as Claude Code).

### Models on pi and opencode

Under pi and opencode, sherpa sets no model and no thinking level for its roles, so it never asks for
a model your provider does not offer. A role runs on your current session's model unless you override
it:

- opencode: `agents.sherpa-<role>.model` in your opencode config, such as `agents.sherpa-code-reviewer.model`.
- pi: `subagents.agentOverrides["sherpa.<role>"].model`, or `subagents.defaultModel` for all subagents.
  For deeper reviews, set `subagents.defaultThinking` or a per-role `thinking`; a `:level` suffix on a
  configured model wins over both. The full order is in
  [.pi/agents/README.md](.pi/agents/README.md#model-and-thinking-level).

## Usage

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

```
/frame add rate limiting to the public API   # fuzzy → frame it first
   → scouts, asks a few questions, presents a frame
/shape                                       # five contributors, one drafted plan
   → critiques it two ways, then presents the plan, waits for your approval
/implement                                   # build them, reviewed per step
```

…or just `/implement bump the copyright year` for a one-liner.

## How it works

`/frame` scouts, binds a problem statement, and asks questions as they arise — after first reading
the wider context the task sits in; `frame-reviewer` attacks the framing. `/shape` has five `shape-contributor` agents (direct, minimality, correctness, robustness, naive) each sketch a light proposal, then `shape-builder` weighs them into one plan, which gets attacked in parallel by
`structure-reviewer` (how the steps relate and each step's own contract) and
`engineering-reviewer` (plan-level engineering quality) — a gap only you can close waits on you
(human gate 1) — before presenting the plan and waiting for **your explicit approval (human
gate 2)**, the one gate every run hits. `/implement` then builds one step at a time:
`step-builder` commits, then `acceptance-reviewer` (did it do the right thing) and
`correctness-reviewer` (is it done right) check it in parallel. A `BLOCK` or a terminal `UNMET`/`FIX` surfaces to you verbatim; everything else continues
automatically. Each reviewer's aspect is in [Reviewers](#reviewers).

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

## Reading a frame and a plan

A printed frame or plan still uses a few sherpa terms. Here is what each one means.

**Summary and Details.** A frame and a plan both open with a plain **Summary**: about 15 lines plus up to 3 per open question for a frame, about 12 lines plus choice lines for a plan.
The full record follows under **Details**. The Summary only restates the Details in simple words.

**Landscape.** Before it narrows to your task, `/frame` reads the wider context the task serves: the
linked goal and design material, or what the code area is for when there are no links. It then
writes three short answers: why the problem exists, why the goal is this one, and what the feature
looks like today. A link it cannot open is listed as `not fetched: <link>`, never guessed at. If the
higher goal and the task's goal clash, the problem stays task-sized and the clash is the first open
question.

**Directions considered.** Before it drafts a plan, `/shape` prints one row per lens: the idea and
its main cost, in a few words. It is for information. Nothing waits on you. It is skipped in
unattended runs and when you gave a direction.

**Choices.** Each design choice in a plan reads `chose X over Y — why`. The plan Summary lists up
to five, and the Details list them all. When the plan review changed something, the Summary says
so in up to two lines.

**Run report.** `/implement` prints one report at the end and at every stop, the **Summary** first:
a progress line (how many steps are accepted and where it stopped), one line per step with its
short commit id, what differed from the plan, and what is left to check by hand. The **Details**
follow: the ledger table, the validation results and the manual checklist items. At a stop the order is Summary, framing line, exact finding, then Details.

**The problem statement** (in a frame). One sentence with five parts:

| Part | Plain meaning |
|---|---|
| who | A named party, never just "the user". |
| can't do what | The goal they cannot reach. |
| why (the obstacle) | The cause that exists now. |
| what it costs | What breaks if nobody fixes it. |
| how we'll know (the done signal) | What an observer sees change when it is solved. |

**Open questions and design questions.** Open questions are about the problem or its scope. You
answer them in `/frame`. Design questions are choices about the solution. `/frame` leaves them for
`/shape`, which picks an answer and records why in Block 3.

**The goal statement** (in a plan). `<Outcome> for <consumers> because <motivation>; done when
<verification>`. The outcome is the end state you can observe. The motivation says why it matters.
The verification is a check you can run again.

**The three plan blocks.**
- **Block 1:** the goal statement, a before/after table, the step budget, and the limits (the
  no-gos and the rabbit holes).
- **Block 2:** the steps, one block each.
- **Block 3:** why this approach (precedent, design-question answers) and how the result is verified.

**The fields of a step.**
- **Goal:** what this step achieves. It traces back to the plan goal.
- **Change:** the concrete edit this step makes, and nothing more.
- **Interfaces:** what the step relies on and what it leaves for later steps.
  - `consumes` is what the step needs that already exists, or that an earlier step produces.
  - `produces` is what later steps rely on.
  - Each entry is an anchor like `path::literal`. The `literal` is text that must appear exactly
    in that file, so it can be checked with `git grep -F`. A path with no `::literal`
    points at the whole file. `none — <reason>` means no file backs the entry.
- **Acceptance criteria:** `done = <X>, confirmed by <check>`. The check can be run again.
- **Risk:** the one real risk that could sink this step, or `none` with a reason.

**Reviewer verdicts.** After the draft, reviewers check it. `OK` means the draft goes on.
`GAPS` means a reviewer found a gap. The driver fixes what it can and waits for you on the rest.

**The two approval points** (called "human gates" in `/shape`). In `/shape`, only these wait for you:
1. A gap only you can close. The driver shows the finding and waits.
2. Plan approval. Say "approved", "go" or "lgtm". A question or a critique is not approval.

## Ticket board (optional)

The inventory is a ticket board for one project: `sherpa loop <project>` runs each queued ticket's
next stage unattended and hands it back to you at the next human gate. You want it when tickets
should move on while you are away.

- [The board and local boards](docs/board.md): start here
- [GitHub boards](docs/board-github.md): GitHub issues are the tickets
- [GitHub project boards](docs/board-github-projects.md): you drag cards between columns
- [Reference](docs/board-reference.md): `settings.yaml` and the command the loop runs
- [Trust](docs/board-trust.md): read it before you start a loop

## Project packs (optional)

The engine ships generic. To layer in your project's conventions, commit
`<repo>/.sherpa/project.yaml` (project-local) or drop one directory per project under a shared
workspace dir. `project.yaml` carries metadata only (`name`, `detect`); every content-bearing
value — `session.md` (injected at session start), `context.md` (forwarded to every subagent, at
the root and per layer) — is a fixed convention path next to it, resolved by one call:
`bash <sherpa root>/scripts/pack/load-layer.sh <configPath> [frame|shape|implement|analyze]`, where
`<sherpa root>` is sherpa's install directory. Sherpa's single
`SessionStart` hook scans for a matching config and announces the active pack automatically. Full
schema and resolution rules: `packs/README.md`.

## Components

- **`/frame`** (frame) — scout + bind a problem statement; `frame-reviewer` gives it cold eyes.
- **`/shape`** (shape) — `shape-contributor` agents sketch proposals and `shape-builder` drafts the plan (the contributors are skipped when you state a direction); `structure-reviewer`
  and `engineering-reviewer` critique it in parallel.
- **`/implement`** (build) — runs approved steps; `step-builder` builds and commits each one,
  `acceptance-reviewer` and `correctness-reviewer` check it in parallel.
- **Reviewers** — one aspect each, listed under [Reviewers](#reviewers).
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
- **`sherpa`** (`bin/sherpa`) — the CLI for the inventory: `init`, `loop`, `board`, and `release`.
  Each loop run follows `protocols/unattended.md`.

## Layout

```
skills/        /frame, /shape, /implement, /persist, /analyze, /triage, /restory, /invoke, using-sherpa
agents/        codebase-explorer, frame-reviewer, structure-reviewer, engineering-reviewer, shape-contributor, shape-builder, step-builder, acceptance-reviewer, correctness-reviewer, code-reviewer, analysis-reviewer
protocols/harness/  Codex CLI, pi and opencode harness notes
.opencode/     the opencode plugin: agents, read-only guard, skills, commands, session context
protocols/unattended.md  rules for the headless runs the inventory loop starts (protocol=1)
packs/         project-pack template + docs
hooks/         the SessionStart pack resolver and the read-only Bash and Write guards (scripts/hooks/guard-*.sh)
bin/           the sherpa CLI: init, loop, board, release
scripts/       helper scripts by group: pack, agents, ci (see scripts/README.md)
scripts/inventory/  the inventory: ensure-board, ensure-worktree, run, build-board, one folder per board type
```

## License

MIT
