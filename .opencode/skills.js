// Each skills/<folder>/SKILL.md becomes the skill `sherpa-<folder>` and a command of the same name.
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

function readSkill(root, folder) {
  const path = join(root, "skills", folder, "SKILL.md");
  const parts = /^---\n(.*?)\n---\n(.*)$/s.exec(readFileSync(path, "utf8"));
  if (!parts) throw new Error("no frontmatter");
  const [, frontmatter, body] = parts;
  const lines = frontmatter.split("\n");
  // sherpa's skills write each field on one line, plain or quoted. Anything else is refused, so that
  // half a description is never registered.
  const at = lines.findIndex((line) => line.startsWith("description: "));
  const description = lines[at]?.slice("description: ".length).trim().replace(/^(["'])(.*)\1$/, "$2");
  if (at < 0 || !description || /^[|>]/.test(description) || /^\s/.test(lines[at + 1] ?? "")) {
    throw new Error("no one-line description");
  }
  const withRoot = (text) => text.replaceAll("${CLAUDE_PLUGIN_ROOT}", () => root);
  const id = `sherpa-${folder}`;
  return { id, name: id, description: withRoot(description), path, content: withRoot(body) };
}

// A skill that cannot be read is logged and left out; the others are unaffected.
export function readSkills(root, attempt) {
  return readdirSync(join(root, "skills"), { withFileTypes: true })
    .filter((entry) => entry.isDirectory())
    .flatMap((entry) => attempt(`skill ${entry.name}`, () => [readSkill(root, entry.name)]) ?? []);
}

export async function registerSkills(ctx, skills, attempt) {
  await ctx.skill.transform((editor) => {
    for (const skill of skills) attempt(`skill ${skill.id}`, () => editor.add(skill));
  });
}

// The new text moves what an attachment's `mention` points at, so the mentions are dropped.
const unmentioned = (items) => items?.map(({ mention, ...item }) => item);

export async function registerCommands(ctx, skills, attempt) {
  await ctx.command.transform((editor) => {
    for (const { id, description } of skills) {
      attempt(`command ${id}`, () =>
        editor.add({
          name: id,
          description,
          execute: async ({ sessionID, prompt, delivery }) => {
            const args = prompt.text ? `\n\nArguments: ${prompt.text}` : "";
            const text = `Load the \`${id}\` skill with the skill tool and follow it.${args}`;
            const { files, agents, skills } = prompt;
            const attached = { files: unmentioned(files), agents: unmentioned(agents), skills: unmentioned(skills) };
            await ctx.session.prompt({ ...prompt, ...attached, sessionID, text, delivery });
          },
        }),
      );
    }
  });
}
