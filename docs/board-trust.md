# Trust

For: anyone about to start a loop. What can the unattended agent do, and who can start it?

- **Use the loop only on private repos where you trust everyone who can write to them. It is not a
  sandbox.** This holds for Claude Code and for opencode. The agent reads your repo.
- `runner`, `worktree.create`, `repository.command` and `worktree.pattern.command` run shell from
  `settings.yaml`. The `source` files run shell too: they are sourced before each of these commands,
  and before the default `git worktree add`.
- Without `runner`, the loop runs exactly the command shown for
  [Claude Code](board-reference.md#the-command-the-loop-runs) or
  [opencode](board-reference.md#agent). Read it once before you start the loop.
- The unattended agent can edit any file in its worktree, including hook scripts that `git commit`
  runs. Review the code at the `review` gate.
- `## Last run`, `.last-run.txt` and `.lost-output.txt` files can hold secrets from stderr or
  stdout. Do not share a ticket as it is.
- Agent output is model text. Read it before you approve.

These points are about Claude Code only (the default `agent`):

- `tools` widens what the unattended agent may run.
- The default command does not confine the agent to its worktree. In one test with claude 2.1.358
  and the loop's flags, the `Write` tool and `git show --output=` wrote files outside it.
- Claude Code's own allow rules apply too. They add to the command's `--allowedTools` and your
  `tools`. They come from your settings, including those saved for this repo. The allow rules in the
  repo's `.claude/settings.json` count once you have accepted Claude Code's trust question for the
  repo (a worktree counts as its main checkout). A deny rule always wins. Check these rules before
  you start the loop: `/permissions` in Claude Code lists each rule and the file it comes from. A
  rule that allows `git push` lets the agent push. This is from the Claude Code docs on
  [permissions](https://code.claude.com/docs/en/permissions); we did not test it.
- Some of the repo's files also apply with no prompt, even in a folder you never trusted. Read the
  whole `.claude/` folder and `.mcp.json` before you start the loop.
  - Its settings can run hooks (commands that run on their own) and helper commands.
  - Its settings can set environment variables.
  - A skill in it can run hooks and pre-approve tools (let them run without asking).
  - Its `.mcp.json` connects MCP servers (add-ons that give the agent more tools).

  This is from the Claude Code docs on
  [what runs before you trust a folder](https://code.claude.com/docs/en/permissions#what-runs-before-you-trust-a-folder);
  we did not test it.
- Your own user-level hooks and MCP servers load too. This is from the Claude Code docs on
  [headless runs](https://code.claude.com/docs/en/headless); we did not test it.

With [`agent: opencode`](board-reference.md#agent), the agent does **not** have Claude Code's limits:

- **Everything that is not denied is approved**, so the agent can run any command as you, with your
  logins. There is no list of allowed commands: `tools` has no effect.
- A deny in your global opencode config holds, unless the repo's `opencode.json` allows the command,
  or a rule on an agent (`agents.<name>.permissions`, in your config or the repo's) does.
- The loop denies the plain `git push` command. Other ways to push are not blocked, and a rule on an
  agent can override this deny too.
- The repo's `.opencode/` plugins run when a stage starts. Its root `opencode.json` (or `.jsonc`) can
  also load plugins and set rules. The agent can edit both, so read both before you start the loop,
  and before you queue the next stage.

On a [GitHub board](board-github.md) there is more:

- **Every account with write access to the issues repository can start the agent** on each machine
  that runs the loop, and its branches are pushed to the code's `origin` with that machine's login.
  The two repositories can have different people.
- **Labelling an outsider's issue approves its raw text**, for an agent that can edit, commit and run
  commands: with Claude Code, what `tools` and your Claude Code allow rules allow; with opencode, any
  command that is not denied. A test command runs code that the agent just wrote, as your user and
  with your logins. That text can hold instructions that GitHub does not show on the page, such as
  HTML comments. Click Edit on the issue to see it. Reload the page just before you label: an edit
  made before the label counts as approved. Every stage label you add approves the title and body as
  they are then, so check again each time. Opening your own issue is safer.
- An agent that can call `gh` with your login (on opencode it can, unless a deny rule stops it) can
  add stage labels, which count as a writer's. So it could start work on another issue, or approve its
  own next stage with a call that runs after the stage ends (during the run, `sherpa:waiting` wins).
- **The output of a good run, and of a failure the agent reports itself, is posted as written.** If
  it holds a secret, everyone who can read the issue sees it.
- **CI can run on a pushed ticket branch before anyone reviewed it**, including CI files that the
  agent changed.
- Pushing a ticket branch publishes every commit under it. A worktree created from unpushed commits
  publishes those too, with its first stage commit. The default `worktree.create` branches from the
  main checkout's HEAD, so keep the main checkout on a pushed commit.
- The push rule is not a sandbox: an agent that edits the repo's shared `.git/config` can change
  what the loop's push runs.

A [GitHub project board](board-github-projects.md) has all of the above, and:

- **Dragging a card into a stage column approves the issue's raw text** (title and body), as adding
  a stage label does.
- A script or a GitHub Action that uses a writer's own token counts as that writer.
- **Code that the agent writes and that then runs as you** (a git hook, or a test command in
  `tools`) can call `gh` with your login and move cards, so it could approve its own next stage. A
  `runner`, a `tools` entry or an allow rule that lets the agent call `gh` makes that direct. On an
  opencode board, the agent can call `gh` directly unless a deny rule stops it. After `init`, give
  the loop's login read-only access to projects:

  ```sh
  gh auth refresh -r project       # remove write access to projects
  gh auth refresh -s read:project  # add read access
  ```

  This removes the card-moving risk only: the login can still write to repositories.
- Access to the project and access to the repository are granted separately, so the people who
  drive the board need both. Someone with access to the project only can hide a ticket, leave it
  idle, lose a run's result or stop the whole board (by renaming a column), but cannot start a stage.
