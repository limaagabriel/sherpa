#!/usr/bin/env bash
# Usage: test-publish-results.sh [sha1|sha256]
# Input:  the object format of the claims, none for both at once; fake issues in a temp FAKE_GH_DIR with fake-gh.sh first on PATH as `gh`, and a local
#   bare repo, reached through url.<path>.insteadOf, that holds the claims. Needs git, yq and iconv.
#   Never touches the network.
# Output: per format, "PASS: all publish cases (<format>)" or FAIL lines plus "FAILED (<format>)".
# Exit:   0 when every case passes, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ $# -eq 0 ]; then
  # at once, as one after the other would take twice as long
  bash "$here/test-publish-results.sh" sha1 >"$tmp/sha1" 2>&1 & first=$!
  bash "$here/test-publish-results.sh" sha256 >"$tmp/sha256" 2>&1 & second=$!
  rc=0; wait "$first" || rc=1; wait "$second" || rc=1
  cat "$tmp/sha1" "$tmp/sha256"
  exit "$rc"
fi
format=$1
case $format in sha1) hex=40 ;; sha256) hex=64 ;; *) echo "usage: test-publish-results.sh [sha1|sha256]" >&2; exit 2 ;; esac
fail=0
source "$here/../../../lib/assert.sh"
source "$here/publish-results.sh"

export HOME="$tmp/home" GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
export SHERPA_CONFIG_DIR="$tmp/config" FAKE_GH_DIR="$tmp/gh"
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL
export GIT_DEFAULT_HASH=$format # of the claims repo and of a claim taken in it
url=https://github.invalid/o/r
mkdir -p "$HOME" "$tmp/bin"
ln -s "$here/fake-gh.sh" "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"
git init -q --bare "$tmp/remote.git"
git config --global url."$tmp/remote.git".insteadOf "$url"

dir="$SHERPA_CONFIG_DIR/inventory/p"
mkdir -p "$dir"/{backlog,frame,shape,implement,analyze,done}
printf 'backend:\n  type: github-issues\n  repository: %s\n' "$url" >"$dir/settings.yaml"

gh_repo="$FAKE_GH_DIR/repos/o/r"
mkdir -p "$gh_repo/permission"
echo github.invalid >"$FAKE_GH_DIR/hosts"; echo tester >"$FAKE_GH_DIR/login"
echo write >"$gh_repo/permission/tester"; echo write >"$gh_repo/permission/alice"

# --- building issues ---
j() { V=$1 yq -n -o=json -I=0 'strenv(V)'; } # <text>: a JSON string
issue() { # <n> [<label>...]: an issue by a writer; alice adds each label
  n=$1; shift; fix="$gh_repo/issues/$n"
  rm -rf "$fix"; mkdir -p "$fix"; : >"$fix/timeline"; : >"$fix/labels"
  printf '{"number":%s,"state":"OPEN","title":"T","body":"b","createdAt":"2026-01-01T10:00:00Z","lastEditedAt":null,"author":{"__typename":"User","login":"alice"},"userContentEdits":{"totalCount":0,"nodes":[]}}\n' \
    "$n" >"$fix/issue.json"
  local l
  for l in "$@"; do label "$l"; done
}
_event() { printf '{"__typename":"%s","createdAt":"2026-01-01T10:01:00Z","actor":{"__typename":"User","login":"alice"},"label":{"name":"%s"}}\n' "$1" "$2" >>"$fix/timeline"; }
label() { _event LabeledEvent "$1"; echo "$1" >>"$fix/labels"; }
unlabel() { _event UnlabeledEvent "$1"; grep -vx "$1" "$fix/labels" >"$fix/labels.new"; mv "$fix/labels.new" "$fix/labels"; }
on() { fix="$gh_repo/issues/$1"; }
reopen() { # [<actor>]
  sed 's/"state":"CLOSED"/"state":"OPEN"/' "$fix/issue.json" >"$fix/issue.new"; mv "$fix/issue.new" "$fix/issue.json"
  printf '{"__typename":"ReopenedEvent","createdAt":"2026-01-01T10:01:00Z","actor":{"__typename":"User","login":"%s"}}\n' "${1:-alice}" >>"$fix/timeline"
}

# --- publishing ---
sha() { printf '%0*d' "$hex" "$1"; }
body="$tmp/body"
put() { printf '%s' "$1" >"$body"; } # <text>: the next body file, byte for byte
publish() { # <n> <stage> <kind> <action> <run number> [<why>] [<code>]
  : >"$FAKE_GH_DIR/writes.log"; rc=0
  github_issues_publish p "$1" "$2" "$3" "$4" "$body" "${6:-}" "${7-}" "$(sha "$5")" 2>"$tmp/err" || rc=$?
  err=$(cat "$tmp/err")
}
finish() { # <n> <run number>
  : >"$FAKE_GH_DIR/writes.log"; rc=0
  github_issues_publish_finish p "$1" "$(sha "$2")" 2>"$tmp/err" || rc=$?
  err=$(cat "$tmp/err")
}

