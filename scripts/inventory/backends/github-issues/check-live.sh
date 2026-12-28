#!/usr/bin/env bash
# Usage: check-live.sh <owner/repo>
# Input:  a real GitHub repo you may push to; `gh` logged in. Run by hand, never in CI: it writes to
#   the repo. It takes one claim ref under refs/sherpa/claims/ for a made-up issue number of nine
#   digits, and deletes only a ref that still holds a commit this run made.
# Output: one "PASS: <check>" or "FAIL: <check>" line per check: take, second take refused, foreign
#   drop refused, drop.
# Exit:   0 every check passed; 1 a check failed, or the claim could not be removed (the line names
#   the ref to delete by hand); 2 usage.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$here/claim.sh"

[ $# -eq 1 ] && [[ $1 =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] ||
  { echo "usage: check-live.sh <owner/repo>" >&2; exit 2; }
url=https://github.com/$1
n=$((900000000 + RANDOM * 1000 + RANDOM % 1000))
ref=refs/sherpa/claims/$n
tmp=$(mktemp -d) || exit 1
failed=0

# drops whatever this run's two takers recorded and is still there
cleanup() {
  local rc=$? record sha claims
  trap '' INT TERM
  for record in "$tmp/first" "$tmp/second"; do
    [ -f "$record" ] && read -r sha _ <"$record" || continue
    if ! claims=$(github_issues_claim_list "$url"); then
      echo "FAIL: cleanup: cannot read $url; if $ref holds $sha, delete it by hand"; rc=1
    elif grep -qxF "$n $sha" <<<"$claims" && ! github_issues_claim_drop "$url" "$n" "$sha"; then
      echo "FAIL: cleanup: $ref is still on $url; delete it by hand"; rc=1
    fi
  done
  rm -rf "$tmp"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check() { # <label> <status>
  if [ "$2" -eq 0 ]; then echo "PASS: $1"; else echo "FAIL: $1"; failed=1; fi
}
# holds_first: the claim still holds the first taker's commit
holds_first() { github_issues_claim_holds "$url" "$n" "$tmp/first"; }

github_issues_claim_take "$url" "$n" frame "$tmp/first" && holds_first
rc=$?; check "take $ref" "$rc"
[ "$rc" -eq 0 ] || exit 1

github_issues_claim_take "$url" "$n" frame "$tmp/second"
[ $? -eq 1 ] && holds_first; check "second take refused" $?

github_issues_claim_drop "$url" "$n" 1111111111111111111111111111111111111111
[ $? -eq 1 ] && holds_first; check "foreign drop refused" $?

read -r sha _ <"$tmp/first"
github_issues_claim_drop "$url" "$n" "$sha" && claims=$(github_issues_claim_list "$url") &&
  ! grep -q "^$n " <<<"$claims"
check "drop" $?
exit "$failed"
