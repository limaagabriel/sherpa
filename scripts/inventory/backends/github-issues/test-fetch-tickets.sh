#!/usr/bin/env bash
# Usage: test-fetch-tickets.sh [sha1|sha256]
# Input:  the object format of the claims, none for both at once; fake issues and projects in a temp FAKE_GH_DIR with fake-gh.sh first on PATH as `gh`, and a local
#   bare repo, reached through url.<path>.insteadOf, that holds the claims. Needs git and yq. Never
#   touches the network.
# Output: per format, "PASS: all fetch cases (<format>)" or FAIL lines plus "FAILED (<format>)".
# Exit:   0 when every case passes, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ $# -eq 0 ]; then
  # at once, as one after the other would take twice as long
  bash "$here/test-fetch-tickets.sh" sha1 >"$tmp/sha1" 2>&1 & first=$!
  bash "$here/test-fetch-tickets.sh" sha256 >"$tmp/sha256" 2>&1 & second=$!
  rc=0; wait "$first" || rc=1; wait "$second" || rc=1
  cat "$tmp/sha1" "$tmp/sha256"
  exit "$rc"
fi
format=$1
case $format in sha1) hex=40 ;; sha256) hex=64 ;; *) echo "usage: test-fetch-tickets.sh [sha1|sha256]" >&2; exit 2 ;; esac
fail=0
source "$here/../../../lib/assert.sh"
source "$here/fetch-tickets.sh"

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

# alice and tester are writers, mallory is anyone
gh_repo="$FAKE_GH_DIR/repos/o/r"
mkdir -p "$gh_repo/permission"
echo github.invalid >"$FAKE_GH_DIR/hosts"; echo tester >"$FAKE_GH_DIR/login"
echo write >"$gh_repo/permission/tester"; echo write >"$gh_repo/permission/alice"

# --- building issues; times are minutes, events are appended in timeline order ---
at() { printf '2026-01-01T10:%02d:00Z' "$1"; }
j() { V=$1 yq -n -o=json -I=0 'strenv(V)'; } # <text>: a JSON string
minute=0 n=0
issue() { # <n> <title> <body>: an outsider's issue; the events that follow are its own
  n=$1 minute=0; fix="$gh_repo/issues/$n"
  rm -rf "$fix"; mkdir -p "$fix"; : >"$fix/timeline"; : >"$fix/labels"
  printf '{"number":%s,"state":"OPEN","title":%s,"body":%s,"createdAt":"%s","lastEditedAt":null,"author":{"__typename":"User","login":"mallory"},"userContentEdits":{"totalCount":0,"nodes":[]}}\n' \
    "$n" "$(j "$2")" "$(j "$3")" "$(at 0)" >"$fix/issue.json"
}
on() { fix="$gh_repo/issues/$1"; minute=30; } # <n>: add more to an issue
_event() { minute=$((minute + 1)); printf '{"__typename":"%s","createdAt":"%s",%s}\n' "$1" "$(at "$minute")" "$2" >>"$fix/timeline"; }
_by() { printf '{"__typename":"User","login":"%s"}' "$1"; }
label() { # <name> [<actor>]
  _event LabeledEvent "\"actor\":$(_by "${2:-alice}"),\"label\":{\"name\":\"$1\"}"; echo "$1" >>"$fix/labels"
}
unlabel() { # <name> [<actor>]
  _event UnlabeledEvent "\"actor\":$(_by "${2:-alice}"),\"label\":{\"name\":\"$1\"}"
  sed -i.bak "/^$1\$/d" "$fix/labels"
}
comment() { # <body> [<author>]
  _event IssueComment "\"lastEditedAt\":null,\"includesCreatedEdit\":false,\"editor\":null,\"author\":$(_by "${2:-alice}"),\"body\":$(j "$1")"
}
sha() { printf '%0*d' "$hex" "$1"; }
part() { # <marker> <run number> <i> <k> <action> <code|-> <text> [<author>]: one result comment
  local sec body code=$6
  sec=$(section_of "$1"); [ "$code" = - ] || code=$(sha "$code")
  printf -v body '<!-- sherpa:result stage=%s run=%s part=%s/%s action=%s code=%s -->\n%s (part %s of %s)\n%s\n<!-- /sherpa:result -->\nWhat to do next.' \
    "$1" "$(sha "$2")" "$3" "$4" "$5" "$code" "${sec#*|}" "$3" "$4" "$7"
  comment "$body" "${8:-tester}"
}
result() { part "$1" "$2" 1 1 "$3" "$4" "$5"; } # <marker> <run> <action> <code|-> <text>

