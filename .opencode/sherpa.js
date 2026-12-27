// sherpa's plugin for opencode v2: registers the agents/*.md roles as `sherpa-<name>` subagents, keeps the
// read-only ones from changing the project, then adds the skills, their commands (skills.js) and the
// session context (context.js). See protocols/harness/opencode.md.
import { readdirSync, readFileSync, realpathSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { addSessionContext } from "./context.js";
import { runScript } from "./run-script.js";
import { readSkills, registerCommands, registerSkills } from "./skills.js";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const ROLE_PREFIX = "sherpa-";
// A name in an agent file's `tools:` line -> the opencode tool a read-only role may then use.
const READ_ONLY_TOOLS = { Read: "read", Grep: "grep", Glob: "glob", Bash: "shell", Write: "write" };
// For a `sherpa-*` role with no agent file: the guards cannot judge it, so it gets no guarded tool.
const UNKNOWN_ROLE_TOOLS = new Set(["read", "grep", "glob"]);
const GUARDS = {
  shell: { script: "guard-bash.sh", field: "command", hookField: "command" },
  write: { script: "guard-write.sh", field: "path", hookField: "file_path" },
};
const GUARD_TIMEOUT_MS = 10_000;

function readRole(dir, file) {
  const fail = (why) => {
    throw new Error(`sherpa: agents/${file}: ${why}`);
  };
  const name = file.slice(0, -".md".length);
  // The guards only recognise these characters in a role name.
  if (!/^[A-Za-z0-9_-]+$/.test(name)) fail("unsupported file name");
  const parts = /^---\n(.*?)\n---\n(.*)$/s.exec(readFileSync(join(dir, file), "utf8"));
  if (!parts) fail("no frontmatter");
  const [, frontmatter, body] = parts;
  const lines = frontmatter.split("\n");
  const field = (key) => lines.find((line) => line.startsWith(`${key}: `))?.slice(key.length + 2);

  const description = field("description")?.trim().replace(/^"(.*)"$/, "$1");
  if (!description || /^[|>]/.test(description)) fail("no one-line description");
  const tools = field("tools")?.split(",").map((tool) => tool.trim()).filter(Boolean);
  if (!tools?.length) fail("no tools");
  // Compared untrimmed: the guards match the whole line.
  const sandbox = field("codexSandbox");
  if (sandbox !== "read-only" && sandbox !== "workspace-write") {
    fail("codexSandbox must be read-only or workspace-write");
  }

  return {
    id: ROLE_PREFIX + name,
    name,
    description,
    writable: sandbox === "workspace-write",
    tools: new Set(tools.map((tool) => READ_ONLY_TOOLS[tool]).filter(Boolean)),
    system: body.replaceAll("${CLAUDE_PLUGIN_ROOT}", () => root),
  };
}

// The temp dir as guard-write.sh resolves it.
function tempDir() {
  const dir = process.env.TMPDIR || "/tmp";
  try {
    return realpathSync(dir);
  } catch {
    return resolve(dir);
  }
}

// Keeps the model from being offered tools it cannot use. The hook is the lock: a user's own rules
// come after these and can override them.
function readOnlyRules(tools) {
  const rule = (effect, action, resource = "*") => ({ action, resource, effect });
  const rules = [rule("deny", "*")];
  for (const tool of tools) {
    if (tool === "write") rules.push(rule("allow", "edit", join(tempDir(), "sherpa-*", "*")));
    else rules.push(rule("allow", tool));
    // The last match wins, so opencode's `.env` rules have to follow the read allow again.
    if (tool === "read") {
      rules.push(rule("ask", "read", "*.env"), rule("ask", "read", "*.env.*"), rule("allow", "read", "*.env.example"));
    }
  }
  rules.push(rule("allow", "external_directory"));
  return rules;
}

// Throws to refuse the call; opencode shows the message to the model.
async function checkCall(roles, { agent, tool, input }) {
  // Without the name, a read-only role cannot be told apart, so nothing passes.
  if (typeof agent !== "string" || !agent) {
    throw new Error(
      `sherpa: blocked the ${tool} call: opencode did not say which agent made it, so sherpa cannot ` +
        "tell whether it is a read-only role. Update or remove the sherpa plugin.",
    );
  }
  if (!agent.startsWith(ROLE_PREFIX)) return;
  const role = roles.get(agent);
  if (role?.writable) return;
  const refuse = (why) => {
    throw new Error(`sherpa: ${agent.slice(ROLE_PREFIX.length)} is read-only; blocked: ${why}`);
  };
  if (!(role?.tools ?? UNKNOWN_ROLE_TOOLS).has(tool)) refuse(`the ${tool} tool`);
  const guard = GUARDS[tool];
  if (!guard) return;

  const value = input?.[guard.field];
  // The guard must judge the very string opencode uses: its shell drops NUL bytes, and jq rejects a lone
  // surrogate, which guard-bash.sh then allows.
  if (typeof value !== "string" || !value || !value.isWellFormed() || value.includes("\0")) {
    refuse(`a missing or unreadable ${guard.field}`);
  }
  // opencode collapses `..` as text while the guard follows symlinks first. Repeated slashes mean the same to
  // both, and `mktemp` produces them when TMPDIR ends in one.
  if (tool === "write" && resolve(value) !== value.replace(/\/{2,}/g, "/")) {
    refuse("a path that is not absolute, or has a `.` or `..` part");
  }
  const hookInput = { agent_type: `sherpa:${role.name}`, tool_input: { [guard.hookField]: value } };
  let output;
  try {
    // Without CLAUDE_PLUGIN_ROOT the guards find no role file and allow everything.
    const env = { ...process.env, CLAUDE_PLUGIN_ROOT: root };
    const script = join(root, "scripts/hooks", guard.script);
    output = await runScript(script, JSON.stringify(hookInput), { env, timeoutMs: GUARD_TIMEOUT_MS });
  } catch (error) {
    refuse(`${guard.script} failed: ${error.message}`);
  }
  // A guard allows by saying nothing.
  if (!output.trim()) return;
  let reason;
  try {
    reason = JSON.parse(output).hookSpecificOutput.permissionDecisionReason;
  } catch {
    // Not a verdict: refused below.
  }
  if (reason) throw new Error(reason);
  refuse(`unreadable output from ${guard.script}`);
}

// Returns what `step` returns; a failure is logged and gives undefined.
function attempt(what, step) {
  const log = (error) => console.error(`sherpa: ${what} failed: ${error.message}`);
  try {
    const result = step();
    return result instanceof Promise ? result.catch(log) : result;
  } catch (error) {
    log(error);
  }
}

async function setup(ctx) {
  // Every file is read and validated before anything is registered.
  const agentsDir = join(root, "agents");
  const roles = new Map(
    readdirSync(agentsDir)
      .filter((file) => file.endsWith(".md"))
      .map((file) => readRole(agentsDir, file))
      .map((role) => [role.id, role]),
  );

  await ctx.tool.hook("execute.before", (event) => checkCall(roles, event));
  await ctx.agent.transform((editor) => {
    for (const role of roles.values()) {
      editor.update(role.id, (agent) => {
        agent.description = role.description;
        agent.mode = "subagent";
        agent.system = role.system;
        if (!role.writable) agent.permissions.push(...readOnlyRules(role.tools));
      });
    }
  });

  // The lock is in place. Nothing below may reject setup, which could take the lock down with it.
  const skills = attempt("reading the skills", () => readSkills(root, attempt)) ?? [];
  await attempt("registering the skills", () => registerSkills(ctx, skills, attempt));
  await attempt("registering the commands", () => registerCommands(ctx, skills, attempt));
  await attempt("setting SHERPA_PLUGIN_ROOT", () =>
    ctx.shell.hook("create.before", (event) => {
      event.env.SHERPA_PLUGIN_ROOT = root;
    }),
  );
  await attempt("adding the session context", () => addSessionContext(ctx, root));
}

export default { id: "sherpa", setup };
