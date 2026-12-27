# pi subagent roles

These eleven `*.md` files are sherpa's roles as **pi-subagents agents**. The
package manifest declares `pi.subagents.agents: ["./.pi/agents"]`, so
pi-subagents **auto-registers** them on load — no manual copy or symlink. Each
shim is a thin pointer: its body resolves the sherpa package root and reads the
canonical role from `<root>/agents/<name>.md`, mirroring the `.codex/agents/*.toml`
shims. No role body is duplicated here.

## pi-subagents requirement and degradation

pi-subagents is **required for full-fidelity multi-agent operation** — the
dispatcher resolves these named roles through it. When pi-subagents is absent,
degrade gracefully, mirroring superpowers: run the role's work inline in the main
thread, or state the gap plainly. **Never fabricate dispatch** — do not claim a
subagent ran when none did.

## Roles

Each shim points at its canonical `agents/<name>.md`.

| Role | Canonical body | tools |
|---|---|---|
| frame-reviewer | `agents/frame-reviewer.md` | read, grep, find, ls, bash, write |
| structure-reviewer | `agents/structure-reviewer.md` | read, grep, find, ls, bash, write |
| engineering-reviewer | `agents/engineering-reviewer.md` | read, grep, find, ls, bash, write |
| shape-contributor | `agents/shape-contributor.md` | read, grep, find, ls, bash, write |
| shape-builder | `agents/shape-builder.md` | read, grep, find, ls, bash, write |
| step-builder | `agents/step-builder.md` | read, grep, find, ls, bash, edit, write |
| acceptance-reviewer | `agents/acceptance-reviewer.md` | read, grep, find, ls, bash, write |
| correctness-reviewer | `agents/correctness-reviewer.md` | read, grep, find, ls, bash, write |
| codebase-explorer | `agents/codebase-explorer.md` | read, grep, find, ls, bash, write |
| code-reviewer | `agents/code-reviewer.md` | read, grep, find, ls, bash, write |
| analysis-reviewer | `agents/analysis-reviewer.md` | read, grep, find, ls, bash, write |

The `tools` column carries the write distinction: only `step-builder` holds `edit`. Every other
role holds `write` for the handoff exception alone: it may write only inside `HANDOFF` (see
`protocols/handoff.md`); pi does not enforce it, so the agent must. Among the read-only roles,
`codebase-explorer`, `shape-contributor` and `shape-builder` are workers; the rest are reviewers.
Each shim resolves
the package root via `$SHERPA_PLUGIN_ROOT` (exported
by `.pi/extensions/sherpa.ts`), else the concrete pi install roots
`~/.pi/agent/npm/node_modules/sherpa` or `~/.pi/agent/git/*/*/sherpa`.

## Model and thinking level

No shim sets a `model` or `thinking`, so a role never names a model your provider may not offer.
pi-subagents knows each role as `sherpa.<role>`, such as `sherpa.code-reviewer`; an override under
the bare name `code-reviewer` does nothing.

Model, strongest first:

1. a per-run override: `/run sherpa.code-reviewer[model=<provider>/<model>] "..."`
2. `subagents.agentOverridesByProvider.<provider>["sherpa.<role>"].model`
3. `subagents.agentOverrides["sherpa.<role>"].model`
4. `subagents.defaultModel`
5. the model of your current session

Project settings (`.pi/settings.json`) win over user settings (`~/.pi/agent/settings.json`) first.
A provider-scoped override is stronger than a plain one only inside the same file.

Thinking level, strongest first:

1. a per-run override: a `:level` suffix on the model, such as `<provider>/<model>:high`
2. a `:level` suffix on the configured model (a role override's `model`, or `subagents.defaultModel`)
3. the role override's `thinking` (provider-scoped, then plain, within one file)
4. `subagents.defaultThinking`
5. pi's own settings: the level saved for that model, else `defaultThinkingLevel`, else `medium`

Reviewers therefore think only as deeply as your own settings say. For deeper reviews, set
`subagents.defaultThinking` (it covers every subagent that sets no level, not only sherpa's) or set
`thinking` per role, in either settings file:

```json
{
  "subagents": {
    "agentOverrides": {
      "sherpa.code-reviewer": { "model": "<provider>/<model>", "thinking": "high" }
    }
  }
}
```

This order is pi-subagents' own; its `docs/models.md` is the authority.