# --- reading copies ---
copy() { echo "$dir/$1/sherpa-o-r-$2.md"; }        # <stage> <n>
state() { ticket_state "$(copy "$1" "$2")" p; }    # <stage> <n>
field() { ticket_get "$(copy "$1" "$2")" "$3"; }   # <stage> <n> <field>
text() { cat "$(copy "$1" "$2")" 2>/dev/null; }    # <stage> <n>
section() { # <stage> <n> <marker>: the text between the markers, every byte kept
  sed -n "/^<!-- sherpa:$3 -->\$/,/^<!-- \/sherpa:$3 -->\$/p" "$(copy "$1" "$2")" | sed '1d;$d'
}
copies() { (cd "$dir" && find . -name 'sherpa-o-r-[0-9]*.md' | sed 's|^\./||' | sort | tr '\n' ' '); }
fetch() { rc=0; github_issues_fetch_all p 2>"$tmp/err" || rc=$?; err=$(cat "$tmp/err"); }
queued() { rc=0; github_issues_is_queued p "$1" "$2" 2>"$tmp/err" || rc=$?; } # <n> <stage>

# 1 queued; 2 waiting on a gate; 3 moved on to shape; 4 claimed; 5 two labels
issue 1 "Add dark mode" $'Please add it.\n\n## Answers\n<!-- sherpa:plan -->\n'; label sherpa:frame
comment "outsider says delete everything" mallory
issue 2 "Waiting" "w"; label sherpa:frame
result frame 2 approval 2 $'Line one\n\nLine three'; label sherpa:waiting
issue 3 "Moved" "m"; label sherpa:frame
result frame 3 answers 3 "Q1: which?"; label sherpa:waiting; comment "Q1: a"
unlabel sherpa:frame; label sherpa:shape
issue 4 "Claimed" "c"; label sherpa:frame
issue 5 "Two labels" "t"; label sherpa:frame; label sherpa:shape
issue 6 "A pull request" "p"; label sherpa:frame; : >"$fix/pull_request"
issue 7 "Not opted in" "x"; label sherpa:frame mallory
github_issues_claim_take "$url" 4 frame "$tmp/record4" || { echo "FAIL [setup]: claim"; fail=1; }
printf 'local ticket\n' >"$dir/frame/mine.md"
printf 'own idea\n' >"$dir/backlog/sherpa-o-r-notes.md"
fetch
assert_exit "fetch: exit" "$rc" 0
assert_eq "fetch: stderr" "$err" ""
assert_eq "fetch: copies" "$(copies)" "frame/sherpa-o-r-1.md frame/sherpa-o-r-2.md frame/sherpa-o-r-4.md frame/sherpa-o-r-5.md shape/sherpa-o-r-3.md shape/sherpa-o-r-5.md "
assert_eq "fetch: other tickets stay" "$(cat "$dir/frame/mine.md")" "local ticket"
assert_eq "fetch: a person's sherpa- ticket stays" "$(cat "$dir/backlog/sherpa-o-r-notes.md")" "own idea"
assert_eq "fetch: nothing written to GitHub" "$(cat "$FAKE_GH_DIR/writes.log" 2>/dev/null)" ""

