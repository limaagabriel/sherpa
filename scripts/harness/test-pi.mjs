// Usage: node --test scripts/harness/test-pi.mjs   (Node 24: imports the .ts adapter directly)
// Input:  none; loads .pi/extensions/sherpa.ts against a fake `pi.on` host. Needs bash and jq.
// Exit:   0 when every case passes, non-zero otherwise.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { after, test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const adapter = join(root, ".pi/extensions/sherpa.ts");
const MARKER = "sherpa pi-harness bootstrap";
const FAILED = "SHERPA CONTEXT NOT LOADED";

const tmp = mkdtempSync(join(tmpdir(), "sherpa-pi-"));
after(() => rmSync(tmp, { recursive: true, force: true }));
// Keeps the real user's packs out of the loaded context.
process.env.SHERPA_CONFIG_DIR = join(tmp, "config");
process.chdir(tmp);

// The host registers handlers and replays pi's contract for `context`: handlers get a copy of
// the stored history, and what they return is sent to the model but never stored.
async function startSession(extensionPath = adapter, cwd) {
  const handlers = new Map();
  const { default: extension } = await import(pathToFileURL(extensionPath).href);
  extension({ on: (name, handler) => handlers.set(name, [...(handlers.get(name) ?? []), handler]) });

  const emit = async (type, payload = {}) => {
    let result;
    for (const handler of handlers.get(type) ?? []) result = (await handler({ type, ...payload }, {})) ?? result;
    return result;
  };
  const request = async (history) => {
    const messages = structuredClone(history);
    return (await emit("context", { messages }))?.messages ?? messages;
  };

  await emit("session_start", { reason: "startup", cwd });
  return { emit, request };
}

const user = (text) => ({ role: "user", content: [{ type: "text", text }], timestamp: 0 });
const assistant = (text) => ({ role: "assistant", content: [{ type: "text", text }], timestamp: 0 });
const textOf = (message) => message.content?.map((part) => part.text).join("") ?? "";
const bootstraps = (messages) => messages.filter((message) => textOf(message).includes(MARKER));

function onlyBootstrap(messages) {
  assert.equal(bootstraps(messages).length, 1, "context must appear exactly once");
  return bootstraps(messages)[0];
}

// For histories that quote the marker, where counting it cannot tell the context apart.
function assertPrepended(history, sent) {
  assert.equal(sent.length, history.length + 1, "context must be added");
  assert.match(textOf(sent[0]), /SHERPA_ROOT: /);
  assert.deepEqual(sent.slice(1), history);
}

test("the context is in the first prompt and still there after agent_end", async (t) => {
  let now = 1000;
  t.mock.method(Date, "now", () => now++);
  const { emit, request } = await startSession();

  const history = [user("one")];
  const first = onlyBootstrap(await request(history));
  assert.match(textOf(first), /SHERPA_ROOT: /);
  assert.ok(!textOf(first).includes(FAILED));

  await emit("agent_end", { messages: [] });
  history.push(assistant("answer"), user("two"));
  const second = onlyBootstrap(await request(history));
  assert.deepEqual(second, first, "a changing first message defeats prompt caching");
});

test("after compaction the context follows the summary", async () => {
  const { emit, request } = await startSession();
  await request([user("one")]);
  await emit("agent_end", { messages: [] });
  await emit("session_compact");

  const sent = await request([{ role: "compactionSummary", summary: "earlier work" }, user("two")]);
  assert.equal(sent[0].role, "compactionSummary");
  assert.equal(onlyBootstrap(sent), sent[1]);
});

test("a context that is already there is not added again", async () => {
  const { request } = await startSession();
  const summary = { role: "compactionSummary", summary: "earlier work" };
  for (const history of [[user("one")], [summary, user("two")]]) {
    const present = await request(history);
    onlyBootstrap(present);
    assert.deepEqual(await request(present), present);
  }
});

test("a tool result that contains the context does not switch it off", async () => {
  const { request } = await startSession();
  const context = textOf(onlyBootstrap(await request([user("one")])));
  const history = [user("read the adapter"), assistant("reading"), { ...user(context), role: "toolResult" }];

  assertPrepended(history, await request(history));
});

test("a first prompt that quotes the marker still gets the context", async () => {
  const { request } = await startSession();
  const opening = `<EXTREMELY_IMPORTANT>\n${MARKER}`;
  for (const prompt of [`why is "${MARKER}" in my context?`, `${MARKER}: what is it?`, `explain this: ${opening}`]) {
    const history = [user(prompt)];
    assertPrepended(history, await request(history));
  }
});

// A copy of the adapter beside a stand-in load-session.sh.
async function startWithResolver(name, script, cwd) {
  const extensionPath = join(tmp, name, ".pi/extensions/sherpa.ts");
  mkdirSync(dirname(extensionPath), { recursive: true });
  mkdirSync(join(tmp, name, "scripts/pack"), { recursive: true });
  copyFileSync(adapter, extensionPath);
  writeFileSync(join(tmp, name, "scripts/pack/load-session.sh"), script);
  const { request } = await startSession(extensionPath, cwd);
  return textOf(onlyBootstrap(await request([user("one")])));
}

test("a failing loader is stated in the context, with its error", async () => {
  const text = await startWithResolver("failing", "echo 'boom: no such pack' >&2\nexit 3\n");
  assert.match(text, /SHERPA CONTEXT NOT LOADED.*exited 3: boom: no such pack/);
});

test("a loader that does not read its input is judged by how it ended", async () => {
  // Past what the stdin pipe holds (about 200 KB on Linux), so writing it fails unless the loader reads it.
  const cwd = "/x".repeat(2_000_000);
  const failing = await startWithResolver("unread-exit", "echo 'boom: no such pack' >&2\nexit 3\n", cwd);
  assert.match(failing, /SHERPA CONTEXT NOT LOADED.*exited 3: boom: no such pack/);
  assert.match(await startWithResolver("unread-zero", "echo '{}'\n", cwd), /NOT LOADED.*no additionalContext/);
});

test("unusable loader output is stated in the context", async () => {
  assert.match(await startWithResolver("garbled", "echo not-json\n"), /NOT LOADED.*not JSON/);
  assert.match(await startWithResolver("hollow", "echo '{}'\n"), /NOT LOADED.*no additionalContext/);
});

test("a loader that cannot be started is stated in the context", async (t) => {
  const path = process.env.PATH;
  t.after(() => (process.env.PATH = path));
  process.env.PATH = join(tmp, "no-such-dir");
  const { request } = await startSession();
  assert.match(textOf(onlyBootstrap(await request([user("one")]))), /NOT LOADED.*spawnSync bash ENOENT/);
});

test("jq missing from PATH is stated in the context", async (t) => {
  const bin = join(tmp, "bin");
  mkdirSync(bin);
  for (const tool of ["bash", "cat"]) {
    const found = execFileSync("bash", ["-c", `command -v ${tool}`], { encoding: "utf8" }).trim();
    symlinkSync(found, join(bin, tool));
  }
  const path = process.env.PATH;
  process.env.PATH = bin;
  t.after(() => (process.env.PATH = path));

  const { request } = await startSession();
  assert.match(textOf(onlyBootstrap(await request([user("one")]))), /NOT LOADED.*jq is not on PATH/);
});
