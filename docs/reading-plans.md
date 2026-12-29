# Reading a frame and a plan

For: anyone who reads sherpa's output. What do the terms mean, and who checks each stage?

- [In a frame or a plan](#in-a-frame-or-a-plan)
- [In a frame](#in-a-frame)
- [In a plan](#in-a-plan)
- [While the plan is checked](#while-the-plan-is-checked)
- [In a build report](#in-a-build-report)
- [Reviewers](#reviewers)

A printed frame or plan still uses a few sherpa terms. The tables follow the order you meet them.

## In a frame or a plan

| Term | Meaning |
|---|---|
| **Summary** and **Details** | A frame and a plan both open with a plain Summary. The full record follows under Details. The Summary only restates the Details in simple words. |
| Summary length | For a frame, about 15 lines plus up to 3 per open question. For a plan, about 12 lines plus choice lines. |

## In a frame

| Term | Meaning |
|---|---|
| **Landscape** | The wider context your task serves. Before it narrows to your task, `/frame` reads the linked goal and design material, or, with no links, what the code area is for. |
| Three short answers | What the landscape says: why the problem exists, why the goal is this one, and what the feature looks like today. |
| `not fetched: <link>` | A link `/frame` could not open. It is never guessed at. |
| Goal clash | If the higher goal and the task's goal clash, the problem stays task-sized and the clash is the first open question. |
| **The problem statement** | One sentence with five parts, shown in the next table. |
| **Open questions** | Questions about the problem or its scope. You answer them in `/frame`. |
| **Design questions** | Choices about the solution. `/frame` leaves them for `/shape`, which picks an answer and records why in Block 3. |

The five parts of the problem statement:

| Part | Plain meaning |
|---|---|
| who | A named party, never just "the user". |
| can't do what | The goal they cannot reach. |
| why (the obstacle) | The cause that exists now. |
| what it costs | What breaks if nobody fixes it. |
| how we'll know (the done signal) | What an observer sees change when it is solved. |

## In a plan

| Term | Meaning |
|---|---|
| **Directions considered** | A table `/shape` prints before it drafts the plan: one row per lens (one point of view), with the idea and its main cost in a few words. It is for information. Nothing waits on you. It is skipped in unattended runs (nobody watching) and when you gave a direction. |
| **Choices** | Each design choice reads `chose X over Y — why`. The plan Summary lists up to five, and the Details list them all. |
| Review changes | When the plan review changed something, the Summary says so in up to two lines. |
| **The goal statement** | `<Outcome> for <consumers> because <motivation>; done when <verification>`. The outcome is the end state you can observe. The motivation says why it matters. The verification is a check you can run again. |

**The three plan blocks** are the Details of a plan:

| Block | What is in it |
|---|---|
| **Block 1** | The goal statement, a before/after table, the step budget, and the limits (the no-gos and the rabbit holes). |
| **Block 2** | The steps, one block each. |
| **Block 3** | Why this approach (precedent, design-question answers) and how the result is verified. |

**The fields of a step:**

| Field | Meaning |
|---|---|
| **Goal** | What this step achieves. It traces back to the plan goal. |
| **Change** | The concrete edit this step makes, and nothing more. |
| **Interfaces** | What the step relies on and what it leaves for later steps. |
| `consumes` | What the step needs that already exists, or that an earlier step produces. |
| `produces` | What later steps rely on. |
| `path::literal` | An anchor: one `consumes` or `produces` entry. The `literal` is text that must appear exactly in that file, so it can be checked with `git grep -F`. |
| `path` alone | An anchor that points at the whole file. |
| `none — <reason>` | No file backs the entry. |
| **Acceptance criteria** | `done = <X>, confirmed by <check>`. The check can be run again. |
| **Risk** | The one real risk that could sink this step, or `none` with a reason. |

## While the plan is checked

**Reviewer verdicts.** After the draft, reviewers check it.

| Verdict | Meaning |
|---|---|
| `OK` | The draft goes on. |
| `GAPS` | A reviewer found a gap. The driver (the session that runs the skill) fixes what it can and waits for you on the rest. |

**The two approval points** (called "human gates" in `/shape`). In `/shape`, only these wait for you, plus a question when your direction is unclear:

1. A gap only you can close. The driver shows the finding and waits.
2. Plan approval. Say "approved", "go" or "lgtm". A question or a critique is not approval.

## In a build report

| Term | Meaning |
|---|---|
| **Run report** | The report `/implement` prints at the end and at every stop, the Summary first. |
| Report Summary | A progress line (how many steps are accepted and where it stopped), one line per step with its short commit id, what differed from the plan, and what is left to check by hand. |
| Report Details | The ledger table (one row per step), the validation results and the manual checklist items. |
| Order at a stop | Summary, framing line (one line on what is blocked), exact finding, then Details. |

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
