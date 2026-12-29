# Reading a frame and a plan

For: anyone who reads sherpa's output. What do the terms mean, and who checks each stage?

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