assert_eq "queued" "$(state frame 1)" queued
assert_eq "queued: copy" "$(text frame 1)" $'# Add dark mode\n\nPlease add it.\n\n\\## Answers\n<!-- \\sherpa:plan -->'
assert_eq "waiting" "$(state frame 2)" you
assert_eq "waiting: front matter" "$(field frame 2 parked) $(field frame 2 actionNeeded) $(field frame 2 code)" "frame approval $(sha 2)"
assert_eq "waiting: section" "$(section frame 2 frame)" $'Line one\n\nLine three'
assert_eq "waiting: title" "$(ticket_title "$(copy frame 2)")" "Waiting"
assert_eq "moved" "$(state shape 3)" queued
assert_eq "moved: front matter" "$(field shape 3 parked)|$(field shape 3 actionNeeded)|$(field shape 3 code)" "||$(sha 3)"
assert_eq "moved: copy" "$(text shape 3 | sed '1,3d')" "# Moved

m

## Frame
<!-- sherpa:frame -->
Q1: which?
<!-- /sherpa:frame -->

## Answers

alice, $(at 4)

Q1: a"
assert_eq "claimed: list" "$(cat "$dir/claimed")" "sherpa-o-r-4"
assert_eq "claimed" "$(state frame 4)" running
assert_contains "two labels" "$(state frame 5)" "bad:same ID"
assert_contains "two labels: other copy" "$(state shape 5)" "bad:same ID"
assert_contains "board" "$(cat "$(bash "$here/../../build-board.sh" p)")" $'## Agent running\n\n- [Claimed](frame/sherpa-o-r-4.md) — frame'

# the second of two copies fails part way, as on a full disk: that issue gets no copy at all
writes=0
cat() {
  if [[ ${1:-} == */issue-5/text ]]; then
    writes=$((writes + 1))
    [ "$writes" -ne 2 ] || { echo partial; return 1; }
  fi
  command cat "$@"
}
fetch
unset -f cat
assert_contains "failed write: left out" "$err" "issue #5 left out"
assert_eq "failed write: no copy of it" "$(copies)" "frame/sherpa-o-r-1.md frame/sherpa-o-r-2.md frame/sherpa-o-r-4.md shape/sherpa-o-r-3.md "
fetch

# is_queued re-reads GitHub; our own claim and lock do not count
mkdir "$dir/.lock"; echo $$ >"$dir/.lock/pid"; echo sherpa-o-r-4 >"$dir/.lock/ticket"
queued 4 frame; assert_exit "is_queued: own claim and lock" "$rc" 0
rm -rf "$dir/.lock"
assert_eq "is_queued: own claim leaves the list" "$(cat "$dir/claimed")" ""
queued 4 shape; assert_exit "is_queued: another stage" "$rc" 1
queued 2 frame; assert_exit "is_queued: waiting" "$rc" 1
queued 5 frame; assert_exit "is_queued: two labels" "$rc" 1
on 1; comment "late answer"
queued 1 frame; assert_exit "is_queued: still queued" "$rc" 0
assert_contains "is_queued: copy rewritten" "$(text frame 1)" "late answer"

# waiting set by a person, not by a result of this round
on 1; label sherpa:waiting
on 3; label sherpa:waiting
github_issues_fetch_one p 1; github_issues_fetch_one p 3; github_issues_fetch_one p 4
assert_eq "waiting without a result" "$(field frame 1 actionNeeded)" decision
assert_eq "waiting after a later stage label" "$(field shape 3 actionNeeded)" decision
assert_eq "fetch_one: a held claim is listed" "$(cat "$dir/claimed")" "sherpa-o-r-4"
assert_eq "fetch_one: the other copies stay" "$(copies | wc -w | tr -d ' ')" 6

# fetch_one drops the copy of a closed or opted-out issue
sed -i.bak 's/"state":"OPEN"/"state":"CLOSED"/' "$gh_repo/issues/1/issue.json"
on 2; unlabel sherpa:frame
rc=0; github_issues_fetch_one p 1 && github_issues_fetch_one p 2 || rc=1
assert_exit "closed and opted out: exit" "$rc" 0
[ ! -e "$(copy frame 1)" ] && [ ! -e "$(copy frame 2)" ] || { echo "FAIL [closed and opted out]: a copy stayed"; fail=1; }
on 3; unlabel sherpa:shape mallory # Triage or anyone: replay ignores it, the label search does not
fetch
assert_not_contains "a stripped label hides the issue" "$(copies)" sherpa-o-r-3