# --- reading back ---
# the writes of the last publish or finish, one "METHOD path" per word
writes() { sed -n 's|^\([A-Z]*\) repos/o/r/issues/[0-9]*\([^ ]*\).*|\1\2|p' "$FAKE_GH_DIR/writes.log" | tr '\n' ' '; }
labels() { sort "$gh_repo/issues/$1/labels" | tr '\n' ' '; } # <n>
open_state() { yq -p=json -oy '.state' "$gh_repo/issues/$1/issue.json"; } # <n>
comments() { # <n>: writes each comment to $tmp/c/<i>, byte for byte, and sets count
  rm -rf "$tmp/c"; mkdir "$tmp/c"; count=0
  local line
  while IFS= read -r line; do
    [[ $line == '{"__typename":"IssueComment"'* ]] || continue
    count=$((count + 1))
    yq -p=json -oy '.body' <<<"$line" >"$tmp/c/$count"
    truncate -s -1 "$tmp/c/$count" # yq's own newline
  done <"$gh_repo/issues/$1/timeline"
}
size() { wc -c <"$tmp/c/$1" | tr -d ' '; }
fetch() { rc=0; github_issues_fetch_one p "$1" 2>"$tmp/err" || rc=$?; assert_exit "fetch $1" "$rc" 0; } # <n>
copy() { echo "$dir/$1/sherpa-o-r-$2.md"; } # <stage> <n>
section() { # <stage> <n> <marker>: the text between the markers into $tmp/section
  sed -n "/^<!-- sherpa:$3 -->\$/,/^<!-- \/sherpa:$3 -->\$/p" "$(copy "$1" "$2")" | sed '1d;$d' >"$tmp/section"
}
reads_back() { # <label> <stage> <n> <marker> <expected-file>
  fetch "$3"; section "$2" "$3" "$4"
  cmp -s "$tmp/section" "$5" || { echo "FAIL [$1]: the section differs: $(cmp "$tmp/section" "$5" 2>&1)"; fail=1; }
}
field() { ticket_get "$(copy "$1" "$2")" "$3"; } # <stage> <n> <field>
within() { # <label> <limit>: every comment in $tmp/c is small enough and valid UTF-8
  local i
  for ((i = 1; i <= count; i++)); do
    [ "$(size "$i")" -le "$2" ] || { echo "FAIL [$1]: comment $i has $(size "$i") bytes"; fail=1; }
    iconv -f UTF-8 -t UTF-8 "$tmp/c/$i" >/dev/null 2>&1 || { echo "FAIL [$1]: comment $i is not UTF-8"; fail=1; }
  done
}

# --- a 200,000-byte plan ---
awk 'BEGIN { for (i = 1; size < 200000; i++) { l = "step " i ": héllo — € 😀 and some more words to fill the line"; print l; size += length(l) + 1 } }' >"$tmp/plan"
[ "$(wc -c <"$tmp/plan")" -ge 200000 ] || { echo "FAIL [setup]: the plan is small"; fail=1; }
issue 1 sherpa:shape sherpa:running
cp "$tmp/plan" "$body"
publish 1 shape gate approval 1 "" "$(sha 9)"
assert_exit "plan: exit" "$rc" 0
assert_eq "plan: stderr" "$err" ""
comments 1
[ "$count" -ge 4 ] || { echo "FAIL [plan]: only $count parts"; fail=1; }
assert_eq "plan: order" "$(writes)" "$(printf 'POST/comments %.0s' $(seq "$count"))POST/labels DELETE/labels/sherpa:running "
within "plan" 60000
for ((i = 1; i < count; i++)); do
  # split at line ends: the text ends in LF, so an empty line precedes the closing marker
  assert_eq "plan: part $i ends a line" "$(tail -n 2 "$tmp/c/$i")" $'\n<!-- /sherpa:result -->'
  [ "$(size "$i")" -gt 59000 ] || { echo "FAIL [plan]: part $i is short: $(size "$i")"; fail=1; }
  assert_not_contains "plan: part $i has no footer" "$(cat "$tmp/c/$i")" "Next:"
done
assert_eq "plan: header" "$(head -n 2 "$tmp/c/2")" "<!-- sherpa:result stage=plan run=$(sha 1) part=2/$count action=approval code=$(sha 9) -->
## Plan (part 2 of $count)"
assert_eq "plan: labels" "$(labels 1)" "sherpa:shape sherpa:waiting "
reads_back "plan" shape 1 plan "$tmp/plan"
assert_eq "plan: front matter" "$(field shape 1 parked) $(field shape 1 actionNeeded) $(field shape 1 code)" "shape approval $(sha 9)"

