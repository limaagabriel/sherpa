// Usage: node --test scripts/harness/test-opencode-session.mjs
// Input:  none; loads .opencode/sherpa.js against a fake opencode host: the skills, the commands, the
//         session context and the shell environment. Needs bash and jq.
// Exit:   0 when every case passes, non-zero otherwise.
import assert from "node:assert/strict";
import { cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { after, test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const pluginPath = join(root, ".opencode/sherpa.js");
const harnessDoc = readFileSync(join(root, "protocols/harness/opencode.md"), "utf8");
const tmp = mkdtempSync(join(tmpdir(), "sherpa-test-opencode-session-"));
after(() => rmSync(tmp, { recursive: true, force: true }));
// No pack of the person running the tests may reach the context.
process.env.SHERPA_CONFIG_DIR = join(tmp, "config");
delete process.env.WORKFLOW_PACKS_DIR;

const folders = readdirSync(join(root, "skills"))
  .filter((name) => existsSync(join(root, "skills", name, "SKILL.md")))
  .sort();
const expectedIds = folders.map((name) => `sherpa-${name}`);
const KINDS = ["context", "compaction", "generate"];
const SECTIONS = ["Names", "Tools", "Background roles", "Stop rules", "Read-only limits", "Unattended runs"];

// `sessions` maps a session id to its record; `reject` names what the host refuses to take.
function fakeHost({ sessions = {}, reject = () => false } = {}) {
  const host = { agents: new Map(), hooks: new Map(), skills: new Map(), commands: new Map(), prompts: [], lookups: 0 };
  const take = (map, key, value) => {
    if (reject(key)) throw new Error(`rejected ${key}`);
    map.set(key, value);
  };
  const hook = (domain) => async (name, handler) => {
    if (reject(`${domain}.hook`)) throw new Error(`rejected ${domain}.hook`);
    host.hooks.set(`${domain}.${name}`, handler);
  };
  const transform = (domain, editor) => async (apply) => {
    if (reject(`${domain}.transform`)) throw new Error(`rejected ${domain}.transform`);
    apply(editor);
  };
  host.sessions = sessions;
  host.ctx = {
    agent: {
      transform: transform("agent", {
        update(id, edit) {
          const agent = { permissions: [] };
          host.agents.set(id, agent);
          edit(agent);
        },
      }),
    },
    skill: { transform: transform("skill", { add: (skill) => take(host.skills, skill.id, skill) }) },
    command: { transform: transform("command", { add: (command) => take(host.commands, command.name, command) }) },
    session: {
      hook: hook("session"),
      get: async ({ sessionID }) => {
        host.lookups++;
        const session = host.sessions[sessionID];
        if (!session) throw new Error(`no session ${sessionID}`);
        return { id: sessionID, ...session };
      },
      prompt: async (input) => void host.prompts.push(input),
    },
    shell: { hook: hook("shell") },
    tool: { hook: hook("tool") },
  };
  // Returns the system parts one request ends up with; opencode builds them anew each time.
  host.request = async (kind, sessionID, agent = "build") => {
    const event = { sessionID, agent, system: [{ type: "text", text: "opencode's own instructions" }], messages: [] };
    await host.hooks.get(`session.${kind}`)(event);
    return event.system.map((part) => part.text).join("\n");
  };
  return host;
}

async function load(options, path = pluginPath) {
  const host = fakeHost(options);
  const { default: plugin } = await import(pathToFileURL(path));
  await plugin.setup(host.ctx);
  return host;
}

const session = (directory, parentID) => ({ location: { directory }, ...(parentID && { parentID }) });
const count = (text, part) => text.split(part).length - 1;

// A plugin copy whose load-session.sh is `loader`; with no `loader`, the script is missing.
function fakeRoot(name, { loader, skills } = {}) {
  const base = join(tmp, name);
  for (const dir of [".opencode", "agents", "protocols/harness"]) {
    cpSync(join(root, dir), join(base, dir), { recursive: true });
  }
  mkdirSync(join(base, "scripts/pack"), { recursive: true });
  mkdirSync(join(base, "skills"));
  if (loader !== undefined) writeFileSync(join(base, "scripts/pack/load-session.sh"), loader);
  for (const [folder, text] of Object.entries(skills ?? {})) {
    mkdirSync(join(base, "skills", folder), { recursive: true });
    writeFileSync(join(base, "skills", folder, "SKILL.md"), text);
  }
  return { base, path: join(base, ".opencode/sherpa.js") };
}

// Prints the directory it was asked about and notes each run beside itself.
const ECHO_LOADER = `input=$(cat)
echo run >>"$(dirname "$0")/runs"
cwd=$(printf '%s' "$input" | jq -r .cwd)
jq -n --arg c "LOADED FOR $cwd under \\\${CLAUDE_PLUGIN_ROOT}" '{hookSpecificOutput:{additionalContext:$c}}'
`;

test("every skill folder is registered as a skill and a command", async () => {
  const { skills, commands } = await load();
  assert.equal(expectedIds.length, 9);
  assert.deepEqual([...skills.keys()].sort(), expectedIds);
  assert.deepEqual([...commands.keys()].sort(), expectedIds);
  for (const [id, skill] of skills) {
    const file = join(root, "skills", id.slice("sherpa-".length), "SKILL.md");
    assert.equal(skill.name, id);
    assert.equal(skill.path, file);
    assert.ok(skill.description && !/^["']/.test(skill.description), id);
    assert.equal(commands.get(id).description, skill.description);
    assert.ok(!skill.content.startsWith("---"), id);
    const source = readFileSync(file, "utf8");
    const body = source.slice(source.indexOf("\n---\n") + "\n---\n".length);
    assert.equal(skill.content, body.replaceAll("${CLAUDE_PLUGIN_ROOT}", () => root), id);
    assert.ok(!JSON.stringify([skill, commands.get(id)]).includes("${CLAUDE_PLUGIN_ROOT}"), id);
  }
});

test("a command asks the model to load its skill and passes the arguments on", async () => {
  const { commands, prompts } = await load();
  const mention = { start: 0, end: 5, text: "@a.md" };
  const files = [{ uri: "file:///a.md", mention }];
  const agents = [{ name: "general", mention }];
  for (const id of expectedIds) {
    const input = { text: "add $& a login", files, agents };
    await commands.get(id).execute({ sessionID: "s", delivery: "queue", prompt: input });
    const prompt = prompts.at(-1);
    assert.equal(prompt.sessionID, "s");
    assert.equal(prompt.delivery, "queue");
    // Attachments go along, without the offsets into the text that was replaced.
    assert.deepEqual(prompt.files, [{ uri: "file:///a.md" }]);
    assert.deepEqual(prompt.agents, [{ name: "general" }]);
    assert.ok(prompt.text.includes(`\`${id}\` skill`), prompt.text);
    assert.ok(prompt.text.endsWith("Arguments: add $& a login"), prompt.text);
    assert.ok(!prompt.text.includes("${CLAUDE_PLUGIN_ROOT}"), id);
  }
  await commands.get("sherpa-frame").execute({ sessionID: "s", delivery: "steer", prompt: { text: "" } });
  assert.ok(!prompts.at(-1).text.includes("Arguments:"));
});

test("a top-level session gets the context exactly once on every request", async () => {
  const host = await load({ sessions: { top: session(tmp) } });
  for (const kind of ["context", "context", "compaction", "generate"]) {
    const system = await host.request(kind, "top");
    assert.equal(count(system, "# sherpa under opencode"), 1, kind);
    assert.equal(count(system, `SHERPA_ROOT: ${root}\n`), 1, kind);
    assert.ok(system.startsWith("opencode's own instructions"), kind);
    assert.ok(system.includes(harnessDoc.trim()), kind);
    assert.ok(!system.includes("${CLAUDE_PLUGIN_ROOT}"), kind);
    assert.ok(!system.includes("SHERPA CONTEXT NOT LOADED"), kind);
  }
});

test("the harness page has every section and stays short", async () => {
  const host = await load({ sessions: { top: session(tmp) } });
  const system = await host.request("context", "top");
  for (const section of SECTIONS) assert.ok(system.includes(`\n## ${section}\n`), section);
  assert.ok(harnessDoc.trimEnd().split("\n").length <= 45);
});

test("a child session never gets the context", async () => {
  const host = await load({ sessions: { child: session(tmp, "top") } });
  for (const kind of KINDS) {
    for (const agent of ["general", "sherpa-code-reviewer", "sherpa-step-builder"]) {
      assert.equal(await host.request(kind, "child", agent), "opencode's own instructions", `${kind} ${agent}`);
    }
  }
});

test("the context is loaded once per session, for that session's directory", async () => {
  const { base, path } = fakeRoot("echo", { loader: ECHO_LOADER });
  const host = await load({ sessions: { a: session("/work/a"), b: session("/work/b") } }, path);
  // Two requests at once share one load.
  const [first, second] = await Promise.all([host.request("context", "a"), host.request("generate", "a")]);
  assert.equal(first, second);
  assert.ok(first.includes(`LOADED FOR /work/a under ${base}`));
  assert.ok((await host.request("compaction", "a")).includes("LOADED FOR /work/a"));
  assert.ok((await host.request("context", "b")).includes("LOADED FOR /work/b"));
  assert.equal(readFileSync(join(base, "scripts/pack/runs"), "utf8"), "run\nrun\n");
  assert.equal(host.lookups, 2);
});

test("a failed or unusable load is stated in the context with its cause", async () => {
  const cases = {
    missing: [undefined, /exit 127/],
    exit: ["echo boom >&2; exit 3", /exit 3: boom/],
    signal: ["kill -KILL $$", /killed by SIGKILL/],
    silent: ["cat >/dev/null", /printed nothing/],
    garbled: ["cat >/dev/null; echo not-json", /not JSON/],
    empty: ["cat >/dev/null; echo null", /no additionalContext/],
  };
  for (const [name, [loader, cause]] of Object.entries(cases)) {
    const host = await load({ sessions: { s: session(tmp) } }, fakeRoot(`load-${name}`, { loader }).path);
    const system = await host.request("context", "s");
    assert.match(system, /SHERPA CONTEXT NOT LOADED: /, name);
    assert.match(system, cause, name);
    assert.ok(system.includes("## Stop rules"), name);
  }
});

test("a loader that fails without reading its input is stated with its error", async () => {
  // Past what the stdin pipe holds (about 200 KB on Linux), so writing it fails unless the loader reads it.
  const sessions = { s: session("/x".repeat(2_000_000)) };
  const host = await load({ sessions }, fakeRoot("load-unread", { loader: "echo boom >&2; exit 3" }).path);
  assert.match(await host.request("context", "s"), /SHERPA CONTEXT NOT LOADED: .*\(exit 3: boom\)/);
});

// Each run adds a line to `runs`; the script fails until there are more than `failures` of them.
const flakyLoader = (failures) => `cat >/dev/null
echo run >>"$(dirname "$0")/runs"
[ "$(wc -l <"$(dirname "$0")/runs")" -gt ${failures} ] || { echo busy >&2; exit 1; }
jq -n '{hookSpecificOutput:{additionalContext:"LOADED AT LAST"}}'
`;

test("a failed load is tried again on a later request", async () => {
  const { base, path } = fakeRoot("flaky-once", { loader: flakyLoader(1) });
  const host = await load({ sessions: { s: session(tmp) } }, path);
  assert.match(await host.request("context", "s"), /SHERPA CONTEXT NOT LOADED: .*busy/);
  const second = await host.request("context", "s");
  assert.ok(second.includes("LOADED AT LAST"), second);
  assert.ok(!second.includes("SHERPA CONTEXT NOT LOADED"));
  assert.equal(await host.request("compaction", "s"), second);
  assert.equal(readFileSync(join(base, "scripts/pack/runs"), "utf8"), "run\nrun\n");
});

test("a load that keeps failing is tried three times per session, and stays stated", async () => {
  const { base, path } = fakeRoot("flaky-always", { loader: flakyLoader(100) });
  const host = await load({ sessions: { a: session(tmp), b: session(tmp) } }, path);
  const runs = () => count(readFileSync(join(base, "scripts/pack/runs"), "utf8"), "run\n");
  for (let attempt = 1; attempt <= 5; attempt++) {
    // Two requests at once share one attempt.
    const both = await Promise.all([host.request("context", "a"), host.request("generate", "a")]);
    for (const system of both) assert.match(system, /SHERPA CONTEXT NOT LOADED: .*busy/, `attempt ${attempt}`);
    assert.equal(runs(), Math.min(attempt, 3), `attempt ${attempt}`);
  }
  await host.request("context", "b");
  assert.equal(runs(), 4);
});

test("a hanging load is given up on", { timeout: 20_000 }, async (t) => {
  const host = await load({ sessions: { s: session(tmp) } }, fakeRoot("load-hanging", { loader: "exec sleep 30" }).path);
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const request = host.request("context", "s");
  // The session lookup has to answer before the script is started.
  await new Promise((done) => setImmediate(done));
  t.mock.timers.tick(10_000);
  assert.match(await request, /SHERPA CONTEXT NOT LOADED: .*timed out/);
});

test("a failed session lookup is stated, retried, and keeps reviewers out", async () => {
  const host = await load();
  for (const bad of [undefined, {}]) {
    host.sessions.s = bad;
    const system = await host.request("context", "s");
    assert.match(system, /SHERPA CONTEXT NOT LOADED: the session lookup failed/);
    assert.ok(system.includes("## Stop rules"));
  }
  assert.equal(await host.request("context", "s", "sherpa-code-reviewer"), "opencode's own instructions");
  host.sessions.s = session(tmp);
  assert.ok(!(await host.request("context", "s")).includes("SHERPA CONTEXT NOT LOADED"));
});

test("a failing hook leaves the request alone", async (t) => {
  t.mock.method(console, "error", () => {});
  const host = await load({ sessions: { s: session(tmp) } });
  for (const kind of KINDS) {
    await host.hooks.get(`session.${kind}`)({ sessionID: "s", agent: "build", system: Object.freeze([]) });
  }
  assert.equal(console.error.mock.callCount(), KINDS.length);
});

test("shell calls get the plugin root", async () => {
  const { hooks } = await load();
  const event = { command: "true", env: { PATH: "/bin" } };
  await hooks.get("shell.create.before")(event);
  assert.deepEqual(event.env, { PATH: "/bin", SHERPA_PLUGIN_ROOT: root });
});

test("what opencode rejects does not take down the read-only lock", async (t) => {
  t.mock.method(console, "error", () => {});
  const cases = [
    "sherpa-frame",
    "skill.transform",
    "command.transform",
    "session.hook",
    "shell.hook",
  ];
  for (const rejected of cases) {
    const host = await load({ reject: (key) => key === rejected });
    assert.equal(host.agents.size, 11, rejected);
    await assert.rejects(
      host.hooks.get("tool.execute.before")({ agent: "sherpa-code-reviewer", tool: "edit", input: {} }),
      { message: /^sherpa: / },
      rejected,
    );
    const others = expectedIds.filter((id) => id !== rejected);
    if (rejected !== "skill.transform") assert.deepEqual([...host.skills.keys()].sort(), others, rejected);
    if (rejected !== "command.transform") assert.deepEqual([...host.commands.keys()].sort(), others, rejected);
  }
});

test("a skill file that cannot be read is left out alone", async (t) => {
  t.mock.method(console, "error", () => {});
  const good = '---\nname: good\ndescription: "Reads ${CLAUDE_PLUGIN_ROOT}."\n---\nBody.\n';
  const skills = {
    good,
    bare: "Body only.\n",
    block: "---\nname: block\ndescription: |\n  Two.\n---\nBody.\n",
    wrapped: "---\nname: wrapped\ndescription: One\n  and two.\n---\nBody.\n",
    silent: "---\nname: silent\n---\nBody.\n",
  };
  const { base, path } = fakeRoot("bad-skills", { skills });
  const host = await load({}, path);
  assert.deepEqual([...host.skills.keys()], ["sherpa-good"]);
  assert.deepEqual([...host.commands.keys()], ["sherpa-good"]);
  assert.equal(host.skills.get("sherpa-good").description, `Reads ${base}.`);
  assert.equal(console.error.mock.callCount(), Object.keys(skills).length - 1);
});
