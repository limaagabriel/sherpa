#!/usr/bin/env bash
# Usage: test-check-docs-coverage.sh
# Input:  none; runs check-docs-coverage.sh on temp fixtures. No framework.
# Output: "PASS: check-docs-coverage cases" or FAIL lines plus "FAILED".
# Exit:   0 when every case passes, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
check="$here/check-docs-coverage.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
# Helpers from lib/assert.sh: assert_eq, assert_exit.
source "$here/../lib/assert.sh"

# put <file of the fixture> <line>...: (over)write it.
put() { local file=$dir/$1; shift; mkdir -p "$(dirname "$file")"; printf '%s\n' "$@" >"$file"; }

# fixture <name>: a repo that passes; each case then breaks one thing in it.
fixture() {
  dir=$tmp/$1
  mkdir -p "$dir/skills/shape" "$dir/skills/using-sherpa"
  put bin/sherpa '#!/usr/bin/env bash' '# Usage: sherpa init [--backend <type>] [--backend-repository <url>]' \
    '#        sherpa help' '# Input:  --no-option' '#        sherpa nocommand'
  put docs/skills.md '## `/shape`'
  put docs/board-reference.md '| `sherpa init [<project>]` | |' '| `sherpa help` | |' \
    '| `--backend <type>` | |' '| `--backend-repository` | |'
  index=('## Find a feature' '| `/shape <task>` |' '| `sherpa init` |')
  put README.md "${index[@]}"
}

# expect <label> <exit> <whole output>
expect() {
  out=$(REPO_ROOT="$dir" "$check" 2>&1)
  assert_exit "$1" "$?" "$2"
  assert_eq "$1" "$out" "$3"
}

why='(AGENTS.md "Where docs go")'
fixture good # README.md at the limit, 150 lines
for _ in {4..150}; do echo; done >>"$dir/README.md"
expect good 0 ''
echo >>"$dir/README.md"
expect long-readme 1 "README.md: 151 lines, limit 150: move text to the page that owns it $why"

fixture no-entry; put docs/skills.md '## `/shaper`' 'Call `/shape`.'
expect no-entry 1 "docs/skills.md: no heading \"## \`/shape\`\" for skills/shape $why"

fixture skill-not-indexed
put README.md '## Find a feature' '`/shaper`, bin/shape, skills/shape/SKILL.md, `sherpa init`' '## Layout' '/shape'
expect skill-not-indexed 1 "README.md: /shape is not named under \"## Find a feature\" $why"

fixture command-not-indexed
put README.md '## Find a feature' '`/shape`, `sherpa initial`' '## Layout' 'sherpa init'
expect command-not-indexed 1 "README.md: sherpa init is not named under \"## Find a feature\" $why"

fixture command-mentioned; put docs/board-reference.md '| `sherpa initial` | `sherpa init` |' \
  '| `sherpa help` | after `sherpa init` |' '| `--backend` | |' '| `--backend-repository` | |'
expect command-mentioned 1 "docs/board-reference.md: no table row for sherpa init $why"

fixture help-mentioned; put docs/board-reference.md '| `sherpa init` | like `sherpa help` |' \
  '| `--backend` | |' '| `--backend-repository` | |'
expect help-mentioned 1 "docs/board-reference.md: no table row for sherpa help $why"

fixture option-mentioned; put docs/board-reference.md '| `sherpa init` | `--backend` |' \
  '| `sherpa help` | |' '| `--backend-repository` | needs `--backend` |'
expect option-mentioned 1 "docs/board-reference.md: no table row for --backend $why"

fixture usage-moved; put bin/sherpa '#!/usr/bin/env bash' '# sherpa init --backend <type>'
expect usage-moved 1 $'bin/sherpa: no command found in the usage lines, commands not checked\nbin/sherpa: no --option found in the usage lines, options not checked'

fixture no-skills; rmdir "$dir/skills/shape"
expect no-skills 1 'skills/: no user skill folder found, skills not checked'

fixture no-index; put README.md '## Features' '/shape, sherpa init'
expect no-index 1 "README.md: no \"## Find a feature\" section
README.md: /shape is not named under \"## Find a feature\" $why
README.md: sherpa init is not named under \"## Find a feature\" $why"

[ "$fail" -eq 0 ] && echo "PASS: check-docs-coverage cases" || echo "FAILED"
exit "$fail"
