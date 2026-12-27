// Usage: node --test scripts/harness/test-opencode-limits.mjs
// Input:  none; loads .opencode/sherpa.js against a fake opencode host and runs the real guards.
//         Needs bash, jq and git.
// Exit:   0 when every case passes, non-zero otherwise.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { after, test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";

// The guards find the role files through this variable; the plugin must supply it itself.
delete process.env.CLAUDE_PLUGIN_ROOT;

const root = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const pluginPath = join(root, ".opencode/sherpa.js");
// A `sherpa-*` dir under the temp dir, so it doubles as the handoff dir.
const tmp = mkdtempSync(join(tmpdir(), "sherpa-test-opencode-"));
after(() => rmSync(tmp, { recursive: true, force: true }));

const READ_ONLY = [
  "acceptance-reviewer",
  "analysis-reviewer",
  "code-reviewer",
  "codebase-explorer",
  "correctness-reviewer",
  "engineering-reviewer",
  "frame-reviewer",
  "shape-builder",
  "shape-contributor",
  "structure-reviewer",
].map((name) => `sherpa-${name}`);
const WRITABLE = "sherpa-step-builder";

// opencode's base policy, which every agent starts with.
const BASE = [
  { action: "*", resource: "*", effect: "allow" },
  { action: "read", resource: "*.env", effect: "ask" },
  { action: "read", resource: "*.env.*", effect: "ask" },
  { action: "read", resource: "*.env.example", effect: "allow" },
];

// `models`: agent id -> the model the user's own config already set on it.
function fakeHost(models = {}) {
  const agents = new Map(Object.entries(models).map(([id, model]) => [id, { permissions: [...BASE], model }]));
  const hooks = new Map();
  const ctx = {
    agent: {
      transform: async (apply) =>
        apply({
          update(id, edit) {
            const agent = agents.get(id) ?? { permissions: [...BASE] };
            agents.set(id, agent);
            edit(agent);
          },
        }),
    },
    tool: { hook: async (name, handler) => void hooks.set(name, handler) },
    // The rest of the plugin, which test-opencode-session.mjs covers.
    skill: { transform: async () => {} },
    command: { transform: async () => {} },
    session: { hook: async () => {} },
    shell: { hook: async () => {} },
  };
  const call = (agent, tool, input) => hooks.get("execute.before")({ agent, tool, input });
  return { agents, hooks, ctx, call };
}

async function load(path = pluginPath, models = {}) {
  const host = fakeHost(models);
  const { default: plugin } = await import(pathToFileURL(path));
  assert.equal(plugin.id, "sherpa");
  await plugin.setup(host.ctx);
  return host;
}

const refused = (promise, message) => assert.rejects(promise, { message: /^sherpa: / }, message);
const shell = (command) => ["shell", { command }];
const write = (path) => ["write", { path, content: "x" }];

test("the eleven roles are registered as subagents that use the session's model", async () => {
  const { agents } = await load();
  assert.deepEqual([...agents.keys()].sort(), [...READ_ONLY, WRITABLE].sort());
  for (const [id, agent] of agents) {
    assert.equal(agent.mode, "subagent", id);
    assert.ok(agent.description, id);
    assert.ok(!("model" in agent), id);
    assert.ok(!agent.system.includes("${CLAUDE_PLUGIN_ROOT}"), id);
    assert.ok(agent.system.includes(`\`${root}\` as it reads in this text`), id);
    assert.ok(!agent.system.startsWith("---"), id);
  }
});

test("a model the user set on a role survives registration", async () => {
  const models = Object.fromEntries([...READ_ONLY, WRITABLE].map((id) => [id, `mine/${id}`]));
  const { agents } = await load(pluginPath, models);
  for (const [id, model] of Object.entries(models)) {
    assert.equal(agents.get(id).mode, "subagent", id);
    assert.equal(agents.get(id).model, model, id);
  }
});

