# Sherpa

Sherpa is a [Claude Code](https://docs.claude.com/en/docs/claude-code/overview) plugin with skills to understand a problem, plan it and build it with review.
You call the skills one at a time, and they also run under Codex CLI, pi and opencode.
An optional ticket board moves your queued tickets on while you are away, and hands each one back when it needs you.

- **Opt-in.** Sherpa offers the tools. You decide the workflow. No hook starts a workflow. Two hooks do run: one loads your pack and a short skill guide when a session starts, the other guards sherpa's read-only agents. The guide asks the model to check whether a sherpa skill fits before it acts.
- **Sherpa keeps nothing in your repo** unless you call `/persist`. This covers its own notes, frames and plans. `/implement` and `/restory` still write commits.
- **The board keeps its state outside the repo.** No skill writes to the board. A GitHub board keeps its state on GitHub, as issues, claim refs and ticket branches.
- **Your project's rules go in a "pack"**, an optional YAML file. The core stays general and knows nothing about your repo.

## Quick start

You need `jq` and `yq` (v4+). For Claude Code, in your shell, run:

```sh
claude plugin marketplace add limaagabriel/sherpa
claude plugin install sherpa@sherpa
```

Then start a new session. To check the install, see the [Claude Code steps](docs/install.md#claude-code).

Other tools:

- opencode: [install steps](docs/install.md#opencode)
- Codex CLI: [install steps](docs/install.md#codex) and [Codex roles](.codex/agents/README.md)
- pi: [install steps](docs/install.md#pi) and [pi roles](.pi/agents/README.md)

## Example run

```
/frame add rate limiting to the public API   # fuzzy → frame it first
   → scouts, asks a few questions, presents a frame
/shape                                       # five contributors, one drafted plan
   → critiques it two ways, then presents the plan, waits for your approval
/implement                                   # build them, reviewed per step
```

…or just `/implement bump the copyright year` for a one-liner.

## Find a feature

Pick the table that fits you.

### New to sherpa

| I want to… | Use | Details |
|---|---|---|
| Install sherpa on my tool | your tool's plugin command | [Claude Code](docs/install.md#claude-code), [Codex](docs/install.md#codex), [pi](docs/install.md#pi), [opencode](docs/install.md#opencode) |
| See a first run | `/frame`, `/shape`, `/implement` | [Example run](#example-run) |
| Choose a skill | the skill table | [Choose a skill](docs/skills.md#choose-a-skill) |
| Read a frame or a plan | its **Summary** and **Details** | [Reading a frame and a plan](docs/reading-plans.md) |

### Using the skills

| I want to… | Use | Details |
|---|---|---|
| Understand a problem and state it clearly | `/frame <task>` | [/frame](docs/skills.md#frame) |
| Get a reviewed step-by-step plan | `/shape <task>` | [/shape](docs/skills.md#shape) |
| Build a plan, one reviewed step at a time | `/implement <task>` | [/implement](docs/skills.md#implement) |
| Save a frame or plan and resume later | `/persist` | [/persist](docs/skills.md#persist) |
| Get a second opinion on a branch or PR | `/analyze` | [/analyze](docs/skills.md#analyze) |
| Sort PR feedback before I act on it | `/triage` | [/triage](docs/skills.md#triage) |
| Tidy my branch's commits before a PR | `/restory` | [/restory](docs/skills.md#restory) |
| Run a pack skill or a markdown file | `/invoke <name\|path> [args]` | [/invoke](docs/skills.md#invoke) |
| Add my project's rules | a pack, such as `.sherpa/project.yaml`, announced at session start | [Make a pack](packs/README.md#make-a-pack) |
| Run my own checks while it builds | guardrails: `guardrails.yaml` | [Guardrails](packs/README.md#guardrails) |
| Set my own rules for every project | the shared pack | [Shared pack](packs/README.md#shared-pack) |
| Add my own skill to a pack | a pack skill: `skills/<name>/SKILL.md` | [Pack skills](packs/README.md#pack-skills) |
| Keep my packs in another folder | `SHERPA_CONFIG_DIR` or `WORKFLOW_PACKS_DIR` | [Where configs live](packs/README.md#where-configs-live) |
| Choose models on pi and opencode | your tool's config | [Models](docs/install.md#models-on-pi-and-opencode) |

### Running a ticket board

| I want to… | Use | Details |
|---|---|---|
| Pick a kind: local, GitHub issues or GitHub project | `backend.type` | [The three kinds](docs/board.md#the-three-kinds) |
| Install the board's command | the `sherpa` CLI | [Install the CLI](docs/board.md#install-the-cli) |
| Set up a local board | `sherpa init` | [Set up a project](docs/board.md#set-up-a-project) |
| Set up a GitHub issues board | `sherpa init --backend github-issues --backend-repository <url>` | [Set up each machine](docs/board-github.md#set-up-each-machine) |
| Set up a GitHub project board | `sherpa init --backend github-projects --backend-repository <url>` | [Set up the project](docs/board-github-projects.md#set-up-the-project) |
| Add a ticket | a markdown file, or a GitHub issue | [Local](docs/board.md#write-a-ticket), [issues](docs/board-github.md#a-first-issue), [project](docs/board-github-projects.md#add-a-ticket) |
| Run the queued tickets | `sherpa loop <project>` | [Run it](docs/board.md#run-it) |
| Run a board's stages with opencode | `agent: opencode` | [agent](docs/board-reference.md#agent) |
| See where each ticket is | `sherpa board <project>` | [Run it](docs/board.md#run-it) |
| Answer, approve or retry: local | move files, delete one line | [Your actions](docs/board.md#your-actions) |
| Answer, approve or retry: GitHub issues | labels and comments | [On the issue](docs/board-github.md#what-you-do-on-the-issue) |
| Answer, approve or retry: GitHub project | drag the card, comment | [On the card](docs/board-github-projects.md#what-you-do-on-the-card) |
| Run one GitHub board on several machines | one loop per machine | [Several machines](docs/board-github.md#several-machines) |
| Free an issue held by a machine that is off | `sherpa release <project> <issue>` | [Release](docs/board-github.md#sherpa-board-and-sherpa-release) |
| Fix a stuck ticket | read why it stopped | [Local](docs/board.md#fix-a-stuck-ticket), [issues](docs/board-github.md#stuck-issues), [project](docs/board-github-projects.md#a-card-that-does-not-run) |
| Change a board setting | `settings.yaml` | [Reference](docs/board-reference.md#settingsyaml) |
| Know the risks before I start a loop | read it first | [Trust](docs/board-trust.md) |

## Layout

```
skills/        /frame, /shape, /implement, /persist, /analyze, /triage, /restory, /invoke, using-sherpa
agents/        codebase-explorer, frame-reviewer, structure-reviewer, engineering-reviewer, shape-contributor, shape-builder, step-builder, acceptance-reviewer, correctness-reviewer, code-reviewer, analysis-reviewer
protocols/harness/  Codex CLI, pi and opencode harness notes
.opencode/     the opencode plugin: agents, read-only guard, skills, commands, session context
protocols/unattended.md  rules for the headless runs the inventory loop starts (protocol=1)
docs/          user docs: install, skills, reading a plan, the ticket board
packs/         project-pack template + docs
hooks/         the SessionStart pack resolver and the read-only Bash and Write guards (scripts/hooks/guard-*.sh)
bin/           the sherpa CLI: init, loop, board, release
scripts/       helper scripts by group: pack, agents, ci (see scripts/README.md)
scripts/inventory/  the inventory: ensure-board, ensure-worktree, run, build-board, one folder per board type
```

## License

MIT
