#!/usr/bin/env bash
# Usage: test-sync-branch.sh
# Input:  none; builds a bare `origin` and clones of it in a temp dir, with HOME and git config
#   inside it. Needs git. Never touches the network.
# Output: "PASS: all sync-branch cases" or FAIL lines plus "FAILED".
# Exit:   0 when every case passes, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
source "$here/../../../lib/assert.sh"

export HOME="$tmp/home" GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_INDEX_FILE GIT_NAMESPACE
mkdir -p "$HOME" "$tmp/hooks"
git config --global user.name test
git config --global user.email test@test.invalid
git config --global init.defaultBranch main
git config --global core.hooksPath "$tmp/hooks"
# the user's pre-push hook: counts its runs, records how git was told to prompt, refuses on demand
cat >"$tmp/hooks/pre-push" <<EOF
#!/bin/sh
echo run >>"$tmp/hook-runs"
echo "\$GIT_TERMINAL_PROMPT|\${GIT_ASKPASS-unset}|\$SSH_ASKPASS|\$SSH_ASKPASS_REQUIRE|\$GCM_INTERACTIVE" >"$tmp/hook-env"
[ ! -e "$tmp/refuse" ] || { echo "! hook says no"; exit 1; }
EOF
chmod +x "$tmp/hooks/pre-push"

origin=$tmp/origin.git
git init -q --bare "$origin"
git -C "$origin" config core.hooksPath "$origin/hooks"

commit() { # <dir> <file> <content>
  printf '%s\n' "$3" >"$1/$2" && git -C "$1" add -f "$2" && git -C "$1" commit -qm "$2 $3"
}
head_of() { git -C "$1" rev-parse HEAD; }
on_origin() { git -C "$origin" rev-parse -q --verify "refs/heads/$1"; } # <branch>; empty when absent
origin_refs() { git -C "$origin" for-each-ref --format='%(refname) %(objectname)'; }
hook_runs() { wc -l <"$tmp/hook-runs" 2>/dev/null | tr -d ' ' || echo 0; }
clone() { git clone -q "$origin" "$tmp/$1" 2>/dev/null; }                      # <name>
worktree() { git -C "$tmp/$1" worktree add -q -b "$2" "$tmp/wt/$1-$2" "${@:3}" >/dev/null 2>&1 && # <clone> <id> [<start>]
  echo "$tmp/wt/$1-$2"; }
