# Harness equivalences — running sherpa under pi

sherpa's skills and protocols are written in Claude Code's vocabulary (the Agent
tool, `subagent_type`, `AskUserQuestion`, model names like `haiku`/`sonnet`/`opus`).
Under **pi** read every such mention through this table. The *intent* is
identical; only the mechanism differs.

| sherpa prose says | Claude Code | pi |
|---|---|---|
| "dispatch X via the Agent tool / `subagent_type: \"X\"`" | Agent tool, that subagent type | dispatch the role **X** through pi-subagents — the `subagent` tool or `/run X` (registered from `.pi/agents/X.md`; see `.pi/agents/README.md`) |
| "fresh `Agent` call", "stateless", "never `SendMessage`" | new Agent invocation each time | dispatch a fresh pi-subagents agent each time — never resume a prior one |
| `AskUserQuestion` | structured multiple-choice tool | `ask_user_question` (rpiv) — a 1:1 structured equivalent. Only if that tool is absent, ask **one numbered free-text question** listing the options (mark the recommended one), then wait. Same batching/serialization rules as the prose. The prose walk — *found* (what turned up, in user-observable terms), *which means* (why there's a choice), *so* (the hand-off), skipped for a pure preference question — renders as ordinary prose above `ask_user_question`, exactly as under Claude Code; the free-text fallback carries that same walk, plus each option's consequence clause, recommended option first. |
| the `Skill` tool (main agent invokes a skill) | Skill tool | native pi skills — discovered via `resources_discover` (the extension registers `skills/`). Subagents have no skill tool under either harness — they `Read` the `SKILL.md` by path, unchanged. |
| model `haiku` / `sonnet` / `opus` for a subagent | Agent frontmatter `model:` | ignore the Claude model name — **no Claude model names exist under pi** — and pass no `model` or thinking level on dispatch, mechanical steps included: the role runs on the user's model (see `.pi/agents/README.md`) |
| `${CLAUDE_PLUGIN_ROOT}` in a path or hook | set by Claude Code | `$SHERPA_PLUGIN_ROOT`, exported by `.pi/extensions/sherpa.ts` (derived from `import.meta.url`). If unset, resolve the package root from its install path |

## Notes

- **Structured questions are native.** pi's `ask_user_question` (rpiv) maps onto
  `AskUserQuestion` 1:1 — use it directly. The numbered free-text fallback applies
  only when that tool is unavailable; never fabricate a choice the user didn't make.
  The prose walk (found / which means / so, skipped for a pure preference question)
  precedes either form — ordinary prose above `ask_user_question`, or above the
  numbered list in the fallback; each fallback option keeps its consequence clause,
  recommended option first.
- **Subagent dispatch needs pi-subagents.** The manifest declares
  `pi.subagents.agents: ["./.pi/agents"]`, so the roles auto-register on load —
  see `.pi/agents/README.md`. When **pi-subagents is absent**, degrade gracefully:
  run the role's work inline in the main thread, or state the gap plainly. **Never
  fabricate dispatch** — do not claim a subagent ran when none did.
- **Plugin root resolution.** Each role shim and skill path resolves the package
  root via `$SHERPA_PLUGIN_ROOT` first, else the concrete pi install roots
  (`~/.pi/agent/npm/node_modules/sherpa` or `~/.pi/agent/git/*/*/sherpa`).
  step-builder is the only writer; the other ten roles (seven reviewers plus
  codebase-explorer, shape-contributor and shape-builder) are read-only (they may write only
  inside `HANDOFF`; see `protocols/handoff.md`).
- **`HANDOFF` writes are prose-enforced.** `scripts/hooks/guard-write.sh` does not run under pi,
  so nothing stops a read-only role writing elsewhere — it must keep every `write` inside
  `HANDOFF` (`protocols/handoff.md`).