# --- the exact comment, with and without a final newline, and an empty output ---
head_of() { printf '<!-- sherpa:result stage=%s run=%s part=1/1 action=%s code=-\x20-->\n## %s (part 1 of 1)' "$1" "$(sha "$2")" "$3" "$4"; }
next_frame='Next: to accept, remove the `sherpa:frame` label, then add `sherpa:shape`. To ask for changes, comment and remove the `sherpa:waiting` label.'
issue 2 sherpa:frame; put $'a\nb'
publish 2 frame gate approval 2 "" -
comments 2
assert_eq "no newline: comment" "$(cat "$tmp/c/1"; echo .)" "$(head_of frame 2 approval Frame)"$'\na\nb\n<!-- /sherpa:result -->\n'"$next_frame"$'\n.'
printf 'a\nb\n' >"$tmp/want"
reads_back "no newline" frame 2 frame "$tmp/want"
issue 2 sherpa:frame; put $'a\nb\n'
publish 2 frame gate approval 2
comments 2
assert_eq "final newline: comment" "$(cat "$tmp/c/1"; echo .)" "$(head_of frame 2 approval Frame)"$'\na\nb\n\n<!-- /sherpa:result -->\n'"$next_frame"$'\n.'
reads_back "final newline" frame 2 frame "$tmp/want"

issue 3 sherpa:frame; put ""
publish 3 frame gate approval 3
assert_exit "empty: exit" "$rc" 0
comments 3
assert_eq "empty: one part" "$count" 1
: >"$tmp/want"
reads_back "empty" frame 3 frame "$tmp/want"
assert_eq "empty: waiting" "$(field frame 3 actionNeeded)" approval

# --- one line over the limit, between two short ones ---
issue 4 sherpa:frame
{ echo head; head -c 150000 /dev/zero | tr '\0' x; printf '\ntail'; } >"$body"
publish 4 frame gate approval 4
assert_exit "long line: exit" "$rc" 0
comments 4
within "long line" 60000
assert_eq "long line: parts" "$count" 4
assert_eq "long line: starts its own part" "$(sed -n 3,5p "$tmp/c/1")" $'head\n\n<!-- /sherpa:result -->'
{ cat "$body"; echo; } >"$tmp/want"
reads_back "long line" frame 4 frame "$tmp/want"

# --- multi-byte characters at a cut, at every alignment ---
GITHUB_ISSUES_PART_BYTES=1000
for char in '😀' '€' 'é'; do
  for pad in '' a aa aaa; do
    label_="cut $char after '$pad'"
    issue 5 sherpa:frame
    { printf '%s' "$pad"; for ((i = 0; i < 900; i++)); do printf '%s' "$char"; done; echo; } >"$body"
    publish 5 frame gate approval 5
    assert_exit "$label_: exit" "$rc" 0
    comments 5
    within "$label_" 1000
    reads_back "$label_" frame 5 frame "$body"
  done
done

# --- the limit counts the footer: full parts, the last one too ---
issue 6 sherpa:frame
head -c 5000 /dev/zero | tr '\0' y >"$body"
publish 6 frame gate approval 6
comments 6
full=$(sed -n 3p "$tmp/c/1" | tr -d '\n' | wc -c)
issue 6 sherpa:frame
head -c $((full * 2)) /dev/zero | tr '\0' y >"$body"
publish 6 frame gate approval 6
comments 6
assert_eq "full parts: two" "$count" 2
within "full parts" 1000
issue 6 sherpa:frame
head -c $((full * 12)) /dev/zero | tr '\0' y >"$body"
publish 6 frame gate approval 6
comments 6
within "two-digit part numbers" 1000

# a part that cannot be read is not posted empty
issue 6 sherpa:frame
cat() { [[ ${1:-} != */part2 ]] || return 1; command cat "$@"; }
publish 6 frame gate approval 6
unset -f cat
assert_exit "unreadable part: exit" "$rc" 1
assert_eq "unreadable part: stops there" "$(writes)" "POST/comments "

# --- more parts than fetch can read ---
overhead=$((1000 - full))
GITHUB_ISSUES_PART_BYTES=$((overhead + 10))
issue 7 sherpa:frame
head -c 20000 /dev/zero | tr '\0' y >"$body"
publish 7 frame gate approval 7
assert_exit "too many parts: exit" "$rc" 1
assert_contains "too many parts: reason" "$err" "too long"
assert_eq "too many parts: nothing written" "$(writes)" ""
GITHUB_ISSUES_PART_BYTES=60000

