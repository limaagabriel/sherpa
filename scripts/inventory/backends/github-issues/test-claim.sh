#!/usr/bin/env bash
# Usage: test-claim.sh
# Input:  none; builds a bare repo in a temp dir, reached through url.<path>.insteadOf in the temp
#   HOME's git config. Needs git. Never touches the network.
# Output: "PASS: all claim cases" or FAIL lines plus "FAILED".
# Exit:   0 when every case passes, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
source "$here/../../../lib/assert.sh"
source "$here/claim.sh"

export HOME="$tmp/home" GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
mkdir -p "$HOME"
url=https://github.invalid/o/r
remote="$tmp/remote.git"
git init -q --bare "$remote"
git config --global url."$remote".insteadOf "$url"
# personal settings that must not reach a claim commit
git config --global user.name "Jane Person"
git config --global user.email jane@laptop.example
git config --global commit.gpgsign true
git config --global gpg.program false
# holds every push long enough for two takers to overlap, and counts the pushes that got this far
mkdir -p "$remote/hooks"
printf '#!/bin/sh\necho push >>"%s"\nsleep 0.05\n' "$tmp/pushes" >"$remote/hooks/pre-receive"
chmod +x "$remote/hooks/pre-receive"

ref_sha() { git -C "$remote" rev-parse -q --verify "refs/sherpa/claims/$1"; } # <n>
rec_sha() { cut -d' ' -f1 "$1" 2>/dev/null; }                                # <record file>
# take <n> <record>: as the loop would call it, in its own shell under set -euo pipefail
take() { bash -c 'set -euo pipefail; source "$1"; github_issues_claim_take "$2" "$3" frame "$4"' bash "$here/claim.sh" "$url" "$@"; }

# one winner in every race, and only its record is left
for i in $(seq 1 50); do
  take "$i" "$tmp/a" 2>/dev/null & a=$!
  take "$i" "$tmp/b" 2>/dev/null & b=$!
  wait "$a"; ra=$?; wait "$b"; rb=$?
  case "$ra $rb" in
    "0 1") won=$tmp/a lost=$tmp/b ;;
    "1 0") won=$tmp/b lost=$tmp/a ;;
    *) echo "FAIL [race $i]: exits $ra $rb"; fail=1; continue ;;
  esac
  assert_eq "race $i ref is the winner's" "$(ref_sha "$i")" "$(rec_sha "$won")"
  [ ! -e "$lost" ] || { echo "FAIL [race $i]: the loser kept its record"; fail=1; }
  rm -f "$tmp/a" "$tmp/b"
done
[ "$(wc -l <"$tmp/pushes")" -gt 50 ] || { echo "FAIL [race]: no two pushes ever overlapped"; fail=1; }

# the record and the commit
take 100 "$tmp/a" >"$tmp/out" 2>&1; assert_exit "take exit" $? 0
assert_eq "take is silent" "$(cat "$tmp/out")" ""
sha=$(ref_sha 100)
assert_eq "record" "$(cat "$tmp/a")" "$sha $(ps -o pgid= -p $$ | tr -d ' ') frame"
commit=$(git -C "$remote" cat-file commit "$sha")
assert_not_contains "no parent" "$commit" "parent "
assert_contains "empty tree" "$commit" "tree 4b825dc642cb6eb9a060e54bf8d69288fbee4904"
assert_contains "author" "$commit" "author sherpa <sherpa@sherpa.invalid>"
assert_contains "committer" "$commit" "committer sherpa <sherpa@sherpa.invalid>"
assert_not_contains "no user name" "$commit" "Jane"
assert_not_contains "no user email" "$commit" "laptop"
assert_not_contains "no signature" "$commit" "gpgsig"
assert_not_contains "no hostname" "$commit" "$(uname -n)"
github_issues_claim_holds "$url" 100 "$tmp/a"; assert_exit "holds exit" $? 0

# a second claim is refused and changes nothing
err=$(take 100 "$tmp/b" 2>&1); assert_exit "second take exit" $? 1
assert_contains "second take reason" "$err" "claim for issue 100 not taken"
assert_eq "second take ref" "$(ref_sha 100)" "$sha"
[ ! -e "$tmp/b" ] || { echo "FAIL [second take]: record left"; fail=1; }

# a drop or a holds with another commit is refused
other=1111111111111111111111111111111111111111
err=$(github_issues_claim_drop "$url" 100 "$other" 2>&1); assert_exit "foreign drop exit" $? 1
assert_contains "foreign drop reason" "$err" "not dropped"
assert_eq "foreign drop ref" "$(ref_sha 100)" "$sha"
github_issues_claim_drop "$url" 100 "" 2>/dev/null; assert_exit "empty sha drop exit" $? 1
assert_eq "empty sha drop ref" "$(ref_sha 100)" "$sha"
echo "$other 1 frame" >"$tmp/b"
github_issues_claim_holds "$url" 100 "$tmp/b"; assert_exit "foreign holds exit" $? 1
github_issues_claim_holds "$url" 100 "$tmp/none"; assert_exit "no record holds exit" $? 1
rm -f "$tmp/b"

