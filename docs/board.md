# Inventory: the ticket board

For: anyone who runs a ticket board. What is a board, how do I set one up, and how do I drive a local one?

- [Install the CLI](#install-the-cli)
- [Set up a project](#set-up-a-project)
- [Write a ticket](#write-a-ticket)
- [Your actions](#your-actions)
- [Run it](#run-it)

The inventory is a ticket board for one project, any git repository. `sherpa loop <project>` runs
each queued ticket's next stage headless (no one is there to answer prompts) in a fresh session. It
runs inside the ticket's own git worktree, a second checkout of your repo. Each run stops at the next
human gate and hands the ticket back to you.

There are three kinds of board:

- **local** (the default): each ticket is a markdown file, and its folder shows its stage. You drive
  it by moving files and deleting one line.
- **[GitHub](board-github.md)**: each ticket is a GitHub issue. You drive it with labels and
  comments.
- **[GitHub project](board-github-projects.md)**: each ticket is a GitHub issue. You drive it by
  dragging its card, and with comments.

Read [Trust](board-trust.md) before you start a loop. For `settings.yaml` and the command the loop
runs, see the [reference](board-reference.md).

## Install the CLI

The `sherpa` command is separate from the plugin. It needs `bash`, `git`, and `yq` (v4+). Both
kinds of GitHub board also need [`gh` and more](board-github.md#set-up-each-machine).

```sh
npm i -g github:limaagabriel/sherpa    # or, inside a clone: npm link
```

Keep the CLI on the same version as the plugin. Both must agree on the unattended protocol number
(`protocol=1` in `protocols/unattended.md`). If they differ, the ticket fails with
`plugin and CLI versions differ`, and the reason goes to `## Last run`.

- **`sherpa`** (`bin/sherpa`) — the CLI for the inventory: `init`, `loop`, `board`, and `release`.
  Each loop run follows `protocols/unattended.md`.

## Set up a project

A project is one board for one git repository. It needs no pack. Inside the repo:

```sh
sherpa init                                 # board named after the repo folder
sherpa init <project> --repository <path>   # or pick the name and the repo yourself
```

The board's ID (`<project>`) is just a name you pick: letters, digits, `.`, `_` and `-`. It defaults
to the folder name of the repository's main worktree; if that is not a valid name, `init` asks you to
pass one. If the worktree has a sherpa pack (see [Project packs](../packs/README.md)), the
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

## Write a ticket

This section and [Your actions](#your-actions) are for a local board. For issues, see
[GitHub boards](board-github.md) and [GitHub project boards](board-github-projects.md).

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

```sh
sherpa loop <project>            # one pass, wait 300 s, repeat
sherpa loop <project> --every 60 # wait 60 s between passes instead
sherpa loop <project> --once     # one pass, then exit
sherpa board <project>           # print the board (a local board also refreshes board.md)
```

- Ctrl-C stops the loop and the agent it started. A TERM signal does the same.
- Run one loop per project. A [GitHub board](board-github.md) can have one per machine, on several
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
