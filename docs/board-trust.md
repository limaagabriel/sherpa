# Trust

For: anyone about to start a loop. What can the unattended agent do, and who can start it?

- `runner`, `worktree.create`, `repository.command` and `worktree.pattern.command` run shell from
  `settings.yaml`. The `source` files run shell too: they are sourced before each of these commands,
  and before the default `git worktree add`. `tools` widens what the unattended agent may run, and
  the agent reads your repo. Use only repos you trust.
- Without `runner`, the command shown under [settings](board-reference.md#settingsyaml) is exactly what runs, with exactly those
  permissions plus your `tools`. Read it once before you start the loop.
- The unattended agent can edit any file in its worktree, including hook scripts that `git commit`
  runs. Review the code at the `review` gate.
- `## Last run`, `.last-run.txt` and `.lost-output.txt` files can hold secrets from stderr or
  stdout. Do not share a ticket as it is.
- Agent output is model text. Read it before you approve.

On a [GitHub board](board-github.md) there is more:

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

A [GitHub project board](board-github-projects.md) has all of the above, and:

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
