# GitHub project boards

For: operators of a GitHub project board. What differs from a GitHub board?

- [Set up the project](#set-up-the-project)
- [What you do on the card](#what-you-do-on-the-card)
- [A card that does not run](#a-card-that-does-not-run)
- [`sherpa board` and `sherpa release`](#sherpa-board-and-sherpa-release)
- [Limits](#limits)

A GitHub project is GitHub's own board of cards. A sherpa project board works like a
[GitHub board](board-github.md): issues are the tickets, results and answers are comments, and claims
and branches are the same. This page says what differs.

Give sherpa a GitHub project of its own. It has these columns: **Backlog**, **Frame**, **Shape**,
**Implement**, **Analyze** and **Done**. The column of a card is the stage of its issue. Stage
labels are ignored. `sherpa:waiting` on a card means "your turn".

## Set up the project

Prepare each machine as in steps 1 to 3 of [Set up each machine](board-github.md#set-up-each-machine). Where `init`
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

`init` checks the same things as for a [GitHub board](board-github.md#set-up-each-machine). If a board with the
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

Before you start the loop, read [Trust](board-trust.md). Now that `init` is done, remove the `project` write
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

The first command matters only if that login could write to projects. Then read [Trust](board-trust.md), and
start the loop there with `sherpa loop <project>`.

`settings.yaml` has one more key, `backend.project`:

```yaml
backend:
  type: github-projects
  repository: 'https://github.com/owner/repo'          # where the issues are
  project: 'https://github.com/users/you/projects/1'   # whose columns are the stages
```

## What you do on the card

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

As on a [GitHub board](board-github.md#a-first-issue), if the analysis says APPROVE, sherpa closes the issue, and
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

- **One of the six columns is renamed or missing.** Restore its name.
- **Your `gh` login cannot see a card in one of those four stage columns**, for example an issue of a
  private repository. Move the card out of the stage columns, or give the login access.

## `sherpa board` and `sherpa release`

Both work as on a [GitHub board](board-github.md#sherpa-board-and-sherpa-release). `board` shows the open issues
whose card is in a stage column. `release` posts its notice for the stage that was running, even if
the card has moved since. If that card does not count, `release` says how to move it. If you had
moved it to Backlog or Done, nothing is posted. If `release` says that a result misses a part, move
the card back to that column, then run it again.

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
