# Install sherpa

For: anyone who sets up sherpa. What does it need, and how do I install it on my tool?

Requires `jq` and `yq` (v4+) on `PATH`. `jq` serves the SessionStart pack resolver (without it the
hook stays silent) and the read-only Bash and Write guards (without it, sherpa's read-only agents
cannot run Bash or write handoff files); without `yq` the resolver still loads but skips project packs.

## Claude Code

Sherpa is a Claude Code plugin. From inside Claude Code:

```
/plugin marketplace add limaagabriel/sherpa
/plugin install sherpa@sherpa
```

Or point at a local clone:

```
git clone https://github.com/limaagabriel/sherpa.git
/plugin marketplace add /path/to/sherpa
/plugin install sherpa@sherpa
```

Then open `/hooks`, review and **trust** sherpa's two hooks: `SessionStart` (it detects your
project pack) and `PreToolUse` (it blocks state-changing Bash, and any Write or Edit outside the per-run handoff
dir, in the read-only agents), and start a new thread. Verify with `/frame` — if the skill shows up, you're set.

## opencode

opencode v2 only. From a shell:

```sh
opencode plugin add github:limaagabriel/sherpa
```

This adds sherpa to your global opencode config. The commands start with `sherpa-`: `/sherpa-frame`,
`/sherpa-shape`, `/sherpa-implement` and so on, so read `/frame` in these docs as `/sherpa-frame`.

Known gaps:

- No unattended runs, so the [inventory](board.md) ticket loop cannot run on opencode.
- Waiting for the reviewers to report is an instruction to the model. The plugin does not enforce it.
- The shell guard for read-only agents is a list of patterns, not a sandbox (same as Claude Code).

## Models on pi and opencode

Under pi and opencode, sherpa sets no model and no thinking level for its roles, so it never asks for
a model your provider does not offer. A role runs on your current session's model unless you override
it:

- opencode: `agents.sherpa-<role>.model` in your opencode config, such as `agents.sherpa-code-reviewer.model`.
- pi: `subagents.agentOverrides["sherpa.<role>"].model`, or `subagents.defaultModel` for all subagents.
  For deeper reviews, set `subagents.defaultThinking` or a per-role `thinking`; a `:level` suffix on a
  configured model wins over both. The full order is in
  [.pi/agents/README.md](../.pi/agents/README.md#model-and-thinking-level).