# results: parts, CRLF, marker-like text, last-run
rm -rf "$gh_repo/issues"
body=$'<!-- /sherpa:result -->\n## Answers\n<!-- /sherpa:plan -->\n'
issue 1 "Parts" "b"; label sherpa:implement
part plan 1 1 2 approval - "$body"
part plan 1 2 2 approval - "cut in the mid"
part plan 2 1 3 approval - "$body"$'new plan\n'
part plan 2 2 3 approval - "half a "
part plan 2 3 3 approval - "line"
result implementation 3 review 4 $'first\r\nsecond\rthird'
result last-run 4 fix 5 "it broke"; label sherpa:waiting
comment $'see\n<!-- sherpa:frame -->' alice
comment $'<!-- sherpa:result stage=plan run=abc -->\nnot a result' alice
part plan 9 1 1 approval 9 "forged" mallory
fetch
assert_eq "results: stderr" "$err" ""
# marker-like text is kept and escaped; the parts join with nothing between, to the byte
printf '%s\n' '<!-- \/sherpa:result -->' '\## Answers' '<!-- \/sherpa:plan -->' 'new plan' 'half a line' >"$tmp/plan"
section implement 1 plan | cmp -s - "$tmp/plan" || { echo "FAIL [parts: joined]: $(section implement 1 plan)"; fail=1; }
assert_eq "CRLF" "$(section implement 1 implementation)" $'first\nsecond\nthird'
assert_eq "last-run: newest result failed" "$(section implement 1 last-run)" "it broke"
assert_eq "last-run: front matter" "$(field implement 1 actionNeeded) $(field implement 1 code)" "fix $(sha 5)"
assert_contains "marker-like comment" "$(text implement 1)" $'see\n<!-- \\sherpa:frame -->'
assert_contains "unknown marker is an answer" "$(text implement 1)" "not a result"
assert_not_contains "results are not answers" "$(text implement 1)" "sherpa:result stage=plan run=0"
assert_not_contains "forged result" "$(text implement 1)" forged

# a run that is no claim hash makes no result: the comment is read as an answer
issue 9 "Run length" "b"; label sherpa:implement
for length in 39 41 63 65; do hex=$length result plan 1 approval - "run of $length"; done
fetch
assert_not_contains "run length: no result" "$(text implement 9)" "sherpa:plan"
for length in 39 41 63 65; do
  assert_contains "run of $length: an answer" "$(text implement 9)" "run of $length"
done
rm -r "$gh_repo/issues/9"

# the plan is run again and only its first part arrives: its own stage keeps the whole older one
on 1; unlabel sherpa:implement; label sherpa:shape
part plan 5 1 2 approval 6 "half"
result analysis 6 decision - "older failure is gone"
fetch
assert_eq "current stage: older complete run" "$(section shape 1 plan)" "$(cat "$tmp/plan")"
assert_not_contains "last-run: a later success" "$(text shape 1)" "sherpa:last-run"
assert_eq "code: newest run that records one" "$(field shape 1 code)" "$(sha 5)"

# the same half run as an EARLIER stage makes the issue unreadable
on 1; unlabel sherpa:shape; label sherpa:implement
part plan 7 1 1 approval 7 $'whole again'
issue 2 "Missing part" "b"; label sherpa:implement
part plan 1 1 1 approval - "old"
part plan 8 2 2 approval - "only the end"
issue 3 "Fine" "b"; label sherpa:frame
fetch
assert_exit "missing part: exit" "$rc" 0
assert_contains "missing part: reason" "$err" "#2: the newest Plan result misses a part"
assert_contains "missing part: left out" "$err" "issue #2 left out"
assert_eq "missing part: others stay" "$(copies)" "frame/sherpa-o-r-3.md implement/sherpa-o-r-1.md "
assert_eq "a later run repairs" "$(section implement 1 plan)" "whole again"
queued 2 implement; assert_exit "is_queued: unreadable" "$rc" 1

# a part without its closing marker, or without its heading, is missing
for broken in '/sherpa:result -->' '## Plan (part 1 of 1)'; do
  issue 2 "Broken" "b"; label sherpa:implement
  result plan 1 approval - "text"
  sed -i.bak "s|${broken}|gone|" "$fix/timeline"
  fetch
  assert_contains "broken part ($broken)" "$err" "#2: the newest Plan result misses a part"
