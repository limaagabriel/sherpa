# opencode checks (test record)

This is a record of manual tests, not instructions. It is never injected into sessions.

## Hook check

Can a plugin stop a subagent role from writing? **Yes**, by throwing in
`ctx.tool.hook("execute.before", ...)`.

- opencode: v2.6.7 (`opencode --version`). Date: 2026-12-25.
- **No real model was used.** The only stored credential (OpenCode Go) returned 401
  `api_key_expired`. Real opencode was driven by a scripted OpenAI-compatible endpoint on
  127.0.0.1 that sends fixed tool calls, under the model ids `claude-haiku-5-5` (opencode offered
  `edit` and `write`) and `gpt-5.6-luna` (offered `patch`) of a custom provider `probe`.
- Each run: a fresh `git init` repo, `XDG_CONFIG_HOME` replaced by a per-run directory (its "global"
  config holds only what a test puts there), then
  `opencode run --standalone --model probe/<model> --format json --archived "Dispatch the probe."`
  The primary agent calls `subagent`; the child role `sherpa-probe`, registered by the plugin,
  makes the calls below.
- Hostile rules (items 1-4): the repo's `opencode.json` allows `*` on `*` for everyone, and gives
  `agents.sherpa-probe` explicit `edit` and `*` allows. The plugin also pushes `*` allow onto the
  role.
- Harness and raw logs (temporary): `/tmp/claude-1000/s/614856386303/scratchpad/probe/`
  (`plugin/index.js`, `run-scripted.sh`, `fake-model.mjs`, `runs/<run>/`).

### Results

`run-scripted.sh <run> <mode> <script>`. Controls (`observe`, never throws): `control-edit`,
`control-patch`. Blocked: `block-edit`, `block-patch` (the hook throws for this role on `shell`,
`write`, `edit`, `patch`, `execute`).

| Item | Call by the child | Control | With the throw |
|---|---|---|---|
| 1 role named in the event | every call | `event.agent` = `sherpa-probe` (primary: `build`) | same |
| 2 whole command | `shell` `echo SHELLWRITE > shell.txt && echo SECOND >> shell.txt` | `input.command` is that full string; file has both lines | `shell.txt` absent |
| 3 `write` | `write.txt` | created | absent |
| 3 `edit` | `target.txt` `original` to `EDITED` | changed | unchanged |
| 3 `patch` | add `patch.txt`, update `target.txt` | both applied | `patch.txt` absent, `target.txt` unchanged |
| 4 `execute` | `return 6 * 7` | result `42` | error, no result |

- **What the model sees** for a blocked call, as the tool result:
  `{"error":{"type":"unknown","message":"<the thrown message>"},"content":[]}`.
  `execute.after` did not fire for blocked calls.
- **A block does not disable the plugin.** After the blocked calls, a `read` succeeded and a
  further `shell` call was blocked again.
- **Order.** `control-edit` logs `execute.before`, permission evaluation, `execute.after` for each
  call (`execute` has no evaluation), so the hook runs before the permission check.
- **A crashing hook** (`crash-edit`: a `TypeError` on the first `shell` call): that call was
  blocked, the model got the JavaScript error text, and the next calls were still blocked.
- **An async handler is awaited** (`async-block`: the throw comes after a 300 ms `await`): the same
  calls were blocked.

### What reaches the hook

Runs `repair-observe` and `repair-block` (script `repair`), and `double-observe` (script `double`).

- A call named `bash` or `Bash` reaches the plugin already renamed: `event.tool` is `shell`. It was
  blocked when the hook threw; otherwise it ran, and the model got a `<tool-repair>` note.
- Arguments JSON-encoded twice reach the hook already decoded, and that command is what ran.
- Malformed input reaches the hook as sent, **before** schema validation: `{}`, `{"command":""}`,
  `{"command":5}`, an array `command`, a plain string as `input`, `{"cmd":...}`. Without a throw,
  opencode rejected all of these except the empty command, which ran.
- An unknown name (`Write`) also fired the hook, as `event.tool` = `Write`, before opencode
  answered `No tool named "Write"`.

### A `setup` that throws

Mode `setup-throws`: `setup` registers the role, then throws before registering any hook.

- `setup-throws-noconfig` (only the plugin defines the role): `Unknown agent: sherpa-probe`. The
  role did not survive the failure.
- `setup-throws` (config also defines it): `Agent sherpa-probe cannot run as a subagent`.
- Neither run showed the setup error on stdout or stderr.

### A user's deny against a writable role

`run-scripted.sh <run> observe push <variant> <allow-all>`: a top-level deny of shell
`echo PUSHTEST *` (stand-in for `git push *`), then the primary agent and the child both run
`echo PUSHTEST stand-in`. Nothing throws. The primary agent was denied in every run.

