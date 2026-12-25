import { spawn } from "node:child_process";

// Runs one of sherpa's bash scripts with `input` on stdin. Resolves with its stdout; rejects, saying
// why, unless it ran to a zero exit in time.
export function runScript(script, input, { env = process.env, timeoutMs }) {
  return new Promise((done, reject) => {
    const child = spawn("bash", [script], { env, stdio: ["pipe", "pipe", "pipe"] });
    let output = "";
    let errors = "";
    const fail = (why) => {
      clearTimeout(timer);
      child.kill("SIGKILL");
      child.stdout?.destroy();
      child.stderr?.destroy();
      reject(new Error(why));
    };
    const timer = setTimeout(() => fail("timed out"), timeoutMs);
    child.on("error", (error) => fail(error.message));
    child.stdin?.on("error", (error) => fail(error.message));
    child.stdout?.setEncoding("utf8").on("data", (chunk) => (output += chunk));
    child.stderr?.setEncoding("utf8").on("data", (chunk) => (errors = (errors + chunk).slice(-500)));
    child.on("close", (code, signal) => {
      clearTimeout(timer);
      if (code === 0) return done(output);
      const ended = signal ? `killed by ${signal}` : `exit ${code}`;
      reject(new Error(errors.trim() ? `${ended}: ${errors.trim()}` : ended));
    });
    child.stdin?.end(input);
  });
}