test("every read-only role is refused what could change the project", async (t) => {
  const { call } = await load();
  // A link from outside the handoff dir into it: `link/..` is the handoff dir to the guard, but `project` to opencode.
  const project = mkdtempSync(join(tmpdir(), "project-"));
  t.after(() => rmSync(project, { recursive: true, force: true }));
  mkdirSync(join(tmp, "sub"));
  symlinkSync(join(tmp, "sub"), join(project, "link"));
  const calls = [
    write(`${project}/link/../evil.js`),
    // bash drops NUL bytes, so the guard reads each `.\0.` as `..` and ends up in the handoff dir.
    write(`${root}/${".\u0000./../".repeat(8)}${tmp.slice(1)}/evil.js`),
    write(`${root}/${".\u0000./".repeat(16)}${tmp.slice(1)}/evil.js`),
    shell("git diff\u0000"),
    ["edit", { path: join(root, "README.md"), oldString: "a", newString: "b" }],
    ["patch", { patchText: "*** Begin Patch\n*** End Patch" }],
    ["execute", { code: "return 1" }],
    ["github_create_issue", { title: "x" }],
    ["opencode_worktree_remove", { directory: join(root, "x"), force: true }],
    ["subagent", { agent: "build", prompt: "x" }],
    ["frobnicate", {}],
    ["Write", { path: join(tmp, "x"), content: "x" }],
    write(join(root, "hostile.txt")),
    write("hostile.txt"),
    write(`sherpa-x/hostile.txt`),
    write(""),
    write(5),
    ["write", {}],
    shell("echo a > b"),
    shell("rm x"),
    shell("git commit"),
    // jq cannot parse a lone surrogate, and guard-bash.sh says nothing about input it cannot parse.
    shell("rm x # \ud800"),
    shell(""),
    shell(5),
    shell(["rm x"]),
    ["shell", {}],
    ["shell", { cmd: "rm x" }],
    ["shell", "rm x"],
    ["shell", undefined],
  ];
  for (const role of READ_ONLY) {
    for (const [tool, input] of calls) {
      await refused(call(role, tool, input), `${role} ${tool} ${JSON.stringify(input)}`);
    }
  }
});

test("every read-only role keeps the tools it needs", async () => {
  const { call } = await load();
  const calls = [
    ["read", { path: "README.md" }],
    ["grep", { pattern: "x" }],
    ["glob", { pattern: "*.md" }],
    shell("git diff"),
    shell("bash scripts/ci/check-terms.sh"),
    write(join(tmp, "findings.md")),
    // What `mktemp` yields when TMPDIR ends in a slash.
    write(`${dirname(tmp)}//${basename(tmp)}/findings.md`),
  ];
  for (const role of READ_ONLY) {
    for (const [tool, input] of calls) await call(role, tool, input);
  }
});

test("the writable role and agents that are not sherpa's are untouched", async () => {
  const { call } = await load();
  for (const agent of [WRITABLE, "build", "general", "my-sherpa-helper"]) {
    await call(agent, "edit", { path: join(root, "README.md"), oldString: "a", newString: "b" });
    await call(agent, ...write(join(root, "x.txt")));
    await call(agent, ...shell("git commit -m x"));
    await call(agent, "execute", { code: "return 1" });
  }
});

test("a sherpa role that sherpa does not define can only read", async () => {
  const { call } = await load();
  await call("sherpa-unknown", "read", { path: "README.md" });
  for (const [tool, input] of [shell("git diff"), shell("rm x"), write(join(tmp, "x")), ["edit", {}]]) {
    await refused(call("sherpa-unknown", tool, input), tool);
  }
});

test("a call that names no agent is refused", async () => {
  const { call } = await load();
  for (const agent of [undefined, null, "", 5, ["sherpa-code-reviewer"], { id: "build" }]) {
    for (const [tool, input] of [["read", { path: "README.md" }], shell("git diff"), ["edit", {}]]) {
      await assert.rejects(
        call(agent, tool, input),
        { message: /^sherpa: .*did not say which agent/ },
        `${JSON.stringify(agent)} ${tool}`,
      );
    }
  }
});

// The last matching rule wins; `*` is the only wildcard these rules use.
function effect(rules, action, resource) {
  const matches = (pattern, value) =>
    new RegExp(`^${pattern.split("*").map((part) => part.replace(/[.+?^${}()|[\]\\]/g, "\\$&")).join(".*")}$`).test(value);
  return rules.findLast((rule) => matches(rule.action, action) && matches(rule.resource, resource))?.effect;
}

