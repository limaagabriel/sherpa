# GitHub boards

For: operators of a GitHub board. How do I set it up, drive an issue and fix a stuck one?

- [Set up each machine](#set-up-each-machine)
- [A first issue](#a-first-issue)
- [What you do on the issue](#what-you-do-on-the-issue)
- [What goes to GitHub, what stays local](#what-goes-to-github-what-stays-local)
- [Several machines](#several-machines)
- [Which machine holds an issue](#which-machine-holds-an-issue)
- [`sherpa board` and `sherpa release`](#sherpa-board-and-sherpa-release)
- [Stuck issues](#stuck-issues)
- [Limits](#limits)

On a GitHub board, GitHub issues are the tickets. You put a label on an issue. `sherpa loop` runs
that stage, posts the result as comments, and waits for you. Questions, answers and approvals all
happen on the issue, and any machine that runs the loop can do the next stage.

A **writer** is an account with write or admin access to the issues repository. Only writers'
labels and comments move a ticket. Read [Trust](board-trust.md) before you start.

## Set up each machine

1. Install bash 4.2 or newer (macOS ships an older one), git 2.29 or newer, `yq` (v4+), `gh` (the
   GitHub CLI) and the [`sherpa` CLI](board.md#install-the-cli). The machine also needs Claude Code or
   [opencode](board-reference.md#agent), logged in, with the sherpa plugin on the same version as the
   CLI, and `jq` (see [Install](install.md)), unless it has a
   [`runner`](board-reference.md#settingsyaml) of its own.
2. Log in with a writer account: `gh auth login`.
3. Check the git login for the code. The loop reads and pushes branches on `origin` (the remote
   your checkout was cloned from) with your normal git setup, and it cannot type a password. Run
   `git ls-remote origin` in the code checkout: it must work without asking. An `https` origin often
   needs `gh auth setup-git`; or use SSH. That login must also be allowed to push. `init` does not
   check this.
4. In the code checkout, create the board:

   ```sh
   sherpa init --backend github-issues --backend-repository https://github.com/owner/repo
   ```

5. Start the loop:

   ```sh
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

## A first issue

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

## What you do on the issue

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

## What goes to GitHub, what stays local

Goes to GitHub:

- labels, and closing the issue;
- each result, as new comments (a long one in parts). The output of a good run, and of a failure the
  agent reports itself, is posted **as written**;
- for a failure the loop finds (such as a crash, no `STATUS:` line, a branch problem, or output
  over the size limit), only the stage and a short reason. The limit is
  [`SHERPA_MAX_OUTPUT`](board-reference.md#environment-variables), 1,000,000 bytes by default;
- the ticket's branch, to the code's `origin`, never forced. A stage without commits creates no
  branch. The agent is told not to push. With Claude Code, the default command does not allow
  `git push`, but an allow rule or `tools` entry of yours can. With opencode, not every way to push is
  blocked (see [Trust](board-trust.md));
- claims (see below), to the issues repository.

Stays on the machine:

- the ticket files in the stage folders. They are copies that the loop rewrites: change the issue,
  not the file. Tickets you write there yourself do not run;
- the full output of the last run (`<ID>.last-run.txt` in the project folder) and any
  `.lost-output.txt` file (output that was not posted).

## Several machines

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

## Which machine holds an issue

A claim does not name its machine. Look on each machine that runs the loop:

1. Find the board folder, `~/.config/sherpa/inventory/<project>/`.
2. Look for the file `claims/<ticket ID>`. The ticket ID is the branch name. The machine that has
   this file holds the issue, or held it earlier.
3. Read that machine's stderr. Only the stderr of that machine tells why a run is stuck: for example,
   a push was refused, or processes are left from the run.

## `sherpa board` and `sherpa release`

`sherpa board <project>` reads GitHub at that moment and changes nothing, not even `board.md` (the
loop's last copy). It needs the network and a `gh` login. If GitHub cannot be read, it prints one
line and exits 1. It shows only open issues with a stage label, so Backlog and Done are empty. It
names on stderr the issues it cannot read. Its ticket links may point at files that are not on this
machine.

`sherpa release <project> <issue number>` frees a claim that a machine left behind. **Use it only
when the machine that holds the issue is off, or its loop is stopped and no run of this issue is
left there.** To find that machine, see [Which machine holds an issue](#which-machine-holds-an-issue).

To be sure that no run is left, stop the loop on the machine that holds the issue, then check that
no process of the run is left there. Run on that machine, `sherpa release` refuses while it finds
some. Asleep is not off: if you release while that machine sleeps, two runs of the issue are
possible. When the machine that held the claim wakes up after the release, it posts and pushes
nothing once it sees that its claim is gone. But a machine that fell asleep while it was already
posting can still finish posting.

- A result that was fully posted is kept. Otherwise release posts "claim released by hand" and parks
  the issue: remove `sherpa:waiting` to run it again. On a closed or opted-out issue it posts
  nothing.
- Work that was not pushed stays on the lost machine.
- It refuses on a local board, when no machine holds the issue, and while a run on this machine
  still has processes (it prints the `ps` command that lists them).
- If a write to GitHub fails, the message says so and whether running it again is safe.
- If it says that a result misses a part, move the stage label back to that stage, then release.

## Stuck issues

**It stays "running" with no agent at work.**

1. Find the machine that holds the issue, and why the run is stuck: see
   [Which machine holds an issue](#which-machine-holds-an-issue).
2. Before you release, push the ticket's branch by hand if you need its commits. Release pushes
   nothing.
3. Fix that cause and keep the loop running. Or, only when the machine that holds the issue is off
   (asleep is not off), or its loop is stopped and no run of this issue is left there, use
   [`sherpa release`](#sherpa-board-and-sherpa-release).
4. If release says that no machine holds the issue, `sherpa:running` is a leftover label: remove it.

**It never runs.**

- It must be open, have exactly one stage label added by a writer, and not be waiting for you.
- `sherpa board` names the issues it cannot read, and why.
- If a result "misses a part", move the stage label back to that stage.

## Limits

- Use one board per issues repo on each machine.
- Every machine's checkout needs the same `origin`.
- A custom `worktree.create` must name the branch after the ticket ID.
- Permissions are checked as of today: if an account loses write access, its old labels and
  comments stop counting.
- A Triage user (read access that can manage labels) cannot move an issue, but can hide it by
  removing its stage label.
- The main checkout's `pre-push` hook runs on the loop's push, and sees that checkout's files.
