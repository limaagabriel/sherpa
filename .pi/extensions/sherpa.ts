import { spawnSync } from "node:child_process";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// The injected message starts with this. Text that only quotes it elsewhere is not the bootstrap.
const BOOTSTRAP_OPENING = "<EXTREMELY_IMPORTANT>\nsherpa pi-harness bootstrap";

const extensionDir = dirname(fileURLToPath(import.meta.url));
const packageRoot = resolve(extensionDir, "../..");
const skillsDir = resolve(packageRoot, "skills");
const resolverPath = resolve(packageRoot, "scripts", "pack", "load-session.sh");

process.env.SHERPA_PLUGIN_ROOT = packageRoot;

let packAdditionalContext: string | null = null;
// pi never persists what `context` returns, so every request needs the message again. One
// timestamp per session keeps it identical between requests, which prompt caching relies on.
let bootstrapTimestamp = Date.now();

export default function sherpaPiExtension(pi: ExtensionAPI) {
	pi.on("resources_discover", async () => ({
		skillPaths: [skillsDir],
	}));

	pi.on("session_start", async (event) => {
		bootstrapTimestamp = Date.now();
		packAdditionalContext = resolvePackContext(event.cwd ?? process.cwd());
	});

	pi.on("context", async (event) => {
		const insertAt = firstNonCompactionSummaryIndex(event.messages);
		const present = event.messages[insertAt] as { role?: string; content?: { text?: string }[] } | undefined;
		if (present?.role === "user" && present.content?.[0]?.text?.startsWith(BOOTSTRAP_OPENING)) return;

		const bootstrap = buildBootstrap();
		const bootstrapMessage = {
			role: "user" as const,
			content: [{ type: "text" as const, text: bootstrap }],
			timestamp: bootstrapTimestamp,
		};

		return {
			messages: [
				...event.messages.slice(0, insertAt),
				bootstrapMessage,
				...event.messages.slice(insertAt),
			],
		};
	});
}

// Every successful load-session.sh path prints a context, so anything else is a failure and
// is stated in the context instead of the section silently going missing.
function resolvePackContext(cwd: string): string {
	const result = spawnSync("bash", [resolverPath], {
		input: JSON.stringify({ cwd }),
		encoding: "utf8",
	});
	// EPIPE only says the script did not take the whole input; how it ended, checked below, says more.
	const error = result.error as NodeJS.ErrnoException | undefined;
	if (error && error.code !== "EPIPE") return loadFailure(error.message);
	if (result.status !== 0) {
		const ended = result.status === null ? `was killed by ${result.signal}` : `exited ${result.status}`;
		return loadFailure(`it ${ended}: ${result.stderr.trim().slice(-500) || "no error output"}`);
	}
	if (!result.stdout.trim()) {
		return loadFailure("it exited 0 but printed nothing, which it does when jq is not on PATH");
	}

	try {
		const parsed = JSON.parse(result.stdout) as {
			hookSpecificOutput?: { additionalContext?: unknown };
		} | null;
		const additional = parsed?.hookSpecificOutput?.additionalContext;
		if (typeof additional === "string" && additional) return additional;
		return loadFailure("its output has no additionalContext");
	} catch (error) {
		return loadFailure(`its output is not JSON: ${(error as Error).message}`);
	}
}

function loadFailure(reason: string): string {
	return `SHERPA CONTEXT NOT LOADED: scripts/pack/load-session.sh failed, so the sherpa primer and any workflow pack are missing from this session. Reason: ${reason}. Tell the user.`;
}

function buildBootstrap(): string {
	const sections = [piHarnessBridge(), packAdditionalContext].filter(
		(section): section is string => Boolean(section),
	);
	return sections.join("\n\n");
}

function piHarnessBridge(): string {
	return `${BOOTSTRAP_OPENING}

You are running sherpa under the pi harness. Read \`protocols/harness/pi.md\` (under \`$SHERPA_PLUGIN_ROOT\`) for the harness contract. Key mappings:
- \`ask_user_question\` (rpiv) is the AskUserQuestion equivalent.
- Subagent dispatch goes through pi-subagents: the \`subagent\` tool or \`/run <name>\`.
- \`$SHERPA_PLUGIN_ROOT\` locates the sherpa package (canonical \`agents/*.md\`, \`skills/\`, \`protocols/\`).
</EXTREMELY_IMPORTANT>`;
}

function firstNonCompactionSummaryIndex(messages: unknown[]): number {
	let index = 0;
	while ((messages[index] as { role?: unknown } | undefined)?.role === "compactionSummary") {
		index += 1;
	}
	return index;
}
