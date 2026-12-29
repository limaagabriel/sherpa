# Board reference

For: operators looking something up. What can `settings.yaml` hold, and which command does the loop run?

## settings.yaml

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
means the same. For `type: github-issues`, see [GitHub boards](board-github.md). For
`type: github-projects`, see [GitHub project boards](board-github-projects.md).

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
