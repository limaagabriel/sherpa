# Inventory: the ticket board

For: anyone who runs a ticket board. What is a board, how do I set one up, and how do I drive a local one?

- [What the board is for](#what-the-board-is-for)
- [The three kinds](#the-three-kinds)
- [The stages](#the-stages)
- [Install the CLI](#install-the-cli)
- [Set up a project](#set-up-a-project)
- [Write a ticket](#write-a-ticket)
- [Your actions](#your-actions)
- [Run it](#run-it)
- [Fix a stuck ticket](#fix-a-stuck-ticket)

## What the board is for

The inventory is a ticket board for one project, any git repository. It moves your queued tickets on
while you are away. `sherpa loop <project>` runs each queued ticket's next stage headless (no one is
there to answer prompts) in a fresh session. It runs inside the ticket's own git worktree, a second
checkout of your repo. Each run stops at the next human gate (a point where you decide) and hands the
ticket back to you.

Read [Trust](board-trust.md) before you start a loop. For `settings.yaml`, the commands, exit codes
and environment variables, see the [reference](board-reference.md).

## The three kinds

| Kind | A ticket is | Its stage is | You drive it with | Read |
|---|---|---|---|---|
| local (the default) | a markdown file | the folder that holds it | moving files and deleting one line | this page |
| GitHub issues | a GitHub issue | a stage label | labels and comments | [GitHub boards](board-github.md) |
| GitHub project | a GitHub issue | the column of its card | dragging the card, and comments | [GitHub project boards](board-github-projects.md) |

## The stages

```text
backlog → frame → shape → implement → analyze → done
            ▲       ▲         ▲          ▲
           you     you       you        you
```

- `you`: the run stops after this stage, and the ticket waits for you.
- One exception: when analyze says APPROVE, the ticket goes to done by itself.
- A run with open questions, or a failed run, also waits for you.
- `backlog` is for parked tickets. The loop does not run them.

## Install the CLI

The `sherpa` command (`bin/sherpa`) is separate from the plugin.

1. Install `bash`, `git`, and `yq` (v4+). Both kinds of GitHub board also need
   [`gh` and more](board-github.md#set-up-each-machine). To run the stages, the loop also needs
   Claude Code, or opencode with `jq` (see [`agent`](board-reference.md#agent)): logged in, with the
   sherpa plugin. A board with its own [`runner`](board-reference.md#runner) needs neither.
2. Install the CLI:

   ```sh
   npm i -g github:limaagabriel/sherpa    # or, inside a clone: npm link
   ```

3. Keep the CLI on the same version as the plugin. Both must agree on the unattended protocol number
   (`protocol=1` in `protocols/unattended.md`). If they differ, the ticket fails with
   `plugin and CLI versions differ`, and the reason goes to `## Last run`.

## Set up a project

A project is one board for one git repository. It needs no pack. A GitHub board uses another `init`
command: see [GitHub boards](board-github.md#set-up-each-machine) or
[GitHub project boards](board-github-projects.md#set-up-the-project).

1. Go into your repository.
2. Create the board. `init` creates `~/.config/sherpa/inventory/<project>/` and prints its path.

   ```sh
   sherpa init                                 # board named after the repo folder
   sherpa init <project> --repository <path>   # or pick the name and the repo yourself
   ```

3. Check `settings.yaml` in that folder against the [reference](board-reference.md#settingsyaml).

The board's ID (`<project>`) is just a name you pick: letters, digits, `.`, `_` and `-`. It defaults
to the folder name of the repository's main worktree; if that is not a valid name, `init` asks you to
pass one. If the worktree has a sherpa pack (see [Project packs](../packs/README.md)), the
headless skills pick it up like any session (the SessionStart hook); otherwise they run with no pack.

`SHERPA_CONFIG_DIR` or `XDG_CONFIG_HOME` change the base folder. The board's folder holds:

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

## Write a ticket

This section and [Your actions](#your-actions) are for a local board. For issues, see
[GitHub boards](board-github.md) and [GitHub project boards](board-github-projects.md).

1. Create `<ID>.md` in `frame/`, or in `backlog/` to park it.
2. Write plain markdown, with the title as the first `# ` line:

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

| Line | What it means |
|---|---|
| `parked:` | the folder where the run stopped. The loop writes it |
| `actionNeeded:` | what the loop needs from you. Remove the line to say "ready again" |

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

## Your actions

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

## Run it

1. Start the loop:

   ```sh
   sherpa loop <project>            # one pass, wait 300 s, repeat
   sherpa loop <project> --every 60 # wait 60 s between passes instead
   sherpa loop <project> --once     # one pass, then exit
   ```

   The loop starts by saying which board and code it works on and how it will behave. After that,
   each pass says what it is doing, and before each wait when the next pass starts. All of this is on
   stderr; stdout holds only the `TICKET` lines.

   ```text
   sherpa <version>: looping My App (myapp)
     board   local, /home/me/.config/sherpa/inventory/myapp
     code    /home/me/work/myapp
     stages  analyze, implement, shape, frame (in this order)
     passes  every 300 s, Ctrl-C to stop

   14:02:11 myapp: looking for queued tickets

   14:02:11 myapp: T-7: picked up for implement
   14:02:14 myapp: T-7: implement running in /home/me/work/T-7
   14:31:35 myapp: T-7: implement finished after 29m24s, waiting on you (review)
   TICKET myapp/T-7 implement: gate

   14:31:35 myapp: pass finished: 1 run, 0 failed
   14:31:35 myapp: next pass at 14:36:35
   ```

   On a GitHub board the `board` line has the repository URL (and the project URL) instead of a
   folder. With `repository.command`, the `code` line names the setting; the command is not run.

   An empty line on stderr comes before and after the lines of each ticket that was picked up.

   A ticket can also be `skipped` (on a GitHub board, for example, when another machine has it) or
   `failed`, with the reason when the pass has one. An empty pass says `nothing queued`.

2. See where each ticket is:

   ```sh
   sherpa board <project>           # print the board (a local board also refreshes board.md)
   ```

- Ctrl-C stops the loop and the agent it started. A TERM signal does the same.
- Run one loop per project. A [GitHub board](board-github.md) can have one per machine, on several
  machines. If a pass finds the lock held by another pass, the loop stops with
  `another loop holds <project>` (exit 3).
- A pass with a failed ticket does not stop the loop; it keeps going. Exit 2 (bad `tools`,
  `agent` or `backend`, unknown project, bad usage) does stop it. See all
  [exit codes](board-reference.md#exit-codes).

The board groups tickets like this:

| Group | Tickets in it |
|---|---|
| **Waiting on you** | they need your action |
| **Agent running** | their pass is running |
| **Queued for agent** | the next pass runs them |
| **Backlog** | parked in `backlog/` |
| **Done** | finished |
| **Needs fixing** | broken: a bad ID, one ID in two folders, broken front matter, or an unknown `actionNeeded:` value |

## Fix a stuck ticket

This is for a local board. For issues, see [Stuck issues](board-github.md#stuck-issues) and
[A card that does not run](board-github-projects.md#a-card-that-does-not-run).

- **The run failed.** On a local board, a failed run writes `## Last run` (the reason, the exit code,
  the last 20 lines of stderr, and stdout) and sets `actionNeeded: fix`. What to do is in the `fix`
  row of [Your actions](#your-actions).
- **The output was not written.** On a local board, if the output cannot be written (broken markers,
  bad YAML), it is saved as `<ID>.lost-output.txt` in the ticket's folder, and the ticket gets
  `actionNeeded: fix`.
- **The ticket is under Needs fixing.** It is broken. The causes are in the table under
  [Run it](#run-it).