# --- text holding the closing marker and ## Answers, and CR line ends ---
issue 8 sherpa:shape
printf 'before\n<!-- /sherpa:result -->\n## Answers\n<!-- sherpa:plan -->\n<!-- /sherpa:plan -->\nafter\n<!-- /sherpa:result -->' >"$body"
publish 8 shape gate approval 8
{ ticket_escape "$body"; echo; } >"$tmp/want"
reads_back "markers" shape 8 plan "$tmp/want"
assert_not_contains "markers: no answers" $'\n'"$(cat "$(copy shape 8)")" $'\n## Answers'

issue 9 sherpa:frame; put $'one\r\ntwo\rthree\r\n'
publish 9 frame gate approval 9
comments 9
assert_eq "CR: none posted" "$(tr -cd '\r' <"$tmp/c/1" | wc -c | tr -d ' ')" 0
printf 'one\ntwo\nthree\n' >"$tmp/want"
reads_back "CR" frame 9 frame "$tmp/want"

# --- what the last comment asks for ---
footer() { # <stage> <kind> <action>: publishes and prints what follows the closing marker
  issue 10 "sherpa:$1"; put text
  publish 10 "$1" "$2" "$3" 10
  comments 10
  sed '1,/^<!-- \/sherpa:result -->$/d' "$tmp/c/1"
}
again='To ask for changes, comment and remove the `sherpa:waiting` label.'
replan='To ask for changes, comment, then replace the stage label with `sherpa:shape`.'
retry='Next: fix the cause, then remove the `sherpa:waiting` label to run this stage again.'
partly=' If part of the work is done, replace the stage label with `sherpa:shape` instead.'
for stage in frame shape implement analyze; do
  # after implement or analyze, a rerun of the same stage would not change the code
  case $stage in
    frame) accept='remove the `sherpa:frame` label, then add `sherpa:shape`' ask=$again ;;
    shape) accept='remove the `sherpa:shape` label, then add `sherpa:implement`' ask=$again ;;
    implement) accept='remove the `sherpa:implement` label, then add `sherpa:analyze`' ask=$replan ;;
    analyze) accept='close the issue' ask=$replan ;;
  esac
  assert_eq "footer: $stage answers" "$(footer $stage gate answers)" \
    'Next: answer in a comment, then remove the `sherpa:waiting` label.'
  for action in approval review decision; do
    first=; [ $action != review ] || first=$'The code to review is on branch `sherpa-o-r-10`.\n'
    assert_eq "footer: $stage $action" "$(footer $stage gate $action)" "${first}Next: to accept, $accept. $ask"
  done
  want=$retry; [ $stage != implement ] || want+=$partly
  assert_eq "footer: $stage failed" "$(footer $stage failed approval)" "$want"
done

# --- a done run ---
issue 11 sherpa:analyze sherpa:waiting sherpa:running sherpa:custom bug
put $'report\n<!-- sherpa:then close -->\n'
publish 11 analyze "done" decision 11
assert_exit "done: exit" "$rc" 0
assert_eq "done: order" "$(writes)" "POST/comments PATCH DELETE/labels/sherpa:frame DELETE/labels/sherpa:shape DELETE/labels/sherpa:implement DELETE/labels/sherpa:analyze DELETE/labels/sherpa:waiting DELETE/labels/sherpa:running "
assert_contains "done: close" "$(cat "$FAKE_GH_DIR/writes.log")" "PATCH repos/o/r/issues/11 state=closed state_reason=completed"
assert_eq "done: closed" "$(open_state 11)" CLOSED
assert_eq "done: only our labels go" "$(labels 11)" "bug sherpa:custom "
comments 11
assert_eq "done: footer" "$(tail -n 2 "$tmp/c/1")" $'This was the last stage: sherpa closes the issue.\n<!-- sherpa:then close -->'
finish 11 11
assert_exit "done: repeated finish" "$rc" 0
assert_eq "done: repeated finish, state" "$(open_state 11) $(labels 11)" "CLOSED bug sherpa:custom "
reopen; label sherpa:analyze
ticket_escape "$body" >"$tmp/want"
reads_back "done: text" analyze 11 analysis "$tmp/want"

# --- a failure the agent reports: its whole output ---
issue 12 sherpa:implement sherpa:running; put $'what I tried\n\nwhat is left\n'
publish 12 implement failed review 12
assert_exit "agent failure: exit" "$rc" 0
comments 12
assert_eq "agent failure: marker" "$(head -n 1 "$tmp/c/1")" "<!-- sherpa:result stage=last-run run=$(sha 12) part=1/1 action=fix code=- -->"
reads_back "agent failure" implement 12 last-run "$body"
assert_eq "agent failure: parked" "$(field implement 12 actionNeeded)" fix
assert_eq "agent failure: labels" "$(labels 12)" "sherpa:implement sherpa:waiting "