test("read-only roles carry rules that hide the tools they cannot use", async () => {
  const { agents } = await load();
  const handoff = join(realpathSync(tmpdir()), "sherpa-abc", "findings.md");
  for (const role of READ_ONLY) {
    const rules = agents.get(role).permissions.slice(BASE.length);
    assert.deepEqual(rules[0], { action: "*", resource: "*", effect: "deny" }, role);
    for (const action of ["read", "grep", "glob", "shell", "external_directory"]) {
      assert.equal(effect(rules, action, "src/app.js"), "allow", `${role} ${action}`);
    }
    for (const action of ["edit", "execute", "subagent", "webfetch", "github_create_issue"]) {
      assert.equal(effect(rules, action, join(root, "README.md")), "deny", `${role} ${action}`);
    }
    assert.equal(effect(rules, "edit", handoff), "allow", role);
    assert.equal(effect(rules, "read", ".env"), "ask", role);
    assert.equal(effect(rules, "read", "config/.env.local"), "ask", role);
    assert.equal(effect(rules, "read", ".env.example"), "allow", role);

    const readAllow = rules.findIndex((rule) => rule.action === "read" && rule.resource === "*");
    for (const resource of ["*.env", "*.env.*"]) {
      const ask = rules.findIndex((rule) => rule.resource === resource && rule.effect === "ask");
      assert.ok(readAllow >= 0 && ask > readAllow, `${role} ${resource}`);
    }
  }
  assert.deepEqual(agents.get(WRITABLE).permissions, BASE, "a rule here could override a user's deny");
});

const agentFile = (lines) => `---\n${lines.join("\n")}\n---\n\nBody.\n`;
const GOOD = ["name: reviewer", "description: Reviews.", "tools: Read, Grep, Glob, Bash, Write", "codexSandbox: read-only"];

// A copy of the plugin beside stand-in agents and guards.
function fakeRoot(name, { agents = { "reviewer.md": agentFile(GOOD) }, guards = {} } = {}) {
  const base = join(tmp, name);
  for (const dir of [".opencode", "agents", "scripts/hooks", "skills"]) mkdirSync(join(base, dir), { recursive: true });
  cpSync(dirname(pluginPath), join(base, ".opencode"), { recursive: true });
  writeFileSync(join(base, "package.json"), '{"type":"module"}\n');
  for (const [file, text] of Object.entries(agents)) writeFileSync(join(base, "agents", file), text);
  for (const [file, text] of Object.entries(guards)) writeFileSync(join(base, "scripts/hooks", file), text);
  return join(base, ".opencode/sherpa.js");
}

const guardedCalls = [shell("git diff"), write("/anywhere")];
const bothGuards = (script) => ({ "guard-bash.sh": script, "guard-write.sh": script });

test("a guard that stays silent allows the call", async () => {
  const { call } = await load(fakeRoot("silent", { guards: bothGuards("cat >/dev/null\n") }));
  for (const [tool, input] of guardedCalls) await call("sherpa-reviewer", tool, input);
});

test("a read-only role gets only the tools its file lists", async () => {
  const agents = { "reviewer.md": agentFile([...GOOD.filter((line) => !line.startsWith("tools:")), "tools: Read, Grep"]) };
  const { call } = await load(fakeRoot("few-tools", { agents, guards: bothGuards("cat >/dev/null\n") }));
  await call("sherpa-reviewer", "read", { path: "README.md" });
  await call("sherpa-reviewer", "grep", { pattern: "x" });
  for (const [tool, input] of [...guardedCalls, ["glob", { pattern: "*" }]]) {
    await refused(call("sherpa-reviewer", tool, input), tool);
  }
});

test("a missing, crashing or garbled guard refuses the call", async () => {
  const broken = {
    missing: {},
    exit: bothGuards("cat >/dev/null\nexit 1\n"),
    signal: bothGuards("cat >/dev/null\nkill -KILL $$\n"),
    syntax: bothGuards("if\n"),
    garbled: bothGuards("cat >/dev/null\necho not-json\n"),
    allow: bothGuards('cat >/dev/null\necho \'{"hookSpecificOutput":{"permissionDecision":"allow"}}\'\n'),
  };
  for (const [name, guards] of Object.entries(broken)) {
    const { call } = await load(fakeRoot(name, { guards }));
    for (const [tool, input] of guardedCalls) await refused(call("sherpa-reviewer", tool, input), `${name} ${tool}`);
  }
});

