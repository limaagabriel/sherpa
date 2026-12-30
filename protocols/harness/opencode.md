# sherpa under opencode

## Names

For sherpa's own skills and roles only, `/x`, `sherpa:x` and a bare role name `x` mean `sherpa-x`, as in
`sherpa-frame`, `/sherpa-frame` and `sherpa-code-reviewer`. Keep any other name, such as a pack's skill.

## Tools

- `AskUserQuestion`: use `question`.
- The Agent tool, `subagent_type`: use `subagent`, with the role as `agent`.
- The Skill tool: use `skill`.
- Bash: use `shell`.
- Claude model names (`haiku`, `sonnet`, `opus`): ignore them.

## Background roles

`subagent` always runs in the background. Dispatch, end your turn, and continue only when every role
you dispatched has reported.

## Stop rules

- A missing report or verdict is not a pass.
- An unknown `sherpa-*` role means stop and tell the user. Never use a substitute agent.
- Start a fresh child each time: never pass `sessionID` to `subagent`.
- Run one `sherpa-step-builder` at a time.

## Read-only limits

Every `sherpa-*` role except `sherpa-step-builder` is read-only. It can use `read`, `grep`, `glob`,
`shell` and `write`, and nothing else. `shell` commands that change state are refused, and `write`
reaches only the handoff dir (`protocols/handoff.md`). A model that is offered `patch` instead of
`write` returns its output inline.

Known gap: the shell check is a list of patterns, not a sandbox. A command that writes without
matching one still runs, for example `git diff --output=<file>` or `python3 -c`. The same is true
under Claude Code.

A `sherpa-*` role that is not defined gets only `read`, `grep` and `glob`. A call with no agent is
refused, for every agent. If a future opencode changes this, tools get blocked: update or remove sherpa.

## Unattended runs

`--unattended` works: follow `protocols/unattended.md`. Never call `question` in such a run. Ending a
turn to wait for roles does not end the run. Only the last message is read: put the `STATUS` line there.