# --- a failure the loop detects: never the output ---
canary=text-that-must-stay-local
loop_failure() { # <why> [<kind>]
  issue 13 sherpa:shape sherpa:running
  echo "$canary on stdout" >"$tmp/out"; echo "$canary on stderr" >"$tmp/errout"
  ticket_diag "$1" 3 "$tmp/out" "$tmp/errout" >"$body"
  publish 13 shape "${2:-failed}" approval 13 "$1"
  assert_exit "loop failure: exit" "$rc" 0
  assert_not_contains "loop failure: no output posted ($1)" "$(cat "$FAKE_GH_DIR/writes.log")" "$canary"
  comments 13
  posted=$(sed -n 3p "$tmp/c/1")
}
lost='; the full log stays on the machine that ran it.'
loop_failure "runner exited with code 3"
assert_eq "loop failure: text" "$posted" "sherpa could not finish the shape stage: runner exited with code 3$lost"
fetch 13; section shape 13 last-run
assert_eq "loop failure: reads back" "$(cat "$tmp/section")" "$posted"
assert_eq "loop failure: parked" "$(field shape 13 actionNeeded)" fix
loop_failure "unreadable STATUS line: STATUS: DONE $canary"
assert_eq "unreadable: text" "$posted" "sherpa could not finish the shape stage: unreadable STATUS line$lost"
loop_failure "branch: push refused"$'\n'"$canary"
assert_eq "long reason: first line" "$posted" "sherpa could not finish the shape stage: branch: push refused$lost"
loop_failure "branch: diverged" "done"
assert_eq "why wins over done: marker" "$(head -n 1 "$tmp/c/1")" "<!-- sherpa:result stage=last-run run=$(sha 13) part=1/1 action=fix code=- -->"
assert_eq "why wins over done: open" "$(open_state 13)" OPEN
rm "$body"
publish 13 shape failed approval 13 "no STATUS line in the output"
assert_exit "loop failure: the body is never read" "$rc" 0

# --- bad input writes nothing ---
issue 14 sherpa:frame; put text
bad() { # <label> <n> <stage> <kind> <action> <code> <run>
  : >"$FAKE_GH_DIR/writes.log"; rc=0
  github_issues_publish p "$2" "$3" "$4" "$5" "$body" "" "$6" "$7" 2>"$tmp/err" || rc=$?
  assert_exit "bad $1: exit" "$rc" 1
  assert_eq "bad $1: nothing written" "$(writes)" ""
}
good=$(sha 14)
bad n x frame gate approval - "$good"
bad stage 14 plan gate approval - "$good"
bad kind 14 frame oops approval - "$good"
bad action 14 frame gate later - "$good"
bad code 14 frame gate approval abc "$good"
bad run 14 frame gate approval - abc
for length in 39 41 63 65; do bad "run of $length" 14 frame gate approval - "$(hex=$length sha 14)"; done
rm "$body"
bad body 14 frame gate approval - "$good"
rc=0; github_issues_publish nope 14 frame gate approval "$body" "" - "$good" 2>/dev/null || rc=$?
assert_exit "bad project" "$rc" 1

# --- each write failing in turn; publish_finish completes it ---
GITHUB_ISSUES_PART_BYTES=1000
two_parts() { head -c 900 /dev/zero | tr '\0' z >"$body"; }
for kind in gate "done"; do
  if [ "$kind" = gate ]; then total=4 stage=frame action=approval; else total=9 stage=analyze action=decision; fi
  for ((k = 0; k < total; k++)); do
    at="$kind, write $((k + 1)) fails"
    # waiting was set and cleared before this run, as when an earlier result was answered
    issue 20 "sherpa:$stage" sherpa:waiting; unlabel sherpa:waiting; label sherpa:running
    two_parts
    echo "$k" >"$FAKE_GH_DIR/writes_left"
    publish 20 "$stage" "$kind" "$action" 20
    rm "$FAKE_GH_DIR/writes_left"
    assert_exit "$at: exit" "$rc" 1
    assert_contains "$at: reason" "$err" "cannot"
    assert_eq "$at: nothing after it" "$(writes | wc -w | tr -d ' ')" $((k + 1))
    finish 20 20
    if [ "$k" -lt 2 ]; then
      assert_exit "$at: finish" "$rc" 2
      assert_eq "$at: finish writes nothing" "$(writes)" ""
      continue
    fi
    assert_exit "$at: finish" "$rc" 0
    if [ "$kind" = gate ]; then
      assert_eq "$at: labels" "$(labels 20)" "sherpa:frame sherpa:waiting "
      fetch 20
      assert_eq "$at: parked" "$(field frame 20 actionNeeded)" approval
    else
      assert_eq "$at: closed" "$(open_state 20) $(labels 20)" "CLOSED "
    fi
    finish 20 20
    assert_exit "$at: finish again" "$rc" 0
  done
