# sherpa under opencode

## Read-only limits

Every `sherpa-*` role except `sherpa-step-builder` is read-only. It can use `read`, `grep`, `glob`,
`shell` and `write`, and nothing else. `shell` commands that change state are refused, and `write`
reaches only the handoff dir (`protocols/handoff.md`). A model that is offered `patch` instead of
`write` returns its output inline.

Known gap: the shell check is a list of patterns, not a sandbox. A command that writes without
matching one still runs, for example `git diff --output=<file>` or `python3 -c`. The same is true
under Claude Code.
