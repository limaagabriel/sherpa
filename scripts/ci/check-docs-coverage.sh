#!/usr/bin/env bash
# Usage: check-docs-coverage.sh
# Input:  the folders of skills/, the usage lines of bin/sherpa (from "# Usage:" to "# Input:"),
#         README.md, docs/skills.md and docs/board-reference.md.
#         REPO_ROOT overrides the repo to check (for fixture tests only).
# Output: one line per user skill with no "## `/<name>`" heading in docs/skills.md, per command or
#         --option of the usage lines with no table row in docs/board-reference.md, per skill or
#         command not named under "## Find a feature" in README.md, and one for a README.md over
#         150 lines.
#         "sherpa help" needs no README entry: no reader looks for it as a feature.
#         using-sherpa is no user skill: the model reads it, users do not call it.
# Exit:   0 when there is nothing to report, 1 otherwise. An empty list of skills, commands or
#         options is reported too, so a moved source cannot pass with nothing checked.
set -euo pipefail
export LC_ALL=C

cd "${REPO_ROOT:-$(dirname "${BASH_SOURCE[0]}")/../..}"

limit=150
where='(AGENTS.md "Where docs go")'
found=0
report() { echo "$1"; found=1; }

# named <name> <text>: the name occurs whole, not inside a longer word, option or path.
named() { grep -qE -- "(^|[^A-Za-z0-9_./-])$1(\$|[^A-Za-z0-9_/-])" <<<"$2"; }

# row <name>: a table row of docs/board-reference.md starts with `<name>`, arguments or not.
row() { grep -qE -- "^\| \`$1( [^\`]*)?\` *\|" <<<"$reference"; }

skills=""
for dir in skills/*/; do
  name="$(basename "$dir")"
  [[ ! -d "$dir" || "$name" == using-sherpa ]] || skills+="$name "
done
usage="$(awk '/^# Input:/ { exit } /^# Usage:/ { on = 1 } on' bin/sherpa)"
commands="$(sed -nE 's/^#( Usage:)? +sherpa +([a-z][a-z-]*).*/\2/p' <<<"$usage" | sort -u)"
options="$(grep -oE -- '--[a-z][a-z-]*' <<<"$usage" | sort -u || true)"
reference="$(cat docs/board-reference.md)"
index="$(awk '/^## / { on = ($0 == "## Find a feature") } on' README.md)"

[[ -n "$index" ]] || report 'README.md: no "## Find a feature" section'

[[ -n "$skills" ]] || report "skills/: no user skill folder found, skills not checked"
for skill in $skills; do
  grep -qxF -- "## \`/$skill\`" docs/skills.md ||
    report "docs/skills.md: no heading \"## \`/$skill\`\" for skills/$skill $where"
  named "/$skill" "$index" || report "README.md: /$skill is not named under \"## Find a feature\" $where"
done

[[ -n "$commands" ]] || report "bin/sherpa: no command found in the usage lines, commands not checked"
for cmd in $commands; do
  row "sherpa $cmd" || report "docs/board-reference.md: no table row for sherpa $cmd $where"
  [[ "$cmd" == help ]] || named "sherpa $cmd" "$index" ||
    report "README.md: sherpa $cmd is not named under \"## Find a feature\" $where"
done

[[ -n "$options" ]] || report "bin/sherpa: no --option found in the usage lines, options not checked"
for option in $options; do
  row "$option" || report "docs/board-reference.md: no table row for $option $where"
done

lines="$(awk 'END { print NR }' README.md)"
[[ "$lines" -le "$limit" ]] ||
  report "README.md: $lines lines, limit $limit: move text to the page that owns it $where"

exit "$found"