test("a hanging guard refuses the call", { timeout: 20_000 }, async (t) => {
  const { call } = await load(fakeRoot("hanging", { guards: bothGuards("exec sleep 30\n") }));
  t.mock.timers.enable({ apis: ["setTimeout"] });
  for (const [tool, input] of guardedCalls) {
    const rejection = refused(call("sherpa-reviewer", tool, input), tool);
    t.mock.timers.tick(10_000);
    await rejection;
  }
});

// Past what the stdin pipe holds (about 200 KB on Linux), so writing it fails unless the script reads it.
const UNREAD = "x".repeat(4_000_000);

test("a guard that leaves a call too large to write unread refuses it, saying how it ended", async () => {
  const cases = {
    "unread-exit": ["echo boom >&2\nexit 3\n", "exit 3: boom"],
    "unread-zero": ["exit 0\n", "exited without reading its input"],
    // Something else still holds stdin, so writing the call fails without an error.
    "unread-held": ["(sleep 2 <&0 >/dev/null 2>&1 &)\nexit 0\n", "exited without reading its input"],
  };
  for (const [name, [script, why]] of Object.entries(cases)) {
    const { call } = await load(fakeRoot(name, { guards: bothGuards(script) }));
    for (const [tool, input] of [shell(UNREAD), write(`/${UNREAD}`)]) {
      await assert.rejects(
        call("sherpa-reviewer", tool, input),
        { message: new RegExp(`^sherpa: .*failed: ${why}$`) },
        `${name} ${tool}`,
      );
    }
  }
});

test("a script that closes its stdin and hangs still times out", async () => {
  const { runScript } = await import(pathToFileURL(join(root, ".opencode/run-script.js")));
  const script = join(tmp, "closes-stdin.sh");
  writeFileSync(script, "exec 0<&-\nexec sleep 30\n");
  await assert.rejects(runScript(script, UNREAD, { timeoutMs: 1_000 }), { message: "timed out" });
});

test("a guard that cannot be started refuses the call", async (t) => {
  const { call } = await load();
  const path = process.env.PATH;
  t.after(() => (process.env.PATH = path));
  process.env.PATH = join(tmp, "no-such-dir");
  for (const [tool, input] of [shell("git diff"), write(join(tmp, "x"))]) {
    await refused(call(READ_ONLY[0], tool, input), tool);
  }
});

test("a malformed agent file registers nothing", async () => {
  const without = (key) => GOOD.filter((line) => !line.startsWith(`${key}:`));
  const broken = {
    "no-frontmatter": "Body only.\n",
    "no-description": agentFile(without("description")),
    "empty-description": agentFile([...without("description"), "description: "]),
    "block-description": agentFile([...without("description"), "description: |", "  Reviews."]),
    "no-tools": agentFile(without("tools")),
    "empty-tools": agentFile([...without("tools"), "tools: "]),
    "no-sandbox": agentFile(without("codexSandbox")),
    "other-sandbox": agentFile([...without("codexSandbox"), "codexSandbox: danger-full-access"]),
    // The guards match the whole line, so anything after the value would switch them off.
    "trailing-space": agentFile([...without("codexSandbox"), "codexSandbox: read-only "]),
    "carriage-return": agentFile([...without("codexSandbox"), "codexSandbox: read-only\r"]),
  };
  const { default: plugin } = await import(pathToFileURL(pluginPath));
  assert.ok(plugin);
  for (const [name, text] of Object.entries(broken)) {
    const path = fakeRoot(`malformed-${name}`, { agents: { "aaa.md": agentFile(GOOD), "zzz.md": text } });
    const { default: copy } = await import(pathToFileURL(path));
    const host = fakeHost();
    await assert.rejects(copy.setup(host.ctx), { message: /^sherpa: agents\/zzz\.md: / }, name);
    assert.equal(host.agents.size, 0, name);
    assert.equal(host.hooks.size, 0, name);
  }
});

test("the package's entry point is the plugin", () => {
  const found = execFileSync(
    process.execPath,
    ["--input-type=module", "-e", 'console.log((await import("sherpa")).default.id)'],
    { cwd: root, encoding: "utf8" },
  );
  assert.equal(found.trim(), "sherpa");
});
