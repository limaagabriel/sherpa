// The session context: the harness page plus what Claude Code's SessionStart hook loads, added to every
// request of a top-level session. opencode rebuilds each request, so it is added each time.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { runScript } from "./run-script.js";

const LOAD_TIMEOUT_MS = 10_000;
const MAX_FAILED_LOADS = 3;
const REQUEST_KINDS = ["context", "compaction", "generate"];

const notLoaded = (what) =>
  `SHERPA CONTEXT NOT LOADED: ${what}, so the sherpa primer and any workflow pack are missing from this ` +
  "session. Tell the user.";

// Every successful load-session.sh path prints a context, so anything else is a failure and is stated in
// the context instead of the section silently going missing.
async function loadSession(root, cwd) {
  const failed = (reason) => ({ failed: true, text: notLoaded(`scripts/pack/load-session.sh failed (${reason})`) });
  let output;
  try {
    const script = join(root, "scripts/pack/load-session.sh");
    output = await runScript(script, JSON.stringify({ cwd }), { timeoutMs: LOAD_TIMEOUT_MS });
  } catch (error) {
    return failed(error.message);
  }
  if (!output.trim()) return failed("it exited 0 but printed nothing, which it does when jq is not on PATH");
  try {
    const loaded = JSON.parse(output)?.hookSpecificOutput?.additionalContext;
    if (typeof loaded === "string" && loaded) {
      return { text: loaded.replaceAll("${CLAUDE_PLUGIN_ROOT}", () => root) };
    }
    return failed("its output has no additionalContext");
  } catch (error) {
    return failed(`its output is not JSON: ${error.message}`);
  }
}

function harnessPage(root) {
  try {
    return readFileSync(join(root, "protocols/harness/opencode.md"), "utf8").trim();
  } catch (error) {
    return `SHERPA HARNESS PAGE NOT LOADED: ${error.message}. Tell the user.`;
  }
}

export async function addSessionContext(ctx, root) {
  // sessionID -> the load of its context, shared by requests that overlap and kept unless worth retrying.
  const loads = new Map();
  const failedLoads = new Map();

  async function load(sessionID) {
    let session;
    try {
      session = await ctx.session.get({ sessionID });
      if (!session?.location?.directory) throw new Error("the reply names no directory");
    } catch (error) {
      // Not knowing whether this is a child, treat it as the user's own session: a main session without
      // the context loses sherpa's gates. sherpa's own roles are already excluded by name. The directory
      // is not guessed, because another project's rules could load. A later request retries.
      return { retry: true, text: `${harnessPage(root)}\n\n${notLoaded(`the session lookup failed (${error.message})`)}` };
    }
    if (session.parentID) return {};
    const { text, failed } = await loadSession(root, session.location.directory);
    // A failure can pass (a busy machine timing out), so a later request tries again. Not for ever: `context`
    // runs on every agent step, and a loader that always hangs would hold each one for the timeout.
    if (failed) failedLoads.set(sessionID, (failedLoads.get(sessionID) ?? 0) + 1);
    const retry = failed && failedLoads.get(sessionID) < MAX_FAILED_LOADS;
    return { retry, text: `${harnessPage(root)}\n\n${text}` };
  }

  function contextFor(sessionID) {
    if (!loads.has(sessionID)) {
      const attempt = load(sessionID).then(({ text, retry }) => {
        if (retry) loads.delete(sessionID);
        return text;
      });
      loads.set(sessionID, attempt);
    }
    return loads.get(sessionID);
  }

  async function addContext(event) {
    // A sherpa role only ever runs as a child, and reviewers must not receive the driver's workflow.
    if (event.agent?.startsWith("sherpa-")) return;
    const text = await contextFor(event.sessionID);
    if (text) event.system.push({ type: "text", text });
  }

  for (const kind of REQUEST_KINDS) {
    await ctx.session.hook(kind, async (event) => {
      try {
        await addContext(event);
      } catch (error) {
        console.error(`sherpa: the ${kind} hook failed: ${error.message}`);
      }
    });
  }
}
