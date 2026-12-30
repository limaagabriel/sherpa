# Install sherpa

For: anyone who sets up sherpa. What does it need, and how do I install it on my tool?

- [Install what sherpa needs](#install-what-sherpa-needs)
- [Claude Code](#claude-code)
- [Codex](#codex)
- [pi](#pi)
- [opencode](#opencode)
- [Models on pi and opencode](#models-on-pi-and-opencode)
- [The `sherpa` command](#the-sherpa-command)

We tested the shell commands below with sherpa 0.47.0, each tool in an empty config folder. We did not
run a session with a model. So what happens inside a session, such as running a skill, is not tested.

## Install what sherpa needs

Install `jq` and `yq` first. Your shell must be able to find them (they must be on your `PATH`).

| Program | Sherpa uses it to | Without it |
|---|---|---|
| `jq` | load the sherpa guide and your pack when a session starts, and guard the read-only roles | The guide and your pack do not load. On Claude Code and opencode, a read-only role cannot run any shell command, and cannot write the file that hands back its result. |
| `yq` (v4 or newer) | read packs, guardrails and ticket files | The guide still loads, but project packs are skipped. pi and opencode show no warning about this. Guardrails and the `sherpa` command do not work. |

## Claude Code

Tested with Claude Code 2.1.358. Run these in your shell.

First [install what sherpa needs](#install-what-sherpa-needs): `jq` and `yq` (v4 or newer).

1. Add the sherpa marketplace (the list Claude Code installs from):

   ```sh
   claude plugin marketplace add limaagabriel/sherpa
   ```

2. Install the plugin:

   ```sh
   claude plugin install sherpa@sherpa
   ```

3. Start a new Claude Code session.

To install from a local clone instead:

1. Clone the repository:

   ```sh
   git clone https://github.com/limaagabriel/sherpa.git
   ```

2. Add the clone as a marketplace:

   ```sh
   claude plugin marketplace add /path/to/sherpa
   ```

3. Install the plugin:

   ```sh
   claude plugin install sherpa@sherpa
   ```

4. Start a new Claude Code session.

Keep the clone: Claude Code reads the plugin from that folder.

Inside Claude Code, you can also type `/plugin marketplace add limaagabriel/sherpa` and then
`/plugin install sherpa@sherpa`. Not verified: we tested only the shell commands.

Sherpa adds two hooks (scripts that Claude Code runs on its own): `SessionStart` detects your project
pack, and `PreToolUse` blocks state-changing Bash, and any Write or Edit outside the per-run handoff
folder, in the read-only roles. You have no hook to trust here: the `/hooks` menu is read-only.

**Check it works**

1. Run `claude plugin list`. It shows `sherpa@sherpa` as enabled.
2. Run `claude plugin details sherpa@sherpa`. It lists the skills, the roles (under "Agents") and the
   two hooks.
3. In a session, type `/frame`. The skill should show up.

**Known gaps**

- The shell guard for read-only roles is a list of patterns, not a sandbox.

## Codex

Tested with Codex CLI 0.180.0. Codex needs one extra part: a plugin cannot give it sherpa's roles, so
you copy them yourself.

First [install what sherpa needs](#install-what-sherpa-needs): `jq` and `yq` (v4 or newer).

1. Add the sherpa marketplace:

   ```sh
   codex plugin marketplace add limaagabriel/sherpa
   ```

2. Install the plugin. Type the full name `sherpa@sherpa`:

   ```sh
   codex plugin add sherpa@sherpa
   ```

3. Clone the repository, to get the role files:

   ```sh
   git clone https://github.com/limaagabriel/sherpa.git
   ```

4. Make the folder for your roles:

   ```sh
   mkdir -p ~/.codex/agents
   ```

5. List your role folder and sherpa's, and compare the names. `/path/to/sherpa` is the clone from
   step 3:

   ```sh
   ls ~/.codex/agents /path/to/sherpa/.codex/agents
   ```

6. Copy the role files. `cp` replaces a file with the same name in `~/.codex/agents` and does not
   ask, so first save any file of yours that step 5 showed in both lists to another folder:

   ```sh
   cp /path/to/sherpa/.codex/agents/*.toml ~/.codex/agents/
   ```

7. Start `codex`.
8. Type `/hooks`, then review and **trust** sherpa's hooks (`SessionStart` and `PreToolUse`). Codex
   skips them until you do.
9. Start a new thread.

Codex's own plugin catalog has another plugin named `sherpa` (version 1.0.1). It is a tool for a
marketing website, not this project. Check that you installed `sherpa@sherpa`.

**Check it works**

1. Run `codex plugin list`. It shows `sherpa@sherpa` as `installed, enabled`. This command can be
   slow.
2. Run `codex debug prompt-input hi`. It prints what the model would receive, without calling a
   model. Look for `sherpa:frame` (a skill) and `frame-reviewer` (a role).
3. In a thread, type `$sherpa:frame`. In these docs, read `/frame` as `$sherpa:frame`.

**Known gaps**

- The role files are copies. After you update sherpa, run `git pull` in the clone, then copy the files
  again. The copy replaces your edits to them, such as a changed model, so save those first.
- Each role names its model in its file. See [model tiers](../.codex/agents/README.md#model-tiers) if
  your plan does not offer one of them.
- On Codex, sherpa asks its multiple-choice questions as a numbered list.
- Sherpa's shell guard lets every Codex command through. Codex's read-only sandbox limits the
  read-only roles instead.
- That sandbox also blocks a read-only role from writing its handoff file, so the role returns its
  result in its reply.
- The [ticket board](board.md) loop is not tested with Codex.
- We did not test the hook trust screen or a new thread in a session.

## pi

Tested with pi 1.12.0.

First [install what sherpa needs](#install-what-sherpa-needs): `jq` and `yq` (v4 or newer).
pi shows no warning when `yq` is missing.

1. Install pi-subagents. Sherpa's roles run through it:

   ```sh
   pi install npm:pi-subagents
   ```

2. Install sherpa:

   ```sh
   pi install git:github.com/limaagabriel/sherpa
   ```

3. Start `pi`.

**Check it works**

1. Run `pi list`. It shows `npm:pi-subagents` and `git:github.com/limaagabriel/sherpa`.
2. In pi, type `/subagents-doctor`. Its count of `package` agents includes sherpa's 11 roles.
3. Type `/skill:frame`. In these docs, read `/frame` as `/skill:frame`.

**Known gaps**

- No sherpa hook guards the read-only roles on pi. "Read-only" is only an instruction to the model.
- Without pi-subagents, there are no separate roles. Sherpa then does their work in the main session,
  or says that it cannot.
- Multiple-choice questions need the `ask_user_question` tool (from rpiv), which these steps do not
  install. Without it, sherpa asks with a numbered list.
- The [ticket board](board.md) loop is not tested with pi.

## opencode

opencode v2 only. Tested with opencode 2.6.7.

First [install what sherpa needs](#install-what-sherpa-needs): `jq` and `yq` (v4 or newer).
opencode shows no warning when `yq` is missing.

1. Install the plugin. This adds sherpa to your global opencode config:

   ```sh
   opencode plugin add github:limaagabriel/sherpa
   ```

2. Start `opencode`.

**Check it works**

1. Run `opencode plugin list`. It shows `sherpa`. If it says `No plugins found`, wait a few seconds
   and run it again.
2. In opencode, type `/sherpa-frame`. The commands start with `sherpa-`: `/sherpa-frame`,
   `/sherpa-shape`, `/sherpa-implement` and so on, so read `/frame` in these docs as `/sherpa-frame`.

**Known gaps**

- Unattended runs (the [ticket board](board.md) loop) have no command limits under opencode. To turn
  them on, see [`agent`](board-reference.md#agent).
- Waiting for the reviewers to report is an instruction to the model. The plugin does not enforce it.
- The shell guard for read-only roles is a list of patterns, not a sandbox (same as Claude Code).

## Models on pi and opencode

Under pi and opencode, sherpa sets no model and no thinking level for its roles, so it never asks for
a model your provider does not offer. A role runs on your current session's model unless you override
it:

- opencode: `agents.sherpa-<role>.model` in your opencode config, such as `agents.sherpa-code-reviewer.model`.
- pi: `subagents.agentOverrides["sherpa.<role>"].model`, or `subagents.defaultModel` for all subagents.
  For deeper reviews, set `subagents.defaultThinking` or a per-role `thinking`; a `:level` suffix on a
  configured model wins over both. The full order is in
  [.pi/agents/README.md](../.pi/agents/README.md#model-and-thinking-level).

## The `sherpa` command

The [ticket board](board.md) uses a command line tool named `sherpa`. It is separate from the plugin.
To get it, follow [Install the CLI](board.md#install-the-cli).
