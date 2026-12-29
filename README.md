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
[Inventory](#inventory-optional)). Your project's rules go in an optional YAML file called a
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

- No unattended runs, so the [inventory](#inventory-optional) ticket loop cannot run on opencode.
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

## Inventory (optional)

The inventory is a ticket board for one project, any git repository. `sherpa loop <project>` runs
each queued ticket's next stage headless (no one is there to answer prompts) in a fresh session. It
runs inside the ticket's own git worktree, a second checkout of your repo. Each run stops at the next
human gate and hands the ticket back to you.

There are three kinds of board:

- **local** (the default): each ticket is a markdown file, and its folder shows its stage. You drive
  it by moving files and deleting one line.
- **[GitHub](#github-boards)**: each ticket is a GitHub issue. You drive it with labels and
  comments.
- **[GitHub project](#github-project-boards)**: each ticket is a GitHub issue. You drive it by
  dragging its card, and with comments.

### Install the CLI

The `sherpa` command is separate from the plugin. It needs `bash`, `git`, and `yq` (v4+). Both
kinds of GitHub board also need [`gh` and more](#set-up-each-machine).

```sh
npm i -g github:limaagabriel/sherpa    # or, inside a clone: npm link
```

Keep the CLI on the same version as the plugin. Both must agree on the unattended protocol number
(`protocol=1` in `protocols/unattended.md`). If they differ, the ticket fails with
`plugin and CLI versions differ`, and the reason goes to `## Last run`.

### Set up a project

A project is one board for one git repository. It needs no pack. Inside the repo:

```sh
sherpa init                                 # board named after the repo folder
sherpa init <project> --repository <path>   # or pick the name and the repo yourself
```

The board's ID (`<project>`) is just a name you pick: letters, digits, `.`, `_` and `-`. It defaults
to the folder name of the repository's main worktree; if that is not a valid name, `init` asks you to
pass one. If the worktree has a sherpa pack (see [Project packs](#project-packs-optional)), the
headless skills pick it up like any session (the SessionStart hook); otherwise they run with no pack.

`init` creates `~/.config/sherpa/inventory/<project>/` and prints its path. `SHERPA_CONFIG_DIR` or
`XDG_CONFIG_HOME` change the base. The folder holds:

```
~/.config/sherpa/inventory/<project>/
  settings.yaml        # your settings; written once, never overwritten
  board.md             # the generated board; never edit by hand
  .lock/               # pid and ticket ID while a pass runs
  backlog/  frame/  shape/  implement/  analyze/  done/
    <ID>.md            # one ticket per file
```

The ID is the file name without `.md`. It starts with a letter or digit, then may use letters,
digits, `.`, `_` and `-`, for example `LPD-12345.md`. An ID lives in one folder only.

### settings.yaml

Here is a Liferay-style example of the location keys:

```yaml
name: Liferay Portal                   # display label only
repository:
  path: /home/you/liferay-portal       # or: command: <prints the path>
worktree:
  pattern:
    path: ~/lp-worktrees/$TICKET_ID    # or: command: lp worktree path "$TICKET_ID"
  create: lp worktree add "$TICKET_ID"
source: ~/.local/share/lp/lp.sh        # optional; a file or a list, sourced before each command
```

A `backend` block says where the tickets live. `init` writes `type: local`, and no `backend` key
means the same. For `type: github-issues`, see [GitHub boards](#github-boards). For
`type: github-projects`, see [GitHub project boards](#github-project-boards).

`repository` and `worktree.pattern` are maps, and each needs **exactly one** of `path` or `command`
(neither, both, or a plain value such as `repository: /x` stops the ticket with
`<key> needs exactly one of path or command`). `init` writes the `path` form and shows the
`command` form as a comment.

- `path:` is expanded: a leading `~` and any `$NAME` or `${NAME}` from the loop's environment
  (`$TICKET_ID` is the ticket ID). Nothing is run, and an unset variable stops the ticket with an
  error.
- `command:` runs via `bash -c` with `TICKET_ID` exported and stdin empty; its stderr shows on the
  loop's stderr. It must print exactly one non-empty line, an absolute path (a trailing newline is
  fine). The output is used as written: nothing in it is expanded or run. A non-zero exit, no
  output or several lines stops the ticket. Use it when your tooling owns the layout.
- `name:` (optional) is a display label, such as `Liferay Portal`. It heads `board.md` and shows
  in the loop's start line (`sherpa: looping Liferay Portal (liferay)`). The folder name stays the
  ID, used in paths and `TICKET` lines. Without a one-line text value, the ID is shown. `init`
  writes `name: <project>`.
- `repository` is the main checkout of your repo. Its `command` runs in `$HOME`.
- `worktree.pattern` is where each ticket's worktree goes. Its `command` runs in `repository`.
  `init` writes `path: <repo parent>/<project>-worktrees/$TICKET_ID`. A folder that already
  exists there must be a separate worktree root of `repository` (not the main checkout, not a
  subfolder); otherwise the ticket fails with `<path> is not a git worktree of <repository>`. The
  same check runs after `create:`.
- `worktree.create` (optional) is the command that makes the worktree. It runs in `repository`,
  with `TICKET_ID` and `TICKET_WORKTREE` (the resolved path) set. It must create the folder that
  the pattern names. The default is `git worktree add -b "$TICKET_ID" "$TICKET_WORKTREE"`.
- `tools:` (optional) is a list of extra commands the headless agent may run, added to the default
  `--allowedTools` (see below), for example `Bash(npm test:*)`. Never add `git push`. Each entry is
  one line of text; a value that is not a list, or an entry with a line break, stops the pass with
  exit 2. `init` writes `tools: []`.
- `source:` (optional) is a file, or a list of files, that is sourced before every shell command in
  this file, so a shell function such as `lp` works without repeating `source … &&` each time.
  Each entry expands like `path` (`~`, `$NAME`, `${NAME}`, with `TICKET_ID` set; nothing is run).
  Use absolute paths or `~`. The files are sourced in order, in the same shell as the command,
  before `repository.command`, `worktree.pattern.command`, `worktree.create` and `runner`. They are
  not sourced before the default `claude -p` command. Anything a file prints goes to stderr, never
  to a command's output, so it cannot break a path or the `STATUS:` line. A missing file, or one
  whose sourcing fails, stops the ticket with `settings.yaml: source <file> failed`; a value that
  is not a file or a list of one-line files stops it too. Because the files run in the command's own
  shell, a `set -e`, `set -u` or `trap` in one of them applies to the command.
- `runner:` (optional) replaces the whole default command. It runs via `bash -c` in the ticket's
  worktree with `TICKET_STAGE` (`frame`, `shape`, `implement` or `analyze`) and `TICKET_FILE` (the
  ticket file's absolute path) set, and `tools` is then ignored. It must print the `STATUS:` line.

`worktree.create`, `runner`, every `command` and every `source` file run arbitrary shell from this
file. Keep it yours.

Without `runner`, the loop runs this command in the ticket's worktree (it is run directly, not
through a shell, so a `tools` entry is never read as shell code). `<stage>` is `frame`, `shape`,
`implement` or `analyze`:

```sh
claude -p "/sherpa:<stage> --unattended \"<ticket file>\"" --permission-mode acceptEdits --add-dir "<folder of the ticket file>" --allowedTools "Read,Grep,Glob,Edit,Write,Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(git add:*),Bash(git commit:*),<each tools entry>"
```

- `--unattended` makes the skill follow `protocols/unattended.md`: no questions, and it stops at
  each gate.
- `--permission-mode acceptEdits` lets the agent edit files without asking.
- `--add-dir` gives the agent the ticket's stage folder.
- `--allowedTools` lists the tools that run without asking. A headless run cannot answer a prompt,
  so a command you do not list may fail. Add yours with `tools:`.

Rules for `tools`:

- Add your build and test commands, for example `Bash(npm test:*)`.
- Never allow `git push`.
- Never use a full permission bypass.

If you write your own `runner`, keep the prompt first. `--add-dir` and `--allowedTools` take every
argument after them.

Only the default `claude -p` command is tested. For Codex CLI or pi, set a `runner`; it works if
it reads `TICKET_STAGE` and `TICKET_FILE`, follows `protocols/unattended.md`, and prints the
`STATUS:` line. That path is untested. Do not set an opencode `runner`: sherpa under opencode does not
support unattended runs.

### Write a ticket

This section and [Your actions](#your-actions) are for a local board. For issues, see
[GitHub boards](#github-boards) and [GitHub project boards](#github-project-boards).

Create the ticket in `frame/`, or in `backlog/` to park it. It is plain markdown, with the title as
the first `# ` line:

```markdown
# Fix the widget cache

What I want, in my words.

## Answers
```

The loop adds two lines of front matter (the block between the `---` lines) above the title:

```markdown
---
parked: frame
actionNeeded: answers
---
# Fix the widget cache
```

- `parked:` is the folder where the run stopped. The loop writes it.
- `actionNeeded:` is what the loop needs from you. Remove the line to say "ready again".

The loop writes each stage's output into its own section, between markers:

```markdown
## Frame
<!-- sherpa:frame -->
...the agent's output, ending with "## Waiting on you"...
<!-- /sherpa:frame -->
```

| Stage | Marker | Heading |
|---|---|---|
| frame | `frame` | `## Frame` |
| shape | `plan` | `## Plan` |
| implement | `implementation` | `## Implementation` |
| analyze | `analysis` | `## Analysis` |
| failed run | `last-run` | `## Last run` |

The loop edits only its front matter and these marker sections. Do not edit the `<!-- sherpa:… -->`
markers, and do not write inside them: the next run of that stage replaces the text there. Your
replies go under `## Answers`, which the loop never edits.

### Your actions

The loop sets `actionNeeded:` to one of five values:

| Value | Written when | What you do |
|---|---|---|
| `answers` | the output has open `Q<n>:` questions | answer under `## Answers`, remove the line |
| `approval` | frame or shape finished, nothing open | move the file to the next folder |
| `review` | implement finished | review the code; move to `analyze/`, or answer and move back to `shape/` |
| `decision` | analyze said APPROVE WITH NITS or REQUEST CHANGES | move to `done/`, or answer and move back to `shape/` |
| `fix` | the run failed (see `## Last run`) | fix the cause, remove the line to retry; after a failed implement, move back to `shape/` instead, so the plan covers only what is missing |

Then drive the ticket with these actions:

| You want to… | You do |
|---|---|
| start a ticket | create it in `frame/`, or move it from `backlog/` |
| send answers ("ready again") | write under `## Answers`, remove the `actionNeeded:` line |
| approve and advance | move the file to the next folder |
| send code-review feedback after implement | write under `## Answers`, move the file back to `shape/` |
| finish | move the file to `done/` |

The loop moves a file only when analyze says APPROVE, and then only to `done/`. Every other move is
yours.

The board and the loop read a ticket's state the same way. A ticket **waits on you** when it has
`actionNeeded:` and its `parked:` names its own folder. It is **running** while its pass runs.
Anything else is **queued**, and the next pass runs it. So moving a file out of a parked folder
queues it, and the old `actionNeeded:` line stops counting.

A re-run continues a ticket; it never starts over. If the ticket already has its stage's section,
the agent keeps that output, applies every answer, and asks only about questions still open. Question
IDs stay the same.

### Run it

```sh
sherpa loop <project>            # one pass, wait 300 s, repeat
sherpa loop <project> --every 60 # wait 60 s between passes instead
sherpa loop <project> --once     # one pass, then exit
sherpa board <project>           # print the board (a local board also refreshes board.md)
```

- Ctrl-C stops the loop and the agent it started. A TERM signal does the same.
- Run one loop per project. A [GitHub board](#github-boards) can have one per machine, on several
  machines. If a pass finds the lock held by another pass, the loop stops with
  `another loop holds <project>` (exit 3).
- A pass with a failed ticket does not stop the loop; it keeps going. Exit 2 (bad `tools` or
  `backend`, unknown project, bad usage) does stop it.
- The board groups tickets into **Waiting on you**, **Agent running**, **Queued for agent**,
  **Backlog**, **Done**, and **Needs fixing**. The last holds broken tickets: a bad ID, one ID in
  two folders, broken front matter, or an unknown `actionNeeded:` value.
- On a local board, a failed run writes `## Last run` (the reason, the exit code, the last 20 lines
  of stderr, and stdout) and sets `actionNeeded: fix`.
- On a local board, if the output cannot be written (broken markers, bad YAML), it is saved as
  `<ID>.lost-output.txt` in the ticket's folder, and the ticket gets `actionNeeded: fix`.

### GitHub boards

On a GitHub board, GitHub issues are the tickets. You put a label on an issue. `sherpa loop` runs
that stage, posts the result as comments, and waits for you. Questions, answers and approvals all
happen on the issue, and any machine that runs the loop can do the next stage.

A **writer** is an account with write or admin access to the issues repository. Only writers'
labels and comments move a ticket. Read [Trust](#trust) before you start.

#### Set up each machine

1. Install bash 4.2 or newer (macOS ships an older one), git 2.29 or newer, `yq` (v4+), `gh` (the
   GitHub CLI) and the [`sherpa` CLI](#install-the-cli). The machine also needs Claude Code, logged
   in, with the sherpa plugin on the same version as the CLI, and `jq` (see [Install](#install)),
   unless it has a [`runner`](#settingsyaml) of its own.
2. Log in with a writer account: `gh auth login`.
3. Check the git login for the code. The loop reads and pushes branches on `origin` (the remote
   your checkout was cloned from) with your normal git setup, and it cannot type a password. Run
   `git ls-remote origin` in the code checkout: it must work without asking. An `https` origin often
   needs `gh auth setup-git`; or use SSH. That login must also be allowed to push. `init` does not
   check this.
4. In the code checkout, create the board and start the loop:

```sh
sherpa init --backend github-issues --backend-repository https://github.com/owner/repo
sherpa loop <project>
```

`init` checks the `gh` login, your write access, that the repository has issues turned on and that
the checkout has an `origin`. It creates the labels that are missing: `sherpa:frame`,
`sherpa:shape`, `sherpa:implement`, `sherpa:analyze`, `sherpa:waiting` and `sherpa:running`. If a
local board already has the default name, pick another (`sherpa init <project> …`). Local tickets
are not copied to GitHub.

`init` writes a `backend` block into `settings.yaml` (no `backend` key means a local board):

```yaml
backend:
  type: github-issues
  repository: 'https://github.com/owner/repo'   # where the issues are
repository:
  path: '/home/you/repo'                        # where the code is, on this machine
```

Two keys are named `repository`:

| Key | What it is | `init` flag |
|---|---|---|
| `backend.repository` | the GitHub repository whose issues are the tickets | `--backend-repository <url>` |
| `repository.path` | the checkout of the code on this machine | `--repository <path>` |

#### A first issue

1. Open an issue that says what you want, and add the label `sherpa:frame`.
2. The loop posts the frame (the problem statement) and adds `sherpa:waiting`, which means "your
   turn". If it asks questions, answer in a comment and remove `sherpa:waiting`.
3. To approve, remove `sherpa:frame`, then add `sherpa:shape`. After the plan, move the label to
   `sherpa:implement` the same way.
4. Implement commits on the branch `sherpa-<owner>-<repo>-<issue number>` (lowercase; the owner and
   name of the issues repository), and the loop pushes it to `origin`. Review the code, then move the
   label to `sherpa:analyze`.
5. If the analysis says APPROVE, sherpa closes the issue and removes its labels. Otherwise close it
   yourself, or send the code back.

Sherpa opens no pull request and merges nothing: a closed issue does not mean the code is merged.

#### What you do on the issue

| You want to… | You do |
|---|---|
| opt an issue in | add `sherpa:frame` (any stage label works) |
| answer questions | comment, then remove `sherpa:waiting` |
| approve and advance | remove the stage label, then add the next one |
| change a frame or plan | comment, then remove `sherpa:waiting` |
| send code back | comment, then replace the stage label with `sherpa:shape` |
| retry a failed run | fix the cause named in the `Last run` comment, then remove `sherpa:waiting`. If `implement` failed after doing part of the work, send the code back instead |
| pause | add `sherpa:waiting` |
| stop | remove the stage label, or close the issue |
| accept the last analysis | close the issue |

- `sherpa:running` means a machine is working on the issue. Do not move the stage label then: the
  new stage would be parked with the old result. If that happens, remove `sherpa:waiting` to start
  the new stage.
- Stopping does not interrupt a run that is going. It posts nothing, but its commits may still be
  pushed.
- Adding a stage label also ends a wait. The loop removes the `sherpa:waiting` label itself.
- The agent reads every comment by a writer as an answer. Other comments are ignored: if an outsider
  gave the answer, repeat it yourself.

#### What goes to GitHub, what stays local

Goes to GitHub:

- labels, and closing the issue;
- each result, as new comments (a long one in parts). The output of a good run, and of a failure the
  agent reports itself, is posted **as written**;
- for a failure the loop finds (such as a crash, no `STATUS:` line, a branch problem, or output
  over the size limit of 1,000,000 bytes), only the stage and a short reason;
- the ticket's branch, to the code's `origin`, never forced. A stage without commits creates no
  branch. The agent itself still never pushes;
- claims (see below), to the issues repository.

Stays on the machine:

- the ticket files in the stage folders. They are copies that the loop rewrites: change the issue,
  not the file. Tickets you write there yourself do not run;
- the full output of the last run (`<ID>.last-run.txt` in the project folder) and any
  `.lost-output.txt` file (output that was not posted).

#### Several machines

Set up each machine as above and run one loop per project on each machine. Before a run, a
machine takes a **claim** on the issue: a git ref (a named pointer)
`refs/sherpa/claims/<issue number>` in the issues repository. Only one machine can create it, so
only one machine at a time runs an issue (unless you release it, see below). The claim is removed
when the run ends. It never expires.

Stages can run on different machines, because the loop pushes the branch after a run and fetches it
before the next one. If a machine and `origin` have different commits on that branch, the run fails
and says so.

Ctrl-C during a run tries to push its commits, drops the claim and leaves the issue queued. If the
push fails, stderr says so: the commits stay on that machine while the issue is queued again. The
claim stays when posting had already started, when processes of the run are still alive after a few
seconds, or when GitHub cannot be reached. Then, as after a crash of the loop, the next pass on that
machine cleans up: it finishes a result that was fully posted, or reports that the loop stopped
during the run and waits for you.

#### `sherpa board` and `sherpa release`

`sherpa board <project>` reads GitHub at that moment and changes nothing, not even `board.md` (the
loop's last copy). It needs the network and a `gh` login. If GitHub cannot be read, it prints one
line and exits 1. It shows only open issues with a stage label, so Backlog and Done are empty. It
names on stderr the issues it cannot read. Its ticket links may point at files that are not on this
machine.

`sherpa release <project> <issue number>` frees a claim that a machine left behind. **Use it only
when the machine that holds the issue is off, or its loop is stopped and no run of this issue is
left there.** A claim does not name its machine. The machine that has the file `claims/<ticket ID>`
in its board folder (`~/.config/sherpa/inventory/<project>/`) holds the issue, or held it earlier;
stderr on that machine only tells why a run is stuck. The ticket ID is the branch name. To be sure,
stop the loops. Asleep is not off: two runs of the issue are then possible. The late machine posts
nothing, and pushes nothing once it sees that its claim is gone.

- A result that was fully posted is kept. Otherwise release posts "claim released by hand" and parks
  the issue: remove `sherpa:waiting` to run it again. On a closed or opted-out issue it posts
  nothing.
- Work that was not pushed stays on the lost machine.
- It refuses on a local board, when no machine holds the issue, and while a run on this machine
  still has processes (it prints the `ps` command that lists them).
- If a write to GitHub fails, the message says so and whether running it again is safe.
- If it says that a result misses a part, move the stage label back to that stage, then release.

#### Stuck issues

- **It stays "running" with no agent at work.** A claim does not name its machine: the one that has
  the file `claims/<ticket ID>` in its board folder (`~/.config/sherpa/inventory/<project>/`) holds
  the issue, or held it earlier. Stderr on that machine only tells why a run is stuck: for example,
  a push was refused, or processes are left from the run. Fix that and keep the loop running, or use
  `sherpa release`, only when the machine that holds the issue is off, or its loop is stopped and no
  run of this issue is left there. Release pushes nothing, so push the ticket's branch by hand first
  if you need its commits. If release says that no machine holds the issue, `sherpa:running` is a
  leftover label: remove it.
- **It never runs.** It must be open, have exactly one stage label added by a writer, and not be
  waiting for you. `sherpa board` names the issues it cannot read, and why. If a result "misses a
  part", move the stage label back to that stage.

#### Limits

- Use one board per issues repo on each machine.
- Every machine's checkout needs the same `origin`.
- A custom `worktree.create` must name the branch after the ticket ID.
- Permissions are checked as of today: if an account loses write access, its old labels and
  comments stop counting.
- A Triage user (read access that can manage labels) cannot move an issue, but can hide it by
  removing its stage label.
- The main checkout's `pre-push` hook runs on the loop's push, and sees that checkout's files.

### GitHub project boards

A GitHub project is GitHub's own board of cards. A sherpa project board works like a
[GitHub board](#github-boards): issues are the tickets, results and answers are comments, and claims
and branches are the same. This section says what differs.

Give sherpa a GitHub project of its own. It has these columns: **Backlog**, **Frame**, **Shape**,
**Implement**, **Analyze** and **Done**. The column of a card is the stage of its issue. Stage
labels are ignored. `sherpa:waiting` on a card means "your turn".

#### Set up the project

Prepare each machine as in steps 1 to 3 of [Set up each machine](#set-up-each-machine). Where `init`
creates a project or changes its columns, it needs one more permission, `project`. In the code
checkout, run:

```sh
gh auth refresh -s project
sherpa init --backend github-projects --backend-repository https://github.com/owner/repo
```

This `init` creates a private GitHub project named `sherpa: <project>` under the repository's owner,
links it to the repository and prints its URL. It sets the six columns, adds a board view that shows
labels, and creates the labels `sherpa:waiting` and `sherpa:running` in the repository. If a later
step fails, it prints how to run it again, so you do not get a second project.

`init` checks the same things as for a [GitHub board](#set-up-each-machine). If a board with the
default name already exists, pick another (`sherpa init <project> …`).

To use a project you made, add `--backend-project <url>` (the URL without `/views/<number>`):

| The project | What `init` does |
|---|---|
| has the six columns (upper or lower case) | changes no column; your other columns stay |
| lacks one, and has no cards | makes the columns exactly these six, so it removes your other columns and names them. `Todo` becomes `Backlog` if there is no `Backlog` |
| lacks one, and has cards (drafts and archived cards count) | stops. Add the columns by hand, or use an empty project |

`init` adds its board view only when it set the columns. Otherwise, if no board view shows labels, it
tells you how to turn them on. It does not link your project to the repository, so the project does
not show under the repository's **Projects** tab unless you link it yourself.

Before you start the loop, read [Trust](#trust). Now that `init` is done, remove the `project` write
permission, then start the loop:

```sh
gh auth refresh -r project
gh auth refresh -s read:project
sherpa loop <project>
```

A second machine joins the same project. On a project that already has the six columns, `init` only
reads it, and so do `loop`, `board` and `release`. GitHub documents the `read:project` permission as
enough for reading. In the code checkout, run:

```sh
gh auth refresh -r project
gh auth refresh -s read:project
sherpa init --backend github-projects --backend-repository https://github.com/owner/repo \
  --backend-project https://github.com/users/you/projects/1
```

The first command matters only if that login could write to projects. Then read [Trust](#trust), and
start the loop there with `sherpa loop <project>`.

`settings.yaml` has one more key, `backend.project`:

```yaml
backend:
  type: github-projects
  repository: 'https://github.com/owner/repo'          # where the issues are
  project: 'https://github.com/users/you/projects/1'   # whose columns are the stages
```

#### What you do on the card

| You want to… | You do |
|---|---|
| opt an issue in | add the issue to the project, then drag its card to Frame. The card starts in Backlog, or under "No Status" if the project's "Item added to project" automation is off |
| answer questions | comment, then remove `sherpa:waiting` |
| approve and advance | drag the card to the next column |
| change a frame or plan | comment, then remove `sherpa:waiting` |
| send code back | comment, then drag the card to Shape |
| retry a failed run | fix the cause named in the `Last run` comment, then remove `sherpa:waiting`. If `implement` failed after doing part of the work, send the code back instead |
| pause | add `sherpa:waiting` |
| stop | drag the card to Backlog, or close the issue |
| accept the last analysis | drag the card to Done, or close the issue |

As on a [GitHub board](#a-first-issue), if the analysis says APPROVE, sherpa closes the issue, and
the "Item closed" automation moves its card to Done. The code is on the branch
`sherpa-<owner>-<repo>-<issue number>`. Sherpa opens no pull request and merges nothing.

Dragging a card into a stage column also ends a wait. The loop removes `sherpa:waiting` itself.

Sherpa never moves a card: you do, and so do GitHub's automations. Two automations of the project
keep "Done" and "closed" in step. `init` warns when one is off:

| Automation | What it does | If it is off |
|---|---|---|
| Item closed | closing an issue moves its card to Done | the card of a closed issue stays in its column |
| Auto-close issue | moving a card to Done closes its issue | the issue of a card in Done stays open |

Do not drag a card to another stage while `sherpa:running` is on it: the new stage would be parked
with the old result. If that happens, remove `sherpa:waiting` to start the new stage.

To find what waits for you, filter the project with `label:sherpa:waiting is:open`. Ignore cards in
Backlog or Done: dragging a card there does not remove the label. The cards must show their
labels. If they do not: open the project, choose **New view**, set its layout to **Board**, turn on
**Labels** under **Fields**, and save the view.

#### A card that does not run

First check that the issue is open and its card has no `sherpa:waiting`: with that label it waits for
you. For a `sherpa:running` label that stays, see [Stuck issues](#stuck-issues).

A card counts only when a person with write access to the issues repository moved it into its
column. Moves by bots, such as GitHub's automations, never count. Only the newest move counts. So
move the card out of its column and back in when:

- someone without write access, or a bot, moved it last;
- it was never moved, or it was taken off the project and added again;
- the issue was reopened after the move;
- it was moved while the column had another name.

`sherpa board` names each open issue whose card is in Frame, Shape, Implement or Analyze but does not
count, with the reason and what to do. It does not name archived cards.

Two problems in the project stop the whole board, with a message:

- **One of the six columns is renamed or missing.** Restore its name.
- **Your `gh` login cannot see a card in one of those four stage columns**, for example an issue of a
  private repository. Move the card out of the stage columns, or give the login access.

#### `sherpa board` and `sherpa release`

Both work as on a [GitHub board](#sherpa-board-and-sherpa-release). `board` shows the open issues
whose card is in a stage column. `release` posts its notice for the stage that was running, even if
the card has moved since. If that card does not count, `release` says how to move it. If you had
moved it to Backlog or Done, nothing is posted. If `release` says that a result misses a part, move
the card back to that column, then run it again.

#### Limits

- Use one GitHub project for each issues repository, and let every machine join that one. Do not run
  a `github-issues` board and a project board on the same repository.
- A board holds one repository. Cards of other repositories are skipped, and a message says how many.
  After you rename or transfer the repository, update `backend.repository`.
- Draft cards and pull requests are not tickets.
- A card in a column of your own is not a ticket. Do not move a card there during a run. Sherpa
  cannot read the issue then: the result is not posted, and the issue stays `sherpa:running` until
  the card is back in one of the six columns. The output stays in `<ticket ID>.lost-output.txt` on
  that machine. If you move the card back to the column of the stage that ran, the next pass there
  parks it with a notice. In another column there is no notice.
- A project owned by an organization is supported by the code, but not tested.

### Trust

- `runner` and `worktree.create` run shell from `settings.yaml`, `tools` widens what the unattended
  agent may run, and the agent reads your repo. Use only repos you trust.
- Without `runner`, the command shown under settings is exactly what runs, with exactly those
  permissions plus your `tools`. Read it once before you start the loop.
- The unattended agent can edit any file in its worktree, including hook scripts that `git commit`
  runs. Review the code at the `review` gate.
- `## Last run`, `.last-run.txt` and `.lost-output.txt` files can hold secrets from stderr or
  stdout. Do not share a ticket as it is.
- Agent output is model text. Read it before you approve.

On a [GitHub board](#github-boards) there is more:

- **Every account with write access to the issues repository can start the agent** on each machine
  that runs the loop, and its branches are pushed to the code's `origin` with that machine's login.
  The two repositories can have different people.
- **Labelling an outsider's issue approves its raw text**, for an agent that can edit, commit and run
  anything `tools` allows. A test command runs code that the agent just wrote, as your user and with
  your logins. That text can hold instructions that GitHub does not show on the page, such as HTML
  comments. Click Edit on the issue to see it. Reload the page just before you label: an edit made
  before the label counts as approved. Every stage label you add approves the title and body as they
  are then, so check again each time. Opening your own issue is safer.
- **The output of a good run, and of a failure the agent reports itself, is posted as written.** If
  it holds a secret, everyone who can read the issue sees it.
- **CI can run on a pushed ticket branch before anyone reviewed it**, including CI files that the
  agent changed.
- Pushing a ticket branch publishes every commit under it. A worktree created from unpushed commits
  publishes those too, with its first stage commit. The default `worktree.create` branches from the
  main checkout's HEAD, so keep the main checkout on a pushed commit.
- The push rule is not a sandbox: an agent that edits the repo's shared `.git/config` can change
  what the loop's push runs.

A [GitHub project board](#github-project-boards) has all of the above, and:

- **Dragging a card into a stage column approves the issue's raw text** (title and body), as adding
  a stage label does.
- A script or a GitHub Action that uses a writer's own token counts as that writer.
- **Code that the agent writes and that then runs as you** (a git hook, or a test command in
  `tools`) can call `gh` with your login and move cards, so it could approve its own next stage. A
  `runner` or a `tools` entry that lets the agent call `gh` makes that direct. After `init`, give the
  loop's login read-only access to projects:

  ```sh
  gh auth refresh -r project       # remove write access to projects
  gh auth refresh -s read:project  # add read access
  ```

  This removes the card-moving risk only: the login can still write to repositories.
- Access to the project and access to the repository are granted separately, so the people who
  drive the board need both. Someone with access to the project only can hide a ticket, leave it
  idle, lose a run's result or stop the whole board (by renaming a column), but cannot start a stage.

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