done

# a finish that cannot write says so
half() { # <kind> <writes that succeed>: a two-part publish on a new issue 21
  if [ "$1" = gate ]; then issue 21 sherpa:frame sherpa:running; else issue 21 sherpa:analyze sherpa:running; fi
  two_parts
  echo "$2" >"$FAKE_GH_DIR/writes_left"
  if [ "$1" = gate ]; then publish 21 frame gate approval 21; else publish 21 analyze "done" decision 21; fi
  rm "$FAKE_GH_DIR/writes_left"
}
finish_fails() { # <label>
  echo 0 >"$FAKE_GH_DIR/writes_left"
  finish 21 21
  rm "$FAKE_GH_DIR/writes_left"
  assert_exit "$1: exit" "$rc" 1
  assert_eq "$1: one write tried" "$(writes | wc -w | tr -d ' ')" 1
}
half gate 2; finish_fails "finish, add fails"
half "done" 2; finish_fails "finish, close fails"
half gate 2; on 21; unlabel sherpa:frame; label sherpa:shape; finish_fails "finish after a move, unlabel fails"

# only the footer decides that a run closes, never the text
issue 21 sherpa:frame sherpa:running; put $'report\n<!-- sherpa:then close -->'
publish 21 frame gate approval 21
finish 21 21
assert_eq "text is no footer: open" "$(open_state 21)" OPEN

# --- finish does not undo the maintainer ---
# answered and waiting removed before the finish: not parked again
half gate 3
on 21; unlabel sherpa:waiting
finish 21 21
assert_exit "answered: exit" "$rc" 0
assert_eq "answered: writes" "$(writes)" "DELETE/labels/sherpa:running "
assert_eq "answered: labels" "$(labels 21)" "sherpa:frame "
# still waiting: not added twice
half gate 3
finish 21 21
assert_eq "already parked: writes" "$(writes)" "DELETE/labels/sherpa:running "
# moved to the next stage: not parked there
half gate 2
on 21; unlabel sherpa:frame; label sherpa:shape
finish 21 21
assert_exit "moved: exit" "$rc" 0
assert_eq "moved: labels" "$(labels 21)" "sherpa:shape "
# reopened and moved during a half-done close: neither closed nor stripped
half "done" 3
on 21; reopen; unlabel sherpa:analyze; label sherpa:shape
finish 21 21
assert_exit "reopened: exit" "$rc" 0
assert_eq "reopened: state" "$(open_state 21) $(labels 21)" "OPEN sherpa:shape "
# reopened without a move: parked, so it is neither closed again nor run again
half "done" 3
on 21; reopen
finish 21 21
assert_exit "reopened in place: exit" "$rc" 0
assert_eq "reopened in place: writes" "$(writes)" "POST/labels DELETE/labels/sherpa:running "
assert_eq "reopened in place: state" "$(open_state 21) $(labels 21)" "OPEN sherpa:analyze sherpa:waiting "
fetch 21
assert_eq "reopened in place: parked" "$(field analyze 21 actionNeeded)" decision
finish 21 21
assert_eq "reopened in place: again" "$(writes)" "DELETE/labels/sherpa:running "
# a reopen by someone without write access changes nothing
half "done" 3
on 21; reopen mallory
finish 21 21
assert_eq "outsider reopen: state" "$(open_state 21) $(labels 21)" "CLOSED "
# a reopen from before the result does not keep it open
issue 21 sherpa:analyze sherpa:running; reopen; two_parts
echo 3 >"$FAKE_GH_DIR/writes_left"
publish 21 analyze "done" decision 21
rm "$FAKE_GH_DIR/writes_left"
finish 21 21
assert_eq "earlier reopen: state" "$(open_state 21) $(labels 21)" "CLOSED "
# a reopen whose author cannot be checked: nothing is decided
half "done" 3
on 21; reopen adam
echo "GET repos/o/r/collaborators/adam/permission" >"$FAKE_GH_DIR/fail"
finish 21 21
rm "$FAKE_GH_DIR/fail"
assert_exit "unchecked reopen: exit" "$rc" 3
assert_eq "unchecked reopen: nothing written" "$(writes)" ""
# the fake answers any query, so ask the real one for reopenings here
assert_contains "query: item type" "$_GITHUB_ISSUES_TRUST_QUERY" REOPENED_EVENT
assert_contains "query: fields" "$_GITHUB_ISSUES_TRUST_QUERY" '...on ReopenedEvent{createdAt actor{__typename login}}'

