# Sherpa skills

For: anyone who uses the skills. Which skill do I call, and how do they work together?

On Codex, `/frame` is `$sherpa:frame`. On pi it is `/skill:frame`, and on opencode
`/sherpa-frame`. The other skills follow the same pattern.

- [Choose a skill](#choose-a-skill)
- [How it works](#how-it-works)
- [`/frame`](#frame)
- [`/shape`](#shape)
- [`/implement`](#implement)
- [`/persist`](#persist)
- [`/analyze`](#analyze)
- [`/triage`](#triage)
- [`/restory`](#restory)
- [`/invoke`](#invoke)

## Choose a skill

Which skill now?

| Where you are | Call |
|---|---|
| The task is fuzzy, or has design choices to make | [`/frame`](#frame) |
| The problem is clear enough to plan | [`/shape`](#shape) |
| It is one obvious change, or you have an approved plan | [`/implement`](#implement) |
| You want to save, check, sort, tidy or run something | [`/persist`](#persist), [`/analyze`](#analyze), [`/triage`](#triage), [`/restory`](#restory), [`/invoke`](#invoke) |

Sherpa offers the tools and you decide the workflow. No hook starts a workflow. At session start,
a short guide asks the model to check whether a sherpa skill fits before it acts.

## How it works

The three main skills work in order:

```text
/frame       states the real problem
  |          WAITS: when it needs your preference, then for your OK on the frame
  v
/shape       drafts a plan and has it reviewed
  |          WAITS: with a question when your direction is unclear, on a gap only
  |                 you can close, then for your approval of the plan
  v
/implement   builds the plan, one reviewed step at a time
             STOPS: when a step or a final check fails
```

You can start at any of the three. Each one uses the frame or plan already in the chat. Without
one, it does the minimum to go on. It never re-runs the skill before it.

Helper agents do part of the work. You do not call them yourself.

| Skill | Helper agents |
|---|---|
| `/frame` | `codebase-explorer` reads the code. `frame-reviewer` checks the framing. |
| `/shape` | Five `shape-contributor` agents (direct, minimality, correctness, robustness, naive) each sketch a proposal. `shape-builder` weighs them into one plan. Then two reviews run in parallel: `structure-reviewer` (how the steps relate, and each step's own contract) and `engineering-reviewer` (engineering quality). With no frame, `codebase-explorer` and `frame-reviewer` run first. |
| `/implement` | `step-builder` builds and commits each step. `acceptance-reviewer` (did it do the right thing?) and `correctness-reviewer` (is it done right?) check it in parallel. |
| `/analyze` | One `code-reviewer` per angle of review, in parallel and apart from your chat. Then `analysis-reviewer` checks the findings. |

What each reviewer guards is listed under [Reviewers](reading-plans.md#reviewers).

## `/frame`

**Use it when** the task is fuzzy or has design choices to make.

**Call it**

```text
/frame <task>
```

**Arguments**

| Argument | Meaning |
|---|---|
| `<task>` | The task in your own words. It may link to the goal or to design docs. |

**You get**

- A frame, printed in the chat and not saved in your repo: a plain Summary, then the Details.
- Before it looks at the code for your task, it reads the wider context the task serves.
- The problem, open questions, and design questions for `/shape`. No solution yet.
- Waits for you: when it needs your preference, and once at the end for your OK.

**Example**

```text
/frame add rate limiting to the public API
```

## `/shape`

**Use it when** the problem is framed, or already clear enough to plan.

**Call it**

```text
/shape
/shape <problem>
/shape <path>
```

**Arguments**

| Argument | Meaning |
|---|---|
| none | Plans from the frame in the chat. |
| `<problem>` | What to plan. With no frame, it reads the code and writes a short problem statement first. |
| `<path>` | A frame or plan saved by `/persist`. It is used like one in the chat. |
| a direction | Your solution, in your own words. Say it is settled, and the five proposals are skipped. If that is unclear, it asks. |

**You get**

- First, the number of steps it aims for, what they cover and what they leave out. You can change it.
- A short table of the five proposals. It is for information only.
- A reviewed plan: a plain Summary, then the Details. Nothing is written to your repo.
- Waits for you: with a question when your direction is unclear, on a gap only you can close, and
  always for your approval ("approved", "go" or "lgtm"). Approving starts `/implement`.

**Example**

```text
/shape add rate limiting to the public API. Use a token bucket, that is settled.
```

## `/implement`

**Use it when** you have an approved plan, or the task is one obvious change.

**Call it**

```text
/implement
/implement <path>
/implement <task>
```

**Arguments**

| Argument | Meaning |
|---|---|
| none | Builds the plan in the chat. |
| `<path>` | Builds a plan saved in a file, for example by `/persist`. It counts as approved. |
| `<task>` | Drafts one step and waits for your approval. For a big task, it first offers `/shape`. |

**You get**

- One commit per step, each checked by two reviewers. It is told never to push.
- Your pack's [guardrails](../packs/README.md#guardrails) run too.
- A run report at the end and at every stop: a plain Summary, then the Details.
- Waits for you: to approve the step drafted from `<task>`, and on any question about a step
  before it is built.
- Stops and shows you the finding word for word when:
  - a reviewer says `BLOCK`, or recommends going back to `/shape`;
  - a `FIX`, an `UNMET` or a failed guardrail skill is still there after one fix round;
  - the plan no longer matches the code;
  - a final check fails.

**Example**

```text
/implement bump the copyright year
```

## `/persist`

**Use it when** you want to go on in a new session, or to commit the frame or plan. Sherpa keeps
frames and plans in the chat, and saves them in your repo only when you call this.

**Call it**

```text
/persist
/persist <path>
```

**Arguments**

| Argument | Meaning |
|---|---|
| `<path>` | Optional. The default is `.sherpa/<slug>.md`. `<slug>` is the git branch name, or a short form of the goal when you are not on a branch. |

**You get**

- One markdown file with the frame, the plan, or both, under `## Frame` and `## Plan`.
- Its path. The file is not committed unless you ask.
- To resume later, give the path to `/shape` or `/implement`. They use it like a frame or plan
  in the chat.
- Waits for you: never.

**Example**

```text
/persist docs/rate-limit-plan.md
/implement docs/rate-limit-plan.md     # later, in a new session
```

## `/analyze`

**Use it when** you want a second opinion on a branch or a PR, before you open or merge it.

**Call it**

```text
/analyze
/analyze <PR>
```

**Arguments**

| Argument | Meaning |
|---|---|
| none | Reviews your local branch: its commits, plus uncommitted and new files. |
| `<PR>` | A PR URL or number. Reviews that PR instead. |

**You get**

- One report: a short context briefing, then findings with file, line and severity.
- Each finding is checked, except on a trivial change. Disproved ones are listed as dropped.
- A verdict: `APPROVE`, `APPROVE WITH NITS` (only small points left) or `REQUEST CHANGES`.
- It only reports. It posts no comments and applies no fixes.
- A local run does mark new files in the git index (`git add -N`), without staging
  their content.
- Waits for you: never.

**Example**

```text
/analyze 42
```

## `/triage`

**Use it when** you got PR feedback and want to sort it before you act.

**Call it**

```text
/triage <PR>
```

**Arguments**

| Argument | Meaning |
|---|---|
| `<PR>` | Required. A PR URL or number. GitHub only. |

**You get**

- A verdict for each feedback item: makes sense, questionable, push back, or needs clarification.
- Lessons worth adding to `AGENTS.md`. You decide whether to add them.
- It never edits code or replies on the PR.
- Waits for you: only when your checkout does not match the PR. It asks whether to go on.

**Example**

```text
/triage 42
```

## `/restory`

**Use it when** your branch has messy commits and you want them tidy before a PR. It rewrites
commits, so do not use it on shared or pushed history that you do not own.

**Call it**

```text
/restory
```

**Arguments** none. It needs a clean working tree (commit or stash first) and a feature branch,
not the default branch.

**You get**

- A proposed list of new commits, and what it drops as noise.
- After you approve: fewer, clearer commits in a logical order. The files end up exactly the same.
- A backup branch `backup/restory-<branch>`, and the command to go back to it.
- It uses plain git and is told never to push.
- Waits for you: to approve before it rewrites anything. If your branch is built on another
  feature branch, it also asks for the base.

**Example**

```text
/restory
```

## `/invoke`

**Use it when** your pack ships a skill, or you want to run a markdown file as a skill.

**Call it**

```text
/invoke
/invoke <name|path> [args]
```

**Arguments**

| Argument | Meaning |
|---|---|
| none | Lists the [pack skills](../packs/README.md#pack-skills). |
| `<name\|path>` | A markdown file, a pack skill, or a skill your tool already has, tried in this order. |
| `[args]` | Passed on to the skill. |

**You get**

- The skill or file runs as a skill. If nothing matches, you get the list of pack skills.
- It runs with your permissions and is not sandboxed.
- Waits for you: never on its own. The skill you run may wait.

**Example**

```text
/invoke release-notes v1.2     # a pack skill in skills/release-notes/
```