done

# an unreadable issue loses its old copy
echo broken >"$gh_repo/issues/3/response.0"
fetch
assert_eq "unreadable: copy removed" "$(copies)" "implement/sherpa-o-r-1.md "
printf 'GET repos/o/r/collaborators/* \n' >"$FAKE_GH_DIR/fail"
rc=0; github_issues_fetch_one p 1 2>/dev/null || rc=$?
assert_exit "fetch_one unreadable: exit" "$rc" 1
assert_eq "fetch_one unreadable: copy removed" "$(copies)" ""
rm "$FAKE_GH_DIR/fail" "$gh_repo/issues/3/response.0"

# sourced by a strict caller, as the loop will do
strict() { bash -c 'set -euo pipefail; source "$1"; shift; "$@"' bash "$here/fetch-tickets.sh" "$@"; }
rm -r "$gh_repo/issues/2"
rc=0; strict github_issues_fetch_all p 2>"$tmp/err" && strict github_issues_is_queued p 3 frame 2>>"$tmp/err" || rc=$?
assert_exit "strict shell: exit" "$rc" 0
assert_eq "strict shell: stderr" "$(cat "$tmp/err")" ""

# a list or claims that cannot be read leave nothing runnable
for how in "" garbage empty silent; do
  rm -f "$FAKE_GH_DIR/fail"; fetch
  assert_contains "before a failed list ($how)" "$(copies)" sherpa-o-r-1
  echo "GET repos/o/r/issues $how" >"$FAKE_GH_DIR/fail"; fetch
  assert_exit "failed list ($how): exit" "$rc" 1
  assert_contains "failed list ($how): reason" "$err" "cannot list the issues"
  assert_eq "failed list ($how): no copy" "$(copies)" ""
  assert_eq "failed list ($how): a person's sherpa- ticket stays" "$(cat "$dir/backlog/sherpa-o-r-notes.md")" "own idea"
done
rm "$FAKE_GH_DIR/fail"; fetch
mv "$tmp/remote.git" "$tmp/away.git"
fetch
assert_exit "failed claim list: exit" "$rc" 1
assert_eq "failed claim list: no copy" "$(copies)" ""
assert_eq "failed claim list: other tickets stay" "$(cat "$dir/frame/mine.md")" "local ticket"
assert_eq "no leftovers" "$(find "$dir" -name '.fetch.*')" ""