# closed by hand: not parked
half gate 2
on 21; sed 's/"state":"OPEN"/"state":"CLOSED"/' "$fix/issue.json" >"$fix/issue.new"; mv "$fix/issue.new" "$fix/issue.json"
finish 21 21
assert_exit "closed: exit" "$rc" 0
assert_eq "closed: writes" "$(writes)" "DELETE/labels/sherpa:running "
# opted out: neither parked nor closed
for kind in gate "done"; do
  half "$kind" 2
  on 21; unlabel "$([ "$kind" = gate ] && echo sherpa:frame || echo sherpa:analyze)"
  finish 21 21
  assert_exit "opted out, $kind: exit" "$rc" 0
  assert_eq "opted out, $kind: writes" "$(writes)" "DELETE/labels/sherpa:running "
  assert_eq "opted out, $kind: state" "$(open_state 21) $(labels 21)" "OPEN "
done

# a closed done run whose stage label is gone already still loses the rest
issue 21 sherpa:analyze sherpa:waiting sherpa:running; two_parts
echo 7 >"$FAKE_GH_DIR/writes_left"
publish 21 analyze "done" decision 21
rm "$FAKE_GH_DIR/writes_left"
assert_eq "rest of the labels: before" "$(open_state 21) $(labels 21)" "CLOSED sherpa:running sherpa:waiting "
finish 21 21
assert_eq "rest of the labels: after" "$(open_state 21) $(labels 21)" "CLOSED "

# --- finish needs every part of that run ---
issue 22 sherpa:frame; put first
publish 22 frame gate approval 22
two_parts
echo 1 >"$FAKE_GH_DIR/writes_left"
publish 22 frame gate approval 23
rm "$FAKE_GH_DIR/writes_left"
finish 22 23
assert_exit "newer run half posted: exit" "$rc" 2
finish 22 99
assert_exit "unknown run: exit" "$rc" 2
assert_eq "unknown run: nothing written" "$(writes)" ""
# a part by someone without write access is no part
issue 23 sherpa:frame sherpa:running; two_parts
echo 2 >"$FAKE_GH_DIR/writes_left"
publish 23 frame gate approval 23
rm "$FAKE_GH_DIR/writes_left"
sed '/"IssueComment".*part=2\/2/s/"login":"tester"/"login":"mallory"/' "$fix/timeline" >"$fix/timeline.new"
mv "$fix/timeline.new" "$fix/timeline"
finish 23 23
assert_exit "outsider part: exit" "$rc" 2
# parts that disagree on their number are no result
issue 23 sherpa:frame sherpa:running; two_parts
publish 23 frame gate approval 23
sed '/"IssueComment"/{s|part=1/2|part=1/1|;s|(part 1 of 2)|(part 1 of 1)|}' "$fix/timeline" >"$fix/timeline.new"
mv "$fix/timeline.new" "$fix/timeline"
finish 23 23
assert_exit "disagreeing parts: exit" "$rc" 2

# --- finish cannot read ---
for rule in "POST graphql" "GET repos/o/r/collaborators/*"; do
  echo "$rule" >"$FAKE_GH_DIR/fail"
  finish 22 22
  assert_exit "cannot read ($rule): exit" "$rc" 3
  assert_eq "cannot read ($rule): nothing written" "$(writes)" ""
  rm "$FAKE_GH_DIR/fail"
done
finish x 22
assert_exit "finish, bad n: exit" "$rc" 3
rc=0; github_issues_publish_finish p 22 abc 2>/dev/null || rc=$?
assert_exit "finish, bad run: exit" "$rc" 3
for length in 39 41 63 65; do
  rc=0; github_issues_publish_finish p 22 "$(hex=$length sha 22)" 2>/dev/null || rc=$?
  assert_exit "finish, run of $length: exit" "$rc" 3
done
rc=0; github_issues_publish_finish nope 22 "$(sha 22)" 2>/dev/null || rc=$?
assert_exit "finish, bad project: exit" "$rc" 3

# --- safe under set -e ---
issue 24 sherpa:frame; put text
rc=0
bash -c 'set -euo pipefail; source "$1"; github_issues_publish p 24 frame gate approval "$2" "" "" "$3"
  github_issues_publish_finish p 24 "$3"' _ "$here/publish-results.sh" "$body" "$(sha 24)" 2>"$tmp/err" || rc=$?
assert_exit "strict shell: exit" "$rc" 0
assert_eq "strict shell: stderr" "$(cat "$tmp/err")" ""

