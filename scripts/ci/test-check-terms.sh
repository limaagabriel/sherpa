#!/usr/bin/env bash
# Usage: test-check-terms.sh
# Input:  none; runs check-terms.sh on temp git fixtures. No framework.
# Output: "PASS: check-terms cases" or FAIL lines plus "FAILED".
# Exit:   0 when every case passes, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
guard="$here/check-terms.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
# Helpers from lib/assert.sh: assert_contains, assert_exit.
source "$here/../lib/assert.sh"

# dirty fixture (contains "appetite") -> exit 1.
mkdir -p "$tmp/rt-dirty/skills"
(cd "$tmp/rt-dirty" && git init -q && printf 'This plan has appetite for scope.\n' >skills/dirty.md && git add -A)
printf '\\bappetite\\b\n' >"$tmp/terms.txt"
REPO_ROOT="$tmp/rt-dirty" TERMS_FILE="$tmp/terms.txt" SCAN_PATHS="skills" "$guard" >"$tmp/rt-dirty.out" 2>&1
assert_exit rt-dirty-exit-1 "$?" 1
assert_contains rt-dirty-reports-hit "$(cat "$tmp/rt-dirty.out")" "appetite"

# clean fixture -> exit 0.
mkdir -p "$tmp/rt-clean/skills"
(cd "$tmp/rt-clean" && git init -q && printf 'Nothing retired in here.\n' >skills/clean.md && git add -A)
REPO_ROOT="$tmp/rt-clean" TERMS_FILE="$tmp/terms.txt" SCAN_PATHS="skills" "$guard" >"$tmp/rt-clean.out" 2>&1
assert_exit rt-clean-exit-0 "$?" 0

# real terms file: each planted relative script call or old root placeholder -> exit 1.
plant() {
  mkdir -p "$tmp/$1/skills"
  (cd "$tmp/$1" && git init -q && printf '%s\n' "$2" >skills/planted.md && git add -A)
  REPO_ROOT="$tmp/$1" TERMS_FILE="$here/retired-terms.txt" SCAN_PATHS="skills" "$guard" >"$tmp/$1.out" 2>&1
}
plant rt-pack 'run `bash scripts/pack/load-layer.sh <configPath>` first'
assert_exit rt-pack-call-exit-1 "$?" 1
plant rt-guard 'run `bash scripts/guardrails/run.sh <configPath> end`'
assert_exit rt-guardrails-call-exit-1 "$?" 1
plant rt-bare 'from `guardrails/list.sh <configPath> step skill`'
assert_exit rt-bare-guardrails-exit-1 "$?" 1
plant rt-root 'run `bash <plugin root>/scripts/pack/find-skill.sh x`'
assert_exit rt-placeholder-exit-1 "$?" 1
plant rt-ok 'run `bash <sherpa root>/scripts/guardrails/list.sh <configPath>`'
assert_exit rt-rooted-call-exit-0 "$?" 0

# default scan list: a retired term in docs/ -> exit 1.
mkdir -p "$tmp/rt-docs/docs"
(cd "$tmp/rt-docs" && git init -q && printf 'This plan has appetite for scope.\n' >docs/page.md && git add -A)
env -u SCAN_PATHS REPO_ROOT="$tmp/rt-docs" TERMS_FILE="$tmp/terms.txt" "$guard" >"$tmp/rt-docs.out" 2>&1
assert_exit rt-docs-default-exit-1 "$?" 1
assert_contains rt-docs-reports-hit "$(cat "$tmp/rt-docs.out")" "appetite"

[ "$fail" -eq 0 ] && echo "PASS: check-terms cases" || echo "FAILED"
exit "$fail"