# --- a GitHub project board: the card's column says which issues are read, and their stage ---
board=https://github.invalid/users/alice/projects/4
github_project="$FAKE_GH_DIR/projects/users/alice/4"
mkdir -p "$github_project"
mv "$tmp/away.git" "$tmp/remote.git"
printf 'backend:\n  type: github-projects\n  repository: %s\n  project: %s\n' "$url" "$board" >"$dir/settings.yaml"
rm -rf "$gh_repo/issues"; rm -f "$dir"/*/sherpa-o-r-[0-9]*.md

columns() { printf '%s\n' "$@" >"$github_project/columns"; }
six() { columns Backlog Frame SHAPE implement Analyze Done Icebox; }
item() { # <type> <column|""> <repository> <n> [<state>] [<archived>]: one card of the project
  local value=null content
  [ -z "$2" ] || value="{\"name\":\"$2\"}"
  content="{\"number\":$4,\"state\":\"${5:-OPEN}\",\"repository\":{\"nameWithOwner\":\"$3\"}}"
  [ "$1" = ISSUE ] || content='{}'
  printf '{"type":"%s","isArchived":%s,"fieldValueByName":%s,"content":%s}\n' \
    "$1" "${6:-false}" "$value" "$content" >>"$github_project/items"
}
dragged() { # <n> <column> [<mover>]: an issue of o/r whose card <mover> moved into <column>
  issue "$1" "Title $1" "The task."
  _event ProjectV2ItemStatusChangedEvent \
    "\"actor\":$(_by "${3:-alice}"),\"status\":\"$2\",\"project\":{\"url\":\"$board\"}"
  printf '{"createdAt":"%s","isArchived":false,"project":{"url":"%s"},"fieldValueByName":{"name":"%s"}}\n' \
    "$(at 0)" "$board" "$2" >"$fix/cards"
}
card() { dragged "$1" "$2" "${3:-}"; item ISSUE "$2" o/r "$1"; } # <n> <column> [<mover>]
count() { rc=0; out=$(github_project_card_count "$board" 2>"$tmp/err") || rc=$?; err=$(cat "$tmp/err"); }
no_board() { # <label> <reason part>: the read fails whole, and the copies of before are gone
  rm -f "$github_project/items.bad"
  fetch
  assert_exit "$1: exit" "$rc" 1
  assert_contains "$1: reason" "$err" "$2"
  assert_eq "$1: one line" "$(wc -l <<<"$err" | tr -d ' ')" 1
  assert_eq "$1: no copy" "$(copies)" ""
}
good() { # a board that reads, with a copy that a failing read must take away
  six; rm -f "$github_project"/{items,page_size,response.*} "$FAKE_GH_DIR/no_project_scope"
  card 1 Frame
  fetch
  assert_eq "good board" "$(copies)" "frame/sherpa-o-r-1.md "
}

six
card 1 Backlog; card 2 Frame; card 3 SHAPE; card 4 implement; card 5 Analyze; card 6 Done; card 7 Icebox
dragged 8 Frame; item ISSUE "" o/r 8 # a card in no column
fetch
assert_exit "project: exit" "$rc" 0
assert_eq "project: stderr" "$err" ""
assert_eq "project: a copy per stage column" "$(copies)" \
  "analyze/sherpa-o-r-5.md frame/sherpa-o-r-2.md implement/sherpa-o-r-4.md shape/sherpa-o-r-3.md "
assert_eq "project: queued" "$(state frame 2)" queued
assert_contains "project: text" "$(text frame 2)" "# Title 2"
queued 2 frame; assert_exit "project: is_queued" "$rc" 0
queued 1 frame; assert_exit "project: a Backlog card is not queued" "$rc" 1

# labels do not set the stage, sherpa:waiting still parks
on 2; label sherpa:waiting; label sherpa:implement
fetch
assert_eq "project: waiting" "$(state frame 2) $(field frame 2 parked)" "you frame"
assert_eq "project: the stage label adds no copy" "$(copies)" \
  "analyze/sherpa-o-r-5.md frame/sherpa-o-r-2.md implement/sherpa-o-r-4.md shape/sherpa-o-r-3.md "

echo 2 >"$github_project/page_size"
fetch
assert_exit "two pages and more: exit" "$rc" 0
assert_eq "two pages and more: every card" "$(copies)" \
  "analyze/sherpa-o-r-5.md frame/sherpa-o-r-2.md implement/sherpa-o-r-4.md shape/sherpa-o-r-3.md "
rm "$github_project/items" "$github_project/page_size"
card 1 Frame; card 2 Shape; card 3 Implement; echo 2 >"$github_project/page_size"
fetch
assert_eq "exactly two pages" "$(copies)" \
  "frame/sherpa-o-r-1.md implement/sherpa-o-r-3.md shape/sherpa-o-r-2.md "

# what is skipped; each issue of o/r here would give a copy if its card were read
rm -rf "$gh_repo/issues"; rm "$github_project/items" "$github_project/page_size"
dragged 1 Frame; item DRAFT_ISSUE Frame o/r 1
dragged 2 Frame; item PULL_REQUEST Frame o/r 2
dragged 3 Frame; item ISSUE Frame o/r 3 CLOSED
dragged 4 Frame; item ISSUE Frame o/r 4 OPEN true
dragged 5 Frame; item ISSUE Frame o/other 5   # the same number in another repository
dragged 6 Frame; item ISSUE Backlog o/r 6; item ISSUE Frame other/r 6
item REDACTED Backlog o/r 9
card 7 Frame
dragged 8 Frame; item ISSUE Frame O/R 8       # the repository in another case
fetch
assert_exit "skipped: exit" "$rc" 0
others() { # <n>: the line that counts the cards of other repositories
  echo "github-issues: skipped $1 card(s) of repositories other than o/r; if it was renamed or transferred, update backend.repository in settings.yaml"
}
assert_eq "skipped: stderr" "$err" "$(others 2)" # o/other 5 and other/r 6, no other kind of skip
assert_eq "skipped: the copies" "$(copies)" "frame/sherpa-o-r-7.md frame/sherpa-o-r-8.md "
assert_eq "the listing keeps each card's repository" "$(github_project_issues "$board")" \
  $'o/other 5\nother/r 6\no/r 7\nO/R 8'

count
assert_exit "count: exit" "$rc" 0
assert_eq "count: every kind of card" "$out" 10
echo 2 >"$github_project/page_size"; count
assert_eq "count: not one page" "$out" 10
rm "$github_project/items" "$github_project/page_size"; count
assert_eq "count: an empty project" "$out" 0

# a renamed repository: every card comes under another name, and the line says why nothing is left
good
rm "$github_project/items"; item ISSUE Frame o/renamed 1; item ISSUE Shape o/renamed 2
rc=0; github_issues_fetch_all p >"$tmp/out.txt" 2>"$tmp/err" || rc=$?
assert_exit "another name: exit" "$rc" 0
assert_eq "another name: no copy" "$(copies)" ""
assert_eq "another name: said on stderr" "$(cat "$tmp/err")" "$(others 2)"
assert_eq "another name: nothing on stdout" "$(cat "$tmp/out.txt")" ""

# a card that does not count is named, with its column and the way out
good
card 2 Shape mallory
fetch
assert_exit "ignored: exit" "$rc" 0
assert_eq "ignored: no copy" "$(copies)" "frame/sherpa-o-r-1.md "
assert_eq "ignored: named" "$err" "github-issues: issue #2 is ignored in the column Shape: the last move of the card was not made by a writer; move the card out of Shape and back in"
dragged 3 Frame; item ISSUE Frame o/r 3; rm "$fix/cards"
fetch
assert_contains "ignored: no card on the issue" "$err" \
  "issue #3 is ignored: the issue has no card on the project; add the issue to the project and move its card into a stage column"

# columns
good
rc=0; github_project_columns "$board" 2>"$tmp/err" || rc=$?
assert_exit "columns: exit" "$rc" 0
assert_eq "columns: quiet" "$(cat "$tmp/err")" ""
columns Backlog Framing Shape Implement Analyze Done
no_board "renamed column" "lacks the Status column(s): Frame"
good; columns Todo Frame Shape Implement Analyze
no_board "two missing columns" "lacks the Status column(s): Backlog, Done"
rc=0; github_project_columns "$board" 2>/dev/null || rc=$?
assert_exit "columns: missing" "$rc" 1
good; rm "$github_project/columns"
no_board "no Status field" "has no Status field with columns"

# any doubt fails the whole read
good; : >"$FAKE_GH_DIR/no_project_scope"
no_board "no scope" "run: gh auth refresh -s read:project"
count; assert_exit "count without scope: exit" "$rc" 1
assert_eq "count without scope: nothing printed" "$out" ""
rm "$FAKE_GH_DIR/no_project_scope"

good; mv "$github_project" "$github_project.away"
no_board "no project" "cannot read the project $board: gh: Could not resolve to a ProjectV2"
count; assert_exit "count without project: exit" "$rc" 1
assert_eq "count without project: nothing printed" "$out" ""
mv "$github_project.away" "$github_project"

page() { # <offset> <totalCount> <hasNextPage> <cursor> <nodes>: the answer for one page of cards
  printf '{"data":{"owner":{"projectV2":{"items":{"totalCount":%s,"pageInfo":{"hasNextPage":%s,"endCursor":%s},"nodes":%s}}}}}' \
    "$2" "$3" "$4" "$5" >"$github_project/response.$1"
}
node='{"type":"ISSUE","isArchived":false,"fieldValueByName":{"name":"Frame"},"content":{"number":1,"state":"OPEN","repository":{"nameWithOwner":"o/r"}}}'
for how in '' '{"data":{"owner":{"projectV2":{"items":' '{"data":{"owner":null}}' \
  '{"data":{"owner":{"projectV2":{"items":null}}}}' \
  '{"data":{"owner":{"projectV2":{}}},"errors":[{"message":"timeout"}]}'; do
  good; card 2 Shape; echo 1 >"$github_project/page_size"; printf '%s' "$how" >"$github_project/response.1"
  no_board "second page: '$how'" "project $board"
done
good; page 0 2 true '"c1"' "[$node]"; page 1 2 true '"c1"' "[$node]"
no_board "a cursor that does not move" "no next page"
good; page 0 2 true null "[$node]"
no_board "a next page without a cursor" "no next page"
good; page 0 2 false '"c1"' "[$node]"
no_board "a page is missing" "read 1 of the 2 cards"
good; card 2 Shape; echo 1 >"$github_project/page_size"; page 1 3 false '"c2"' "[$node]"
no_board "cards added while reading" "changed while it was read"
good; page 0 null false null "[]"
no_board "no card count" "incomplete answer"
count; assert_exit "count without a number: exit" "$rc" 1
assert_eq "count without a number: nothing printed" "$out" ""

for bad in null '{"type":null,"isArchived":false,"fieldValueByName":null,"content":null}' \
  "${node/false/null}" "${node/\{\"name\":\"Frame\"\}/\{\}}"; do
  good; page 0 1 false null "[$bad]"
  no_board "a null in a card: $bad" "a card of the project $board came back incomplete"
done
for bad in '{"type":"ISSUE","isArchived":false,"fieldValueByName":{"name":"Frame"},"content":null}' \
  "${node/\"OPEN\"/null}" "${node/\"o\/r\"/null}" "${node/\"number\":1/\"number\":null}"; do
  good; page 0 1 false null "[$bad]"
  no_board "a null in an issue: $bad" "an issue in the column Frame of the project $board came back incomplete"
done
good; item REDACTED Shape o/r 2
no_board "a card gh cannot see" "gh cannot see a card in the column Shape"

good
rc=0; strict github_issues_fetch_all p 2>"$tmp/err" && strict github_issues_is_queued p 1 frame 2>>"$tmp/err" || rc=$?
assert_exit "project, strict shell: exit" "$rc" 0
assert_eq "project, strict shell: stderr" "$(cat "$tmp/err")" ""
assert_eq "project, strict shell: count" "$(strict github_project_card_count "$board")" 1
assert_eq "no leftovers on a project board" "$(find "$dir" -name '.fetch.*')" ""

# a run that is being finished keeps its stage on an ignored card, with none of the issue's text
keep() { rc=0; github_issues_fetch_one p 1 shape 2>"$tmp/err" || rc=$?; assert_exit "keep $1: exit" "$rc" 0; }
good; rm "$fix/cards"; dragged 1 Frame mallory; keep ignored
assert_eq "keep ignored: stub" "$(cat "$dir/shape/sherpa-o-r-1.md")" "# Issue #1"
assert_eq "keep ignored: quiet" "$(cat "$tmp/err")" ""
assert_eq "keep ignored: one copy" "$(ls "$dir"/*/sherpa-o-r-1.md | wc -l)" 1
label sherpa:waiting; keep "ignored and waiting"
assert_eq "keep ignored and waiting: parked" "$(ticket_get "$dir/shape/sherpa-o-r-1.md" parked)" shape
good; dragged 1 Backlog; keep withdrawn
assert_eq "keep withdrawn: no copy" "$(ls "$dir"/*/sherpa-o-r-1.md 2>/dev/null)" ""
good; dragged 1 Frame mallory
sed -i.bak 's/"state":"OPEN"/"state":"CLOSED"/' "$fix/issue.json"; keep closed
assert_eq "keep closed: no copy" "$(ls "$dir"/*/sherpa-o-r-1.md 2>/dev/null)" ""

[ "$fail" -eq 0 ] && echo "PASS: all fetch cases ($format)" || echo "FAILED ($format)"
exit "$fail"