# --- a GitHub project board: the next move is a column, and finish reads the card ---
board=https://github.invalid/users/alice/projects/4
printf 'backend:\n  type: github-projects\n  repository: %s\n  project: %s\n' "$url" "$board" >"$dir/settings.yaml"
rm -f "$dir"/*/sherpa-o-r-[0-9]*.md
card() { # <n> <column>: an issue whose card a writer moved there
  issue "$1"; moved "$2" alice
}
moved() { # <column> <login> [User|Bot]: the card of the issue `issue` or `on` named is moved
  printf '{"__typename":"ProjectV2ItemStatusChangedEvent","createdAt":"2026-01-01T10:01:00Z","actor":{"__typename":"%s","login":"%s"},"status":"%s","project":{"url":"%s"}}\n' \
    "${3:-User}" "$2" "$1" "$board" >>"$fix/timeline"
  printf '{"createdAt":"2026-01-01T10:00:00Z","isArchived":false,"project":{"url":"%s"},"fieldValueByName":{"name":"%s"}}\n' \
    "$board" "$1" >"$fix/cards"
}
footer() { comments "$1"; tail -n "${2:-2}" "$tmp/c/$count"; } # <n> [<lines>]
again_in=$'\nIf the card was moved during this run and nothing starts, move it out of its column and back in.'
changes='To ask for changes, comment and remove the `sherpa:waiting` label.'
back='To ask for changes, comment, then move the card to Shape.'
for row in "Frame:move the card to Shape:$changes" "Shape:move the card to Implement:$changes" \
  "Implement:move the card to Analyze:$back" "Analyze:move the card to Done, or close the issue:$back"; do
  IFS=: read -r column accept again <<<"$row"
  card 40 "$column"; put text
  publish 40 "${column,,}" gate approval 40
  assert_exit "project $column: exit" "$rc" 0
  assert_eq "project $column: next" "$(footer 40)" "Next: to accept, $accept. $again$again_in"
done
card 40 Implement
publish 40 implement failed fix 40 "it broke"
assert_eq "project fix: next" "$(footer 40)" \
  'Next: fix the cause, then remove the `sherpa:waiting` label to run this stage again. If part of the work is done, move the card to Shape instead.'"$again_in"
card 40 Frame
publish 40 frame gate answers 40
assert_eq "project answers: next" "$(footer 40)" \
  'Next: answer in a comment, then remove the `sherpa:waiting` label.'"$again_in"
card 40 Analyze
echo 1 >"$FAKE_GH_DIR/writes_left" # the comment only
publish 40 analyze done decision 48
rm "$FAKE_GH_DIR/writes_left"
assert_eq "project done: footer" "$(footer 40 3)" \
  $'This was the last stage: sherpa closes the issue.\nIf it stays open, close it.\n<!-- sherpa:then close -->'

# a run whose result is posted and whose label steps are not done
posted() { # <n> <column> <done|gate>
  card "$1" "$2"; on "$1"; echo sherpa:running >"$fix/labels"; put text
  echo 1 >"$FAKE_GH_DIR/writes_left"
  publish "$1" "${2,,}" "$3" approval "$1"
  rm "$FAKE_GH_DIR/writes_left"
  assert_exit "posted $1: the step after the comment failed" "$rc" 1
}
parked="POST/labels DELETE/labels/sherpa:running "
posted 41 Frame gate
finish 41 41
assert_eq "project finish: parks" "$(writes)" "$parked"
posted 42 Frame gate; moved Shape github-project-automation Bot
finish 42 42
assert_eq "project finish, ignored card: parks" "$(writes)" "$parked"
posted 43 Frame gate; moved Backlog alice
finish 43 43
assert_eq "project finish, withdrawn card: not parked" "$(writes)" "DELETE/labels/sherpa:running "
posted 44 Frame gate; moved Shape alice
finish 44 44
assert_eq "project finish, a later move: not parked" "$(writes)" "DELETE/labels/sherpa:running "
posted 45 Analyze done; moved Frame mallory
finish 45 45
assert_eq "project finish, ignored card, done: parked, not closed" "$(writes) $(open_state 45)" "$parked OPEN"
posted 46 Analyze done; moved Done github-project-automation Bot
sed 's/"state":"OPEN"/"state":"CLOSED"/' "$fix/issue.json" >"$fix/issue.new"; mv "$fix/issue.new" "$fix/issue.json"
finish 46 46
assert_contains "project finish, closed: not parked, labels removed" "$(writes)" "PATCH DELETE/labels/sherpa:frame"
assert_not_contains "project finish, closed: no waiting" "$(writes)" "POST/labels"
posted 47 Frame gate
sed 's/"name":"Frame"/"name":"Framing"/' "$fix/cards" >"$fix/cards.new"; mv "$fix/cards.new" "$fix/cards"
finish 47 47
assert_exit "project finish, unknown column: exit" "$rc" 3
assert_eq "project finish, unknown column: nothing written" "$(writes)" ""

if [ "$fail" -eq 0 ]; then echo "PASS: all publish cases ($format)"; else echo "FAILED ($format)"; fi
exit "$fail"
