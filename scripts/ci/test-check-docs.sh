#!/usr/bin/env bash
# Usage: test-check-docs.sh
# Input:  none; runs check-docs.sh on temp fixtures. No framework.
# Output: "PASS: check-docs cases" or FAIL lines plus "FAILED".
# Exit:   0 when every case passes, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
check="$here/check-docs.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
# Helpers from lib/assert.sh: assert_contains, assert_exit.
source "$here/../lib/assert.sh"

# run_case <name> <README text> [docs/page.md text] -> sets rc and out.
run_case() {
  mkdir -p "$tmp/$1/docs"
  printf '%s\n' "$2" >"$tmp/$1/README.md"
  [ "$#" -lt 3 ] || printf '%s\n' "$3" >"$tmp/$1/docs/page.md"
  out=$(REPO_ROOT="$tmp/$1" "$check" 2>&1)
  rc=$?
}

run_case missing '[gone](docs/gone.md)'
assert_exit missing-file-exit-1 "$rc" 1
assert_contains missing-file-reported "$out" "README.md:1: missing file: docs/gone.md"

run_case anchor '[page](docs/page.md#nope)' '# Title'
assert_exit bad-anchor-exit-1 "$rc" 1
assert_contains bad-anchor-reported "$out" "bad anchor: docs/page.md#nope"

fenced=$'# Title\n\n```markdown\n# Fix the widget cache\n```\n\n1. step\n\n   ~~~\n   ## Answers\n   ~~~'
run_case fence '[p](docs/page.md#fix-the-widget-cache) [q](docs/page.md#answers)' "$fenced"
assert_exit fenced-anchor-exit-1 "$rc" 1
assert_contains fenced-anchor-reported "$out" "bad anchor: docs/page.md#fix-the-widget-cache"
assert_contains indented-fence-reported "$out" "bad anchor: docs/page.md#answers"

run_case unlinked 'no links here' '# Title'
assert_exit unlinked-exit-1 "$rc" 1
assert_contains unlinked-reported "$out" "docs/page.md: not linked from README.md"

# Backticks and dots in headings, a repeated heading, a link back from docs/,
# a level-6 heading, a heading after a closed code fence.
headings=$'# Title\n#### `sherpa board` and `sherpa release`\n### settings.yaml\n## Limits\n## Limits\n[up](../README.md#top) [own](#limits-1)\n###### Deep\n```\ncode\n```\n## After'
run_case good $'# Top\n[a](docs/page.md#sherpa-board-and-sherpa-release)\n[`b`](docs/page.md#settingsyaml) [c](./docs/page.md#limits-1) [web](https://example.com/x.md#y)\n[d](docs/page.md#deep) [e](docs/page.md#after)' "$headings"
assert_exit good-exit-0 "$rc" 0

# Text that only looks like a link is not checked.
run_case code $'`[x](nope.md)`\n\n```\n[y](nope.md)\n```'
assert_exit code-links-ignored "$rc" 0

# A broken link in AGENTS.md or packs/README.md also fails.
mkdir -p "$tmp/others/packs"
printf '[a](gone.md)\n' >"$tmp/others/AGENTS.md"
printf '[b](../gone.md)\n' >"$tmp/others/packs/README.md"
run_case others 'clean'
assert_exit others-exit-1 "$rc" 1
assert_contains agents-reported "$out" "AGENTS.md:1: missing file: gone.md"
assert_contains packs-reported "$out" "packs/README.md:1: missing file: ../gone.md"

[ "$fail" -eq 0 ] && echo "PASS: check-docs cases" || echo "FAILED"
exit "$fail"
