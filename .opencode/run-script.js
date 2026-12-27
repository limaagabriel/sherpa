import { spawn } from "node:child_process";

// Runs one of sherpa's bash scripts with `input` on stdin. Resolves with its stdout; rejects, saying
// why, unless it ran to a zero exit in time and the whole input could be written to it.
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
    // EPIPE: the script ended, or closed stdin, with input still to write. How it ends says more, so wait.
    child.stdin?.on("error", (error) => error.code === "EPIPE" || fail(error.message));
    child.stdout?.setEncoding("utf8").on("data", (chunk) => (output += chunk));
    child.stderr?.setEncoding("utf8").on("data", (chunk) => (errors = (errors + chunk).slice(-500)));
    child.on("close", (code, signal) => {
      clearTimeout(timer);
      if (code === 0) {
        // Exit 0 passes only when the whole input could be written; a small input counts as written even if
        // the script never reads it. A write can be dropped with no error, so an EPIPE flag is not enough.
        if (child.stdin?.writableFinished) return done(output);
        return reject(new Error("exited without reading its input"));
      }
      const ended = signal ? `killed by ${signal}` : `exit ${code}`;
      reject(new Error(errors.trim() ? `${ended}: ${errors.trim()}` : ended));
    });
    child.stdin?.end(input);
  });
}