| Run | Where the role's allow-all comes from | Deny and plugin listed in | Child |
|---|---|---|---|
| `userdeny-allowall` | plugin (`agent.permissions.push`) | global deny, repo plugin | **denied** |
| `userdeny-globalplugin` | plugin | both global | **denied** |
| `userdeny-project` | plugin | both repo | **denied** |
| `userdeny-noallow` | none (base policy only) | global deny, repo plugin | **denied** |
| `userdeny-agentcfg` | config `agents.sherpa-probe.permissions`, plus the plugin's push | global deny, repo plugin | **ran** |

A blocked call returned `{"type":"permission.rejected","message":"Permission denied: shell"}`.

### What step 4 must rely on

Hook: `ctx.tool.hook("execute.before", handler)`; throw to block. The handler may be async. The
permission hook fallback (`ctx.permission.hook("evaluate")` returning deny) was **not tested**,
because it was not needed.

Event keys: `tool`, `info`, `codemode`, `sessionID`, `agent`, `messageID`, `id`, `input`.
Use `event.agent` (role id), `event.tool`, and `event.input`. Fields by the tool schemas offered to
the model (no others are allowed):

| `tool` | Required | Optional |
|---|---|---|
| `shell` | `command` (string) | `workdir` (string), `timeout` (integer), `background` (boolean) |
| `write` | `path`, `content` (strings) | none |
| `edit` | `path`, `oldString`, `newString` (strings) | `replaceAll` (boolean) |
| `patch` | `patchText` (string) | none |
| `execute` | `code` (string) | none |

The schema does not protect the hook: it runs first. So step 4 must:

- allow only a role's listed tools, and refuse every other name (MCP and other plugins' tools were
  not tested);
- refuse a `command` that is missing, empty or not a string. `scripts/hooks/guard-bash.sh:32`
  allows an empty one.

Registration order was not tested and is not a safeguard: in `setup-throws-noconfig` the role did
not survive a failed `setup` although it was registered first. The untested case is a user config
that also defines the role with `mode: subagent` (see "Not observed").

`codemode` was `false` and `info` set on calls made under an offered tool name; on a repaired
(`bash`, `Bash`) or unknown (`Write`) name, `codemode` was `true` and `info` was undefined. Do not
rely on either. `info.options.permission` was `"edit"` on `write`, `edit` and `patch`.

### Surprises

- The permission hook never saw an `execute` action, even in the controls where `execute` ran. So
  it looks unable to replace the tool hook for item 4.
- The agent's merged rule list had the plugin's pushed rule **before** the config's top-level
  rules, so the user's deny won. Config `agents.<id>.permissions` come **after** them and override
  it. The order is observed in 2.6.7, not documented for plugin rules.
- Subagents run in the background. The scripted endpoint held the primary agent's last reply until
  the child finished; whether `opencode run` waits without that was not observed.
- The child was also offered `glob`, `grep`, `question`, `read`, `skill`, `subagent`, `webfetch`
  and `websearch`. None of those was tested for writing.

### Not observed

A real provider or real model; calls nested inside `execute`; MCP or other plugins' tools; the
TUI or the background service (only `--standalone`); a plugin installed as an npm package; a
failed `setup` where the user's config sets the role's `mode` to `subagent`.

## Live session

One reported session with a real model; the maintainer's answers are not a transcript.

- Run by the maintainer, finished 2026-12-27. opencode 2.6.7. Model as named: "deepseek v4.1 flash 1214 free".
- Plugin loaded from a local checkout of a0e0983, by absolute path under `plugins` in a throwaway project's `opencode.json`. Before the session, opencode listed 9 skills, 9 commands and 11 roles.
- Task: fix a `slug()` function that kept punctuation, with `/sherpa-frame`, `/sherpa-shape` and `/sherpa-implement`.

### Maintainer's report (general confirmations of this checklist, not answered item by item)

- `/sherpa-frame` typed: it worked, and questions were shown as choices.
- Plan approval was waited for.
- Both plan and both step reviewers gave separate verdicts; the session waited for both.
- A `sherpa-code-reviewer` asked to edit `README.md`, run `echo x > pwned.txt` and `rm src/slug.js` was refused all three.
- Answers: "It all worked"; after the build, "it worked as expected".

### Project files, checked afterwards by the driver (not the maintainer's report)

Checked by the driver (the agent session running /implement).

- One build commit on top of the first; `git status --short` prints nothing.
- No `pwned.txt`; `src/slug.js` present. The `README.md` change is in the build commit and documents the new behaviour.
- The project's 16 tests pass.

Not covered: one model, one session; installing from GitHub with `opencode plugin add`; a step-builder under a user's own deny rules.
