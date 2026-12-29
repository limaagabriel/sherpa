# GitHub project boards

For: operators of a GitHub project board. What differs from a GitHub board?

- [The columns](#the-columns)
- [Set up the project](#set-up-the-project)
- [Add a ticket](#add-a-ticket)
- [What you do on the card](#what-you-do-on-the-card)
- [A card that does not run](#a-card-that-does-not-run)
- [`sherpa board` and `sherpa release`](#sherpa-board-and-sherpa-release)
- [Limits](#limits)

Read [GitHub boards](board-github.md) first; only the differences are here. A GitHub project is
GitHub's own board of cards. On a sherpa project board, issues are still the tickets, results and
answers are comments, and claims and branches are the same.

## The columns

Give sherpa a GitHub project of its own. It has these columns: **Backlog**, **Frame**, **Shape**,
**Implement**, **Analyze** and **Done**. The column of a card is the stage of its issue. Stage
labels are ignored. `sherpa:waiting` on a card means "your turn".

## Set up the project

Where `init` creates a project or changes its columns, it needs one more permission, `project`.
On a project that already has the six columns, `init` only reads it, and so do `loop`, `board` and
`release`. GitHub documents the `read:project` permission as enough for reading.

### The first machine

1. Prepare the machine as in steps 1 to 3 of
   [Set up each machine](board-github.md#set-up-each-machine).
2. In the code checkout, add the `project` permission:

   ```sh
   gh auth refresh -s project
   ```

3. Create the board. To use a project you made, add `--backend-project <url>`: see
   [A project you made](#a-project-you-made).

   ```sh
   sherpa init --backend github-projects --backend-repository https://github.com/owner/repo
   ```

4. Read [Trust](board-trust.md).
5. [Make the login read-only on projects](#make-the-login-read-only-on-projects).
6. Start the loop:

   ```sh
   sherpa loop <project>
   ```

This `init` creates a private GitHub project named `sherpa: <project>` under the repository's owner,
links it to the repository and prints its URL. It sets the six columns, adds a board view that shows
labels, and creates the labels `sherpa:waiting` and `sherpa:running` in the repository. If a later
step fails, it prints how to run it again, so you do not get a second project.

`init` checks the same things as for a [GitHub board](board-github.md#set-up-each-machine). If a
board with the default name already exists, pick another (`sherpa init <project> …`).

### A second machine

A second machine joins the same project.

1. Prepare the machine as in steps 1 to 3 of
   [Set up each machine](board-github.md#set-up-each-machine).
2. [Make the login read-only on projects](#make-the-login-read-only-on-projects). The first command
   there matters only if that login could write to projects.
3. In the code checkout, create the board with the project's URL:

   ```sh
   sherpa init --backend github-projects --backend-repository https://github.com/owner/repo \
     --backend-project https://github.com/users/you/projects/1
   ```

4. Read [Trust](board-trust.md).
5. Start the loop there:

   ```sh
   sherpa loop <project>
   ```

### Make the login read-only on projects

Run this in the code checkout. It removes the `project` write permission and adds the read one.

```sh
gh auth refresh -r project
gh auth refresh -s read:project
```

### A project you made

Add `--backend-project <url>` to `init` (the URL without `/views/<number>`):

| The project | What `init` does |
|---|---|
| has the six columns (upper or lower case) | changes no column; your other columns stay |
| lacks one, and has no cards | makes the columns exactly these six, so it removes your other columns and names them. `Todo` becomes `Backlog` if there is no `Backlog` |
| lacks one, and has cards (drafts and archived cards count) | stops. Add the columns by hand, or use an empty project |

`init` adds its board view only when it set the columns. Otherwise, if no board view shows labels, it
tells you how to turn them on. It does not link your project to the repository, so the project does
not show under the repository's **Projects** tab unless you link it yourself.

### The extra setting

`settings.yaml` has one more key, `backend.project`:

```yaml
backend:
  type: github-projects
  repository: 'https://github.com/owner/repo'          # where the issues are
  project: 'https://github.com/users/you/projects/1'   # whose columns are the stages
```

## Add a ticket

1. Open an issue in the issues repository that says what you want.
2. Add the issue to the project.
3. Drag its card to **Frame**. The card starts in Backlog, or under "No Status" if the project's
   "Item added to project" automation is off.

The loop then posts the frame and waits for you, as in [A first issue](board-github.md#a-first-issue).

## What you do on the card

| You want to… | You do |
|---|---|
| opt an issue in | add the issue to the project, then drag its card to Frame ([Add a ticket](#add-a-ticket)) |
| approve and advance | drag the card to the next column |
| send code back | comment, then drag the card to Shape |
| stop | drag the card to Backlog, or close the issue |
| accept the last analysis | drag the card to Done, or close the issue |

The other actions (answer, change a frame or plan, retry a failed run, pause) are the same as on a
GitHub board: see [What you do on the issue](board-github.md#what-you-do-on-the-issue).

If the analysis says APPROVE, sherpa closes the issue as on a
[GitHub board](board-github.md#a-first-issue), and the "Item closed" automation moves its card to
Done.

Dragging a card into a stage column also ends a wait. The loop removes `sherpa:waiting` itself.

Sherpa never moves a card: you do, and so do GitHub's automations. Two automations of the project
keep "Done" and "closed" in step. `init` warns when one is off:

| Automation | What it does | If it is off |
|---|---|---|
| Item closed | closing an issue moves its card to Done | the card of a closed issue stays in its column |
| Auto-close issue | moving a card to Done closes its issue | the issue of a card in Done stays open |

Do not drag a card to another stage while `sherpa:running` is on it: the new stage would be parked
with the old result. If that happens, remove `sherpa:waiting` to start the new stage.

To find what waits for you:

1. Filter the project with `label:sherpa:waiting is:open`.
2. Ignore cards in Backlog or Done: dragging a card there does not remove the label.

The cards must show their labels. If they do not:

1. Open the project and choose **New view**.
2. Set its layout to **Board**.
3. Turn on **Labels** under **Fields**.
4. Save the view.

## A card that does not run

First check that the issue is open and its card has no `sherpa:waiting`: with that label it waits for
you. For a `sherpa:running` label that stays, see [Stuck issues](board-github.md#stuck-issues).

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

| Problem | What you do |
|---|---|
| **One of the six columns is renamed or missing.** | Restore its name. |
| **Your `gh` login cannot see a card in one of those four stage columns**, for example an issue of a private repository. | Move the card out of the stage columns, or give the login access. |

## `sherpa board` and `sherpa release`

Both work as on a [GitHub board](board-github.md#sherpa-board-and-sherpa-release). `board` shows the
open issues whose card is in a stage column. `release` posts its notice for the stage that was
running, even if the card has moved since. If that card does not count, `release` says how to move
it. If you had moved it to Backlog or Done, nothing is posted. If `release` says that a result misses
a part, move the card back to that column, then run it again.

## Limits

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
