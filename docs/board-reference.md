# Board reference

For: operators looking something up. What can `settings.yaml` hold, and what are the commands, exit codes and environment variables?

- [settings.yaml](#settingsyaml)
  - [path and command](#path-and-command)
  - [name](#name)
  - [repository and worktree](#repository-and-worktree)
  - [tools](#tools)
  - [source](#source)
  - [runner](#runner)
  - [The command the loop runs](#the-command-the-loop-runs)
  - [agent](#agent)
- [Commands](#commands)
- [Options](#options)
- [Exit codes](#exit-codes)
- [Environment variables](#environment-variables)

## settings.yaml

The file is in the board's folder, `~/.config/sherpa/inventory/<project>/`. `init` writes it once and
never overwrites it.

`worktree.create`, `runner`, every `command` and every `source` file run arbitrary shell from this
file. Keep it yours.

| Key | What it does | Default | Example |
|---|---|---|---|
| `name` | display label ([name](#name)) | the project ID | `Liferay Portal` |
| `repository.path` | the main checkout of your repo ([path and command](#path-and-command)) | `init` writes the `path` of your checkout | `/home/you/liferay-portal` |
| `repository.command` | prints that path, instead of `path` | none | `echo "$HOME/src/my-repo"` |
| `worktree.pattern.path` | where each ticket's worktree goes ([worktree](#repository-and-worktree)) | `init` writes `<repo parent>/<project>-worktrees/$TICKET_ID` | `~/lp-worktrees/$TICKET_ID` |
| `worktree.pattern.command` | prints that path, instead of `path` | none | `lp worktree path "$TICKET_ID"` |
| `worktree.create` | the command that makes the worktree | `git worktree add -b "$TICKET_ID" "$TICKET_WORKTREE"` | `lp worktree add "$TICKET_ID"` |
| `agent` | who runs a stage: `claude` or `opencode` ([agent](#agent)) | `claude` | `opencode` |
| `tools` | extra commands the headless Claude Code agent may run ([tools](#tools)) | `[]` | `[Bash(npm test:*)]` |
| `source` | files sourced before each shell command ([source](#source)) | none | `~/.local/share/lp/lp.sh` |
| `runner` | replaces the whole default command ([runner](#runner)) | none: the [default command](#the-command-the-loop-runs) runs | `~/bin/my-runner` |
| `backend.type` | where the tickets live: `local`, `github-issues` or `github-projects` | `local` (no `backend` key means the same) | `github-issues` |
| `backend.repository` | the GitHub repository whose issues are the tickets (both GitHub types) | none | `https://github.com/owner/repo` |
| `backend.project` | the GitHub project whose columns are the stages (`github-projects` only) | none | `https://github.com/users/you/projects/1` |

`init` writes `type: local` unless you ask for another. For `type: github-issues`, see
[GitHub boards](board-github.md). For `type: github-projects`, see
[GitHub project boards](board-github-projects.md).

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

### path and command

`repository` and `worktree.pattern` are maps, and each needs **exactly one** of `path` or `command`
(neither, both, or a plain value such as `repository: /x` stops the ticket with
`<key> needs exactly one of path or command`). `init` writes the `path` form and shows the
`command` form as a comment.

| Form | How it is read |
|---|---|
| `path:` | It is expanded: a leading `~` and any `$NAME` or `${NAME}` from the loop's environment (`$TICKET_ID` is the ticket ID). Nothing is run, and an unset variable stops the ticket with an error. After expansion it must be an absolute path. |
| `command:` | It runs via `bash -c` with `TICKET_ID` exported and stdin empty. It must print exactly one non-empty line, an absolute path (a trailing newline is fine). The output is used as written: nothing in it is expanded or run. A non-zero exit, no output or several lines stops the ticket. Use it when your tooling owns the layout. |

When the worktree cannot be prepared, the last 20 lines of stderr are in the failed-run report:
`## Last run` on a local board, `<ID>.last-run.txt` on a GitHub board. On a GitHub board, the loop
also runs `repository.command` outside that step, and then its stderr can show in the loop's own
output.

### name

`name:` (optional) is a display label, such as `Liferay Portal`. It heads `board.md` and shows in
the loop's introduction (`sherpa <version>: looping Liferay Portal (liferay)`). The folder name stays the ID,
used in paths and `TICKET` lines. Without a one-line text value, the ID is shown. `init` writes
`name: <project>`.

### repository and worktree

- `repository` is the main checkout of your repo. Its `command` runs in `$HOME`.
- `worktree.pattern` is where each ticket's worktree goes. Its `command` runs in `repository`. A
  folder that already exists there must be a separate worktree root of `repository` (not the main
  checkout, not a subfolder); otherwise the ticket fails with
  `<path> is not a git worktree of <repository>`. The same check runs after `create:`.
- `worktree.create` (optional) runs in `repository`, with `TICKET_ID` and `TICKET_WORKTREE` (the
  resolved path) set. It must create the folder that the pattern names.

### tools

`tools:` (optional) is a list of extra commands the headless Claude Code agent may run, added to the
default `--allowedTools` (see [the command](#the-command-the-loop-runs)). Each entry is one line of text; a
value that is not a list, or an entry with a line break, stops the pass with exit 2. `init` writes
`tools: []`.

Rules for `tools`:

- Add your build and test commands, for example `Bash(npm test:*)`.
- Never allow `git push`.
- Never use a full permission bypass.

### source

`source:` (optional) is a file, or a list of files, that is sourced before every shell command in
`settings.yaml`, so a shell function such as `lp` works without repeating `source … &&` each time.

- Each entry expands like `path` (`~`, `$NAME`, `${NAME}`, with `TICKET_ID` set; nothing is run).
  Use absolute paths or `~`.
- The files are sourced in order, in the same shell as the command, before `repository.command`,
  `worktree.pattern.command`, `worktree.create` (or the default `git worktree add`) and `runner`.
  They are not sourced before the default command (`claude -p` or `opencode run`).
- Anything a file prints goes to stderr, never to a command's output, so it cannot break a path or
  the `STATUS:` line.
- A missing file, or one whose sourcing fails, stops the ticket with
  `settings.yaml: source <file> failed`; a value that is not a file or a list of one-line files
  stops it too.
- Because the files run in the command's own shell, a `set -e`, `set -u` or `trap` in one of them
  applies to the command.

### runner

`runner:` (optional) replaces the whole default command. It runs via `bash -c` in the ticket's
worktree with `TICKET_STAGE` and `TICKET_FILE` set (see
[Environment variables](#environment-variables)), and `tools` is then ignored. It must print the
`STATUS:` line.

Only the default commands are tested: `claude -p`, and `opencode run` with [`agent`](#agent). For
opencode, set `agent` and not a `runner`. For Codex CLI or pi, set a `runner`; it works if it reads
`TICKET_STAGE` and `TICKET_FILE`, follows `protocols/unattended.md`, and prints the `STATUS:` line.
That path is untested.

### The command the loop runs

Without `runner`, and with `agent: claude` (the default), the loop runs this command in the ticket's
worktree (it is run directly, not through a shell, so a `tools` entry is never read as shell code).
`<stage>` is `frame`, `shape`, `implement` or `analyze`. For opencode, see [agent](#agent).

```sh
claude -p "/sherpa:<stage> --unattended \"<ticket file>\"" --permission-mode acceptEdits --add-dir "<folder of the ticket file>" --allowedTools "Read,Grep,Glob,Edit,Write,Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(git add:*),Bash(git commit:*),<each tools entry>"
```

| Flag | What it does |
|---|---|
| `--unattended` | makes the skill follow `protocols/unattended.md`: no questions, and it stops at each gate |
| `--permission-mode acceptEdits` | lets the agent edit files, and run `mkdir`, `touch`, `rm`, `rmdir`, `mv`, `cp` and `sed`, without asking, inside the worktree, the ticket's folder and any `additionalDirectories` in your Claude Code settings |
| `--add-dir` | gives the agent the ticket's stage folder |
| `--allowedTools` | lists the tools that run without asking. A headless run cannot answer a prompt, so a command you do not list may fail. Add yours with `tools:`. Claude Code settings can allow more: see [Trust](board-trust.md) |

If you write your own `runner`, keep the prompt first. `--add-dir` and `--allowedTools` take every
argument after them.

### agent

`agent:` (optional) says who runs a stage: `claude` (the default) or `opencode`. Any other value
stops the pass with exit 2. A `runner` wins over `agent`, which is then ignored.

`agent: opencode` needs `jq`, and opencode, logged in, with the [sherpa plugin](install.md#opencode).
Without `jq`, the pass stops with exit 2. The agent runs with **no command limits**: read
[Trust](board-trust.md) first.

The loop runs this command in the ticket's worktree. `<stage>` and `<ticket file>` are as above:

```sh
env 'OPENCODE_CONFIG_CONTENT={"permissions":[{"action":"shell","resource":"git push *","effect":"deny"}]}' \
  opencode run --standalone --archived --auto --format json \
  "Load the \`sherpa-<stage>\` skill with the skill tool and follow it.

Arguments: --unattended \"<ticket file>\""
```

| Part | What it does |
|---|---|
| `OPENCODE_CONFIG_CONTENT` | denies `git push *`. The loop sets it itself, and replaces a value you had set |
| `--auto` | approves everything that is not denied |
| `--format json` | lets the loop read the output. Only the last message counts, and only when it ended normally |
| `--standalone` | uses a private opencode server, not the background service |
| `--archived` | keeps the session out of your session list |

- The stage runs on the model set in your opencode config
  ([models](install.md#models-on-pi-and-opencode)).
- `tools` has no effect. A badly formed `tools` still stops the pass.
- There is no time limit. If your model provider hangs, the run hangs: stop it with Ctrl-C.
- When `opencode run` fails, or gives no last message that counts, the failed-run report also holds
  its last events (up to 5, each cut to 1,000 characters). They can hold tool output. They are not
  posted to the GitHub issue.
- Tested with opencode 2.6.7: all four stages on a local board, with one small ticket and a free
  model. GitHub boards were tested only with a fake opencode.

## Commands

| Command | What it does | Exit codes |
|---|---|---|
| `sherpa init` | `sherpa init [<project>]`: creates a board, or checks an existing one. On a board that exists, it keeps `settings.yaml`. It refuses a different `--backend`, `--backend-repository` or `--backend-project`. `--repository` does not change the path stored for an existing board | `0`, `1`, `2` |
| `sherpa loop` | `sherpa loop <project>`: runs the queued tickets, pass after pass | `0`, `1`, `2`, `3`, `130`, `143` |
| `sherpa board` | `sherpa board <project>`: prints the board | `0`, `1`, `2` |
| `sherpa release` | `sherpa release <project> <issue number>`: frees a claimed issue of a GitHub board. Read [when it is safe](board-github.md#sherpa-board-and-sherpa-release) first | `0`, `1`, `2` |
| `sherpa help` | prints the usage lines, then `docs:` with the path of `docs/board.md` in the folder sherpa is installed in | `0` |

## Options

| Option | Command | What it does | Default |
|---|---|---|---|
| `--repository` | `init` | the path of your code checkout; `init` uses its main worktree | the folder you are in |
| `--backend` | `init` | `local`, `github-issues` or `github-projects` | `local` |
| `--backend-repository` | `init` | the https URL of the GitHub repository that holds the issues, without a login or token. Needed for both GitHub types, refused for `local` | none |
| `--backend-project` | `init` | the URL of an existing GitHub project (`github-projects` only), without `/views/<number>` | none: `init` creates a project |
| `--once` | `loop` | makes one pass, then exits | off |
| `--every` | `loop` | seconds to wait between passes, a positive whole number | `300` |
| `--help` | `sherpa` alone | same as `sherpa help` | |
| `-h` | `sherpa` alone | same as `sherpa help` | |

## Exit codes

| Exit code | `sherpa loop` | `init`, `board`, `release`, `help` |
|---|---|---|
| `0` | with `--once`: the pass finished and no ticket failed | success |
| `1` | with `--once`: a ticket failed, or the GitHub issues could not be read. Without `--once`, the loop goes on | refused or failed, with the reason on stderr. For example an unknown project; for `board`, also a non-local backend in `settings.yaml` that cannot be used |
| `2` | bad usage, unknown project, bad `tools`, `agent` or `backend`, or `agent: opencode` without `jq`. The loop stops | bad usage, such as an unknown option, or an issue number that is not a number |
| `3` | another pass holds the project's lock: it prints `another loop holds <project>` and stops | not used |
| `130` | stopped by Ctrl-C | not used |
| `143` | stopped by a TERM signal | not used |

## Environment variables

You can set these:

| Variable | What it does | Default |
|---|---|---|
| `SHERPA_CONFIG_DIR` | replaces `~/.config/sherpa`; boards are in its `inventory/` folder. It moves [packs](../packs/README.md#where-configs-live) too | not set |
| `XDG_CONFIG_HOME` | replaces `~/.config` when `SHERPA_CONFIG_DIR` is not set | `~/.config` |
| `SHERPA_MAX_OUTPUT` | the most bytes of a run's stdout that are kept; longer output is cut, with a note. On a GitHub board, a cut output counts as a failed run | `1000000` |
| `SHERPA_SCRIPTS` | for sherpa's own tests: another folder with the board's scripts | `<install folder>/scripts` |

Sherpa sets these for a ticket run:

| Variable | What it holds | Who gets it |
|---|---|---|
| `TICKET_ID` | the ticket ID | `repository.command`, `worktree.pattern.command`, `worktree.create`. `path` and `source` entries can use `$TICKET_ID` |
| `TICKET_WORKTREE` | the resolved worktree path | `worktree.create` |
| `TICKET_STAGE` | `frame`, `shape`, `implement` or `analyze` | `runner` and the default command |
| `TICKET_FILE` | the ticket file's absolute path | `runner` and the default command |