# list: exact claim names only
take 101 "$tmp/b" 2>/dev/null
git -C "$remote" update-ref refs/heads/refs/sherpa/claims/999 "$sha"
claims=$(github_issues_claim_list "$url" | grep -E '^(100|101|999) ')
assert_eq "list" "$claims" "100 $sha
101 $(rec_sha "$tmp/b")"
github_issues_claim_drop "$url" 101 "$(rec_sha "$tmp/b")"; assert_exit "drop exit" $? 0
assert_eq "dropped" "$(ref_sha 101)" ""
github_issues_claim_holds "$url" 100 "$tmp/a"; assert_exit "other claim untouched" $? 0
github_issues_claim_drop "$url" 101 "$(rec_sha "$tmp/b")" 2>/dev/null; assert_exit "drop twice exit" $? 1
github_issues_claim_holds "$url" 101 "$tmp/b"; assert_exit "holds after drop" $? 1
take 101 "$tmp/b" 2>/dev/null; assert_exit "take after drop" $? 0

# unclear push: a git in front of the real one fails the push, with or without doing it first
mkdir -p "$tmp/bin"
cat >"$tmp/bin/git" <<'WRAP'
#!/usr/bin/env bash
case " $* " in
  *" push "*)
    printf '%s|prompt=%s|ssh=%s,%s\n' "$*" "${GIT_TERMINAL_PROMPT:-}" "${SSH_ASKPASS:-}" "${SSH_ASKPASS_REQUIRE:-}" >"$WRAP_DIR/args"
    cp "$WRAP_RECORD" "$WRAP_DIR/seen" 2>/dev/null
    [ "$WRAP_PUSH" != lands ] || "$REAL_GIT" "$@"
    echo "fatal: the connection dropped" >&2; exit 128 ;;
  *" ls-remote "*)
    [ "$WRAP_LS" != fails ] || { echo "fatal: no route" >&2; exit 128; } ;;
esac
exec "$REAL_GIT" "$@"
WRAP
chmod +x "$tmp/bin/git"
real_git=$(command -v git)
unclear() { # <push: lands|lost> <ls: works|fails> <n>: take through the wrapper, record in $tmp/u
  rm -f "$tmp/u" "$tmp/seen"
  err=$(PATH="$tmp/bin:$PATH" REAL_GIT=$real_git WRAP_DIR=$tmp WRAP_RECORD=$tmp/u WRAP_PUSH=$1 WRAP_LS=$2 \
    take "$3" "$tmp/u" 2>&1); rc=$?
}

unclear lands works 200; assert_exit "unclear landed exit" "$rc" 0
assert_eq "unclear landed record" "$(rec_sha "$tmp/u")" "$(ref_sha 200)"
assert_eq "record written before the push" "$(cat "$tmp/seen" 2>/dev/null)" "$(cat "$tmp/u")"
# the empty helper first: without it the user's own helpers would be handed the gh token to store
assert_contains "gh credential helper only" "$(cat "$tmp/args")" "credential.helper= -c credential.helper=!gh auth git-credential"
assert_contains "no prompt" "$(cat "$tmp/args")" "|prompt=0"
assert_contains "no ssh prompt" "$(cat "$tmp/args")" "|ssh=false,force"

unclear lost works 201; assert_exit "unclear lost exit" "$rc" 1
assert_contains "unclear lost reason" "$err" "the connection dropped"
[ ! -e "$tmp/u" ] || { echo "FAIL [unclear lost]: record left"; fail=1; }

unclear lands fails 202; assert_exit "unreadable exit" "$rc" 1
assert_contains "unreadable reason" "$err" "record kept"
assert_eq "unreadable record" "$(rec_sha "$tmp/u")" "$(ref_sha 202)"

# GitHub unreadable
git config --global url."$tmp/gone.git".insteadOf https://github.invalid/o/gone
# the stage a claim names
assert_eq "stage" "$(github_issues_claim_stage "$url" 100 "$sha")" frame
err=$(github_issues_claim_stage "$url" 100 "$(printf '%040d' 1)" 2>&1); assert_exit "stage changed exit" $? 1
assert_eq "stage changed" "$err" "github-issues: the claim of issue 100 changed meanwhile"
forged=$(git -C "$remote" commit-tree "$(git -C "$remote" mktree </dev/null)" -m forged -m $'stage shape\nstage implement')
git -C "$remote" update-ref refs/sherpa/claims/300 "$forged"
err=$(github_issues_claim_stage "$url" 300 "$forged" 2>&1); assert_exit "two stages exit" $? 1
assert_contains "two stages" "$err" "the claim of issue 300 does not name one stage"

github_issues_claim_list https://github.invalid/o/gone >/dev/null 2>&1; assert_exit "list unreadable exit" $? 1
github_issues_claim_holds https://github.invalid/o/gone 100 "$tmp/a" >/dev/null 2>&1
assert_exit "holds unreadable exit" $? 2

[ "$fail" -eq 0 ] && echo "PASS: all claim cases" || echo "FAILED"
exit "$fail"