# everything a refused move must leave alone
state() { # <worktree>
  git -C "$1" symbolic-ref -q HEAD; head_of "$1"; git -C "$1" status --porcelain --ignored
  git -C "$1" diff; git -C "$1" diff --cached; cat "$1"/* 2>/dev/null
}

reasons=()
# run <function> <args>: as a bare call under set -euo pipefail, so an unguarded failure aborts it.
# Sets rc and why; why also holds anything the function wrote to stdout.
run() {
  why=$(bash -c 'set -euo pipefail; source "$1"; shift
    trap '\''printf %s "$GITHUB_ISSUES_BRANCH_ERR"'\'' EXIT
    "$@"' bash "$here/sync-branch.sh" "github_issues_branch_$1" "${@:2}" 2>"$tmp/err")
  rc=$?
  [ -z "$why" ] || reasons+=("$why")
}
ok() { # <label> <function> <args>
  run "${@:2}"
  assert_eq "$1: exit and reason" "$rc $why" "0 "
}
refused() { # <label> <part of the reason> <function> <args>
  run "${@:3}"
  assert_exit "$1" "$rc" 1
  assert_contains "$1: reason" "$why" "$2"
}
# kept <label> <part of the reason> <worktree> <function> <args>: refused, and the worktree is as before
kept() {
  local before; before=$(state "$3")
  refused "$1" "$2" "${@:4}"
  assert_eq "$1: left as it was" "$(state "$3")" "$before"
}

clone seed
commit "$tmp/seed" f one
commit "$tmp/seed" g one
commit "$tmp/seed" h one
commit "$tmp/seed" r renamed
mkdir "$tmp/seed/[d]" && commit "$tmp/seed" "[d]/x" one
git -C "$tmp/seed" push -q origin main 2>/dev/null
rm -f "$tmp/hook-runs"
clone a
clone b

# a second clone continues the first one's branch, and the first one gets it back
id=sherpa-o-r-1
wa=$(worktree a $id); wb=$(worktree b $id)
ok "A on its branch" on "$wa" $id
commit "$wa" f from-a
sha=$(head_of "$wa")
ok "A out" out "$tmp/a" $id
assert_eq "A out: origin" "$(on_origin $id)" "$sha"
assert_eq "A out: git never prompts" "$(cat "$tmp/hook-env")" "0||false|force|never"
ok "B in" in "$wb" $id "$sha"
assert_eq "B has A's commit" "$(head_of "$wb")" "$sha"
commit "$wb" g from-b
sha_b=$(head_of "$wb")
ok "B out" out "$tmp/b" $id
runs=$(hook_runs)
ok "A out while origin is ahead" out "$tmp/a" $id
assert_eq "nothing to push: origin" "$(on_origin $id)" "$sha_b"
assert_eq "nothing to push: no push" "$(hook_runs)" "$runs"
ok "A in" in "$wa" $id "$sha_b"
assert_eq "A has B's commit" "$(head_of "$wa")" "$sha_b"
ok "A in with an earlier recorded commit" in "$wa" $id "$sha"
commit "$wa" f unpushed
sha=$(head_of "$wa")
ok "origin already in HEAD" in "$wa" $id "$sha_b"
assert_eq "origin already in HEAD: kept" "$(head_of "$wa")" "$sha"

# both sides have commits of their own
commit "$wb" g diverged
ok "A out again" out "$tmp/a" $id
kept "diverged" "different commits" "$wb" in "$wb" $id ""
before=$(origin_refs)
refused "push of a diverged branch" "origin refused the push" out "$tmp/b" $id
assert_eq "push of a diverged branch: origin" "$(origin_refs)" "$before"

# recorded code that origin does not have
kept "recorded commit only here" "lacks the commit" "$wb" in "$wb" $id "$(head_of "$wb")"
kept "recorded commit unknown" "lacks the commit" "$wa" in "$wa" $id "$(printf '%040d' 1)"

# no branch on origin
id=sherpa-o-r-2
wb=$(worktree b $id)
ok "absent, nothing recorded" in "$wb" $id ""
refused "absent, code recorded" "origin has no branch" in "$wb" $id "$(head_of "$wb")"
ok "a stage without commits" out "$tmp/b" $id
assert_eq "a stage without commits: no branch" "$(on_origin $id)" ""

# unreachable is not absent
git -C "$tmp/b" remote set-url origin "$tmp/nowhere.git"
refused "unreachable in" "Could not read" in "$wb" $id ""
refused "unreachable out" "Could not read" out "$tmp/b" $id
git -C "$tmp/b" remote set-url origin "$origin"

# a later call in the same shell reuses nothing an earlier one read
twice() { # <label> <clone> <function> <args>: once with origin reachable, then without
  why=$(bash -c 'set -euo pipefail; source "$1"; clone=$2 nowhere=$3; shift 3
    "$@"
    git -C "$clone" remote set-url origin "$nowhere"
    "$@" || echo "$GITHUB_ISSUES_BRANCH_ERR"' bash "$here/sync-branch.sh" "$tmp/$2" "$tmp/nowhere.git" \
    "github_issues_branch_$3" "${@:4}" 2>/dev/null)
  assert_contains "$1" "$why" "Could not read"
  git -C "$tmp/$2" remote set-url origin "$origin"
}
twice "unreachable after a read: in" b in "$wb" $id ""
twice "unreachable after a read: out" b out "$tmp/b" $id

# not on the ticket's branch
git -C "$wb" checkout -q --detach
refused "detached on" "not on the ticket's branch" on "$wb" $id
kept "detached in" "not on the ticket's branch" "$wb" in "$wb" $id ""
git -C "$wb" checkout -q -b elsewhere
refused "wrong branch on" "not on the ticket's branch" on "$wb" $id
kept "wrong branch in" "not on the ticket's branch" "$wb" in "$wb" $id ""
refused "no worktree" "not on the ticket's branch" on "$tmp/no-such-dir" $id

# only ticket IDs are pushed
before=$(origin_refs)
commit "$tmp/a" g unpushed-main
for bad in main sherpa-r-1 sherpa-o-r-012 Sherpa-o-r-1 "sherpa-o-r-1 x" xsherpa-o-r-1; do
  refused "bad ID $bad" "not a GitHub ticket ID" out "$tmp/a" "$bad"
done
refused "no local branch" "no branch for this ticket" out "$tmp/a" sherpa-o-r-999
assert_eq "refused IDs: origin" "$(origin_refs)" "$before"

# the main checkout's unpushed commits are not the stage's
id=sherpa-o-r-3
w=$(worktree a $id)
ok "no commits over an unpushed main" out "$tmp/a" $id
assert_eq "no commits over an unpushed main: no branch" "$(on_origin $id)" ""
commit "$w" f three
ok "commits over an unpushed main" out "$tmp/a" $id
assert_eq "commits over an unpushed main: pushed" "$(on_origin $id)" "$(head_of "$w")"

# the branch was brought up to origin's main, never fetched here, and the main checkout sits elsewhere
clone d
commit "$tmp/seed" g two
git -C "$tmp/seed" push -q origin main 2>/dev/null
git -C "$tmp/d" reset -q --hard origin/main
git -C "$tmp/seed" push -q origin main 2>/dev/null
id=sherpa-o-r-4
w=$(worktree d $id)
git -C "$tmp/d" checkout -q -b older HEAD~1
commit "$tmp/seed" g three
git -C "$tmp/seed" push -q origin main 2>/dev/null
git -C "$w" pull -q --ff-only origin main
git -C "$tmp/d" update-ref -d refs/remotes/origin/main
ok "no commits, unfetched origin" out "$tmp/d" $id
assert_eq "no commits, unfetched origin: no branch" "$(on_origin $id)" ""

# the commit a branch was created from is not the stage's, wherever the main checkout went since
clone p
git -C "$tmp/p" checkout -q -b private
commit "$tmp/p" g private-unpushed
id=sherpa-o-r-40
w=$(worktree p $id)
git -C "$tmp/p" checkout -q main
ok "no commits after a switch" out "$tmp/p" $id
assert_eq "no commits after a switch: no branch" "$(on_origin $id)" ""
commit "$w" f forty
ok "commits after a switch" out "$tmp/p" $id
assert_eq "commits after a switch: pushed" "$(on_origin $id)" "$(head_of "$w")"

# an expired reflog starts at a stage commit, which must not pass for the creation point
git -C "$tmp/p" checkout -q private
id=sherpa-o-r-41
w=$(worktree p $id)
git -C "$tmp/p" checkout -q main
commit "$w" f forty-one
git -C "$tmp/p" reflog delete "refs/heads/$id@{1}"
ok "expired reflog" out "$tmp/p" $id
assert_eq "expired reflog: pushed" "$(on_origin $id)" "$(head_of "$w")"

# a branch brought up to the main checkout's unpushed commits, or to origin's, has none of its own
id=sherpa-o-r-42
w=$(worktree p $id)
commit "$tmp/p" g unpushed-later
git -C "$w" merge -q --ff-only main
ok "up to an unpushed main" out "$tmp/p" $id
assert_eq "up to an unpushed main: no branch" "$(on_origin $id)" ""

# two repositories' issue 12 give two branches
for id in sherpa-o-one-12 sherpa-o-two-12; do
  w=$(worktree d $id)
  commit "$w" f "$id"
  ok "$id out" out "$tmp/d" $id
  assert_eq "$id on origin" "$(on_origin $id)" "$(head_of "$w")"
done

# push failures
id=sherpa-o-r-5
w=$(worktree d $id)
commit "$w" f five
before=$(origin_refs)
touch "$tmp/refuse"
refused "hook refusal" "pre-push hook" out "$tmp/d" $id
rm "$tmp/refuse"
printf '#!/bin/sh\nexit 1\n' >"$origin/hooks/pre-receive"
chmod +x "$origin/hooks/pre-receive"
refused "origin's own rule" "origin refused the push" out "$tmp/d" $id
rm "$origin/hooks/pre-receive"
git -C "$tmp/d" config remote.origin.pushurl "$tmp/nowhere.git"
refused "push cannot reach" "Could not push" out "$tmp/d" $id
git -C "$tmp/d" config --unset remote.origin.pushurl
assert_eq "failed pushes: origin" "$(origin_refs)" "$before"
TMPDIR="$tmp/no-such-dir" run out "$tmp/d" $id
assert_eq "push without a temp dir" "$rc $why" "0 "
# with no trace a failed push is still reported, and nothing is read from stdin as one
commit "$w" f five-more
git -C "$tmp/d" config remote.origin.pushurl "$tmp/nowhere.git"
TMPDIR="$tmp/no-such-dir" run out "$tmp/d" $id <<'TRACE'
{"event":"child_start","sid":"s","child_id":0,"hook_name":"pre-push"}
{"event":"child_exit","sid":"s","child_id":0,"code":1}
TRACE
assert_contains "failed push without a temp dir" "$why" "Could not push"
git -C "$tmp/d" config --unset remote.origin.pushurl

# the user's push settings add no other ref
clone e
id=sherpa-o-r-6
w=$(worktree e $id)
commit "$w" f six
git -C "$w" tag -a -m t annotated
git -C "$w" tag light
git -C "$tmp/e" branch extra "$id"
commit "$tmp/e" g extra-main
for kv in push.followTags=true push.default=matching 'remote.origin.push=refs/heads/*:refs/heads/*' \
  remote.origin.mirror=true push.recurseSubmodules=only; do
  git -C "$tmp/e" config "${kv%%=*}" "${kv#*=}"
done
before=$(origin_refs)
ok "out with greedy push settings" out "$tmp/e" $id
assert_eq "only the ticket's ref changed" "$(origin_refs)" \
  "$(printf '%s\nrefs/heads/%s %s\n' "$before" "$id" "$(head_of "$w")" | sort)"

# fetching moves no local ref, whatever the user's fetch settings say
clone m
git -C "$tmp/m" branch side
commit "$tmp/m" g m-main
git -C "$tmp/m" branch -f side
git -C "$tmp/seed" push -q origin main:side 2>/dev/null
git -C "$tmp/seed" tag published
git -C "$tmp/seed" push -q origin published 2>/dev/null
id=sherpa-o-r-7
w=$(worktree m $id)
git -C "$tmp/m" config remote.origin.fetch '+refs/heads/*:refs/heads/*'
git -C "$tmp/m" config remote.origin.tagOpt --tags
before=$(git -C "$tmp/m" for-each-ref)
ok "in with a mirroring refspec" in "$w" $id ""
assert_eq "no local ref moved" "$(git -C "$tmp/m" for-each-ref)" "$before"

# neither direction looks into submodules, whatever the user's settings say
clone s
git -C "$tmp/s" submodule add -q "$tmp/seed" sub 2>/dev/null
git -C "$tmp/s" commit -qm submodule
git -C "$tmp/s/sub" remote set-url origin "$tmp/nowhere.git"
git -C "$tmp/s" config fetch.recurseSubmodules true
id=sherpa-o-r-43
w=$(worktree s $id)
ok "in beside a submodule" in "$w" $id ""
commit "$w" f forty-three
ok "out beside a submodule" out "$tmp/s" $id

# moving forward keeps uncommitted work
id=sherpa-o-r-8
wa=$(worktree a $id)
commit "$wa" f eight
commit "$wa" secret theirs
ok "out for the forward cases" out "$tmp/a" $id
clone n
echo secret >>"$tmp/n/.git/info/exclude"
git -C "$tmp/n" config merge.autoStash true
git -C "$tmp/n" config merge.ff false
w=$(worktree n $id "$(git -C "$wa" rev-parse HEAD~2)")
echo mine >"$w/f"
kept "forward over a change" "could not move" "$w" in "$w" $id ""
git -C "$w" checkout -q f
echo mine >"$w/secret"
kept "forward over an ignored file" "could not move" "$w" in "$w" $id ""
rm "$w/secret"
echo staged >"$w/g"; git -C "$w" add g; echo new >"$w/untracked"
ok "forward beside other changes" in "$w" $id ""
assert_eq "forward beside other changes: moved" "$(head_of "$w")" "$(head_of "$wa")"
assert_eq "forward beside other changes: kept" "$(git -C "$w" status --porcelain)" "$(printf 'M  g\n?? untracked')"

# a fresh worktree of a main that moved on since: moved with reset --keep, unless that loses something
clone c
echo secret >>"$tmp/c/.git/info/exclude"
commit "$tmp/c" m only-local
fresh() { # <id>: A's ticket commits (a change to f, r renamed to secret) on origin, a new worktree on c
  w=$(worktree c "$1"); wa=$(worktree a "$1"); commit "$wa" f "$1"
  git -C "$wa" mv r secret && git -C "$wa" commit -qm secret; ok "$1: A out" out "$tmp/a" "$1"
}

fresh sherpa-o-r-20
echo mine >"$w/h"; git -C "$w" add h; echo other >"$w/h"
kept "move over a staged change" "could not move" "$w" in "$w" sherpa-o-r-20 ""
git -C "$w" reset -q --hard
echo mine >"$w/f"
kept "move over a change" "could not move" "$w" in "$w" sherpa-o-r-20 ""
git -C "$w" checkout -q f
echo mine >"$w/secret"
kept "move over an ignored file" "could not move" "$w" in "$w" sherpa-o-r-20 ""
rm "$w/secret"
ln -s "$tmp/nowhere" "$w/secret"
kept "move over an ignored link" "could not move" "$w" in "$w" sherpa-o-r-20 ""
rm "$w/secret"
echo note >"$w/untracked"
ok "move a fresh worktree" in "$w" sherpa-o-r-20 ""
assert_eq "moved to origin's commit" "$(head_of "$w")" "$(head_of "$wa")"
assert_eq "move: untracked file kept" "$(cat "$w/untracked")" note

# a failed or reordered diff must not read as "nothing in the way"
fresh sherpa-o-r-44
git -C "$tmp/c" config diff.orderFile "$tmp/no-such-order"
echo mine >"$w/secret"
kept "ignored file, broken diff setting" "could not move" "$w" in "$w" sherpa-o-r-44 ""
rm "$w/secret"
ok "move with a broken diff setting" in "$w" sherpa-o-r-44 ""
git -C "$tmp/c" config --unset diff.orderFile

# origin's branch has a file where the worktree has a tracked directory
fresh sherpa-o-r-45
git -C "$wa" rm -rq -- ':(literal)[d]' && commit "$wa" "[d]" now-a-file
ok "A out with a file for a directory" out "$tmp/a" sherpa-o-r-45
echo mine >"$w/[d]/untracked"
kept "untracked file in the directory" "could not move" "$w" in "$w" sherpa-o-r-45 ""
rm "$w/[d]/untracked"
echo mine >"$w/[d]/secret"
kept "ignored file in the directory" "could not move" "$w" in "$w" sherpa-o-r-45 ""
rm -r "$w/[d]"
mkdir "$tmp/elsewhere" && ln -s "$tmp/elsewhere" "$w/[d]"
kept "a link for the directory" "could not move" "$w" in "$w" sherpa-o-r-45 ""
rm "$w/[d]" && git -C "$w" checkout -q -- ':(literal)[d]'
echo mine >"$w/d"
ok "move over a tracked directory" in "$w" sherpa-o-r-45 ""
assert_eq "the directory became a file" "$(cat "$w/[d]")" now-a-file

# commits that only origin has, on no local branch, are not the worktree's own
commit "$tmp/seed" g four
git -C "$tmp/seed" push -q origin main 2>/dev/null
git -C "$tmp/b" fetch -q origin
id=sherpa-o-r-21
w=$(worktree b $id origin/main)
wa=$(worktree a $id); commit "$wa" f twenty-one; run out "$tmp/a" $id
ok "move off origin's newer main" in "$w" $id ""
assert_eq "moved off origin's newer main" "$(head_of "$w")" "$(head_of "$wa")"

# an inherited GIT_* variable decides nothing
fresh sherpa-o-r-22
for var in GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_INDEX_FILE GIT_NAMESPACE; do
  export "$var=$tmp/bogus-$var"
done
export GIT_ASKPASS=/bin/echo
ok "in with inherited variables" in "$w" sherpa-o-r-22 ""
commit_sha=$(env -u GIT_DIR -u GIT_COMMON_DIR -u GIT_WORK_TREE -u GIT_OBJECT_DIRECTORY -u GIT_INDEX_FILE \
  -u GIT_NAMESPACE bash -c 'printf "x\n" >"$1/x" && git -C "$1" add x && git -C "$1" commit -qm x && git -C "$1" rev-parse HEAD' bash "$w")
ok "out with inherited variables" out "$tmp/c" sherpa-o-r-22
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_INDEX_FILE GIT_NAMESPACE GIT_ASKPASS
assert_eq "inherited variables: pushed" "$(on_origin sherpa-o-r-22)" "$commit_sha"
assert_eq "inherited variables: moved on A's commits" "$(git -C "$w" rev-parse HEAD~1)" "$(head_of "$wa")"
assert_eq "inherited variables: clean" "$(git -C "$w" status --porcelain)" ""
assert_eq "inherited variables: no prompt" "$(cat "$tmp/hook-env")" "0||false|force|never"

# when git cannot fetch or compare the commits, nothing moves and nothing is pushed
wn=$(worktree c sherpa-o-r-24)
fresh sherpa-o-r-46; wd=$w; git -C "$wa" rm -rq -- ':(literal)[d]' && commit "$wa" "[d]" now-a-file
ok "A out for the listing case" out "$tmp/a" sherpa-o-r-46
fresh sherpa-o-r-23
real_git=$(command -v git)
mkdir "$tmp/bin"
printf '#!/bin/sh\ncase " $* " in *" $STUB_FAILS "*) exit 128 ;; esac\nexec "%s" "$@"\n' "$real_git" >"$tmp/bin/git"
chmod +x "$tmp/bin/git"
PATH="$tmp/bin:$PATH"
export STUB_FAILS=fetch
kept "fetch fails" "Could not read" "$w" in "$w" sherpa-o-r-23 ""
STUB_FAILS="diff -z"
kept "diff fails" "could not move" "$w" in "$w" sherpa-o-r-23 ""
STUB_FAILS=ls-files
kept "listing a directory fails" "could not move" "$wd" in "$wd" sherpa-o-r-46 ""
STUB_FAILS="log -g"
refused "reflog fails out" "Could not tell" out "$tmp/c" sherpa-o-r-24
STUB_FAILS=rev-list
kept "compare fails in" "different commits" "$w" in "$w" sherpa-o-r-23 ""
refused "compare fails out" "Could not tell" out "$tmp/c" sherpa-o-r-24
PATH=${PATH#"$tmp/bin:"}

# an origin that has no branch yet
git init -q --bare "$tmp/blank.git"
git init -q "$tmp/h"
git -C "$tmp/h" remote add origin "$tmp/blank.git"
commit "$tmp/h" f first
w=$(worktree h sherpa-o-r-30)
ok "in from an origin without branches" in "$w" sherpa-o-r-30 ""
commit "$w" f ticket
ok "out to an origin without branches" out "$tmp/h" sherpa-o-r-30
assert_eq "origin without branches: pushed" "$(git -C "$tmp/blank.git" rev-parse -q --verify refs/heads/sherpa-o-r-30)" \
  "$(head_of "$w")"

# another ticket's branch whose name starts the same is not this one's
w=$(worktree d sherpa-o-r-900); commit "$w" f nine; ok "out 900" out "$tmp/d" sherpa-o-r-900
w=$(worktree d sherpa-o-r-90)
before=$(state "$w")
ok "in beside a longer name" in "$w" sherpa-o-r-90 ""
assert_eq "in beside a longer name: left as it was" "$(state "$w")" "$before"

# reasons are posted on the issue: no path, URL or git output
for why in "${reasons[@]}"; do
  for leak in "$tmp" :// fatal error: refs/; do assert_not_contains "reason" "$why" "$leak"; done
done

[ "$fail" -eq 0 ] && { echo "PASS: all sync-branch cases"; exit 0; }
echo FAILED; exit 1
