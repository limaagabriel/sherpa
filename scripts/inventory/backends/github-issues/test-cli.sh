#!/usr/bin/env bash
# Usage: test-cli.sh [<case>...]   every case, or those named; at most 8 at a time
#        test-cli.sh --case <name>[:<arg>]   one case (needs the environment the first form sets)
# Input:  none; each case gets two machines (config folder and code clone each), one fake GitHub
#   (fake-gh.sh) and local bare repos for the claims and the code, all under one temp folder with
#   its own HOME and git config. Runs bin/sherpa. Needs git, yq, ps. Never touches the network.
# Output: "PASS: all CLI cases" or FAIL lines, each with its case, plus "FAILED".
# Exit:   0 when every case passes, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
source "$root/scripts/lib/assert.sh"
url=https://github.invalid/o/r

# --- the case's own world ---
setup_top() {
  local t=$TOP/template m
  mkdir -p "$t" "$TOP/bin" "$TOP/home"
  export HOME=$TOP/home
  printf '[user]\n name = t\n email = t@t.invalid\n' >"$HOME/.gitconfig"
  git init -q --bare -b main "$t/issues.git"
  git init -q --bare -b main "$t/code.git"
  git init -q -b main "$TOP/seed"
  git -C "$TOP/seed" commit -q --allow-empty -m seed
  git -C "$TOP/seed" push -q "$t/code.git" main
  for m in A B; do mkdir -p "$t/$m"; git clone -q "$t/code.git" "$t/$m/code"; done

  # the fake gh; once, after a call that holds the text of $CASE/when, it sources $CASE/do
  cat >"$TOP/bin/gh" <<'EOF'
#!/usr/bin/env bash
bash "$FAKE_GH" "$@"
rc=$?
if [ -f "$CASE/do" ] && [[ "$*" == *"$(cat "$CASE/when")"* ]]; then
  mv "$CASE/do" "$CASE/done"
  . "$CASE/done"
fi
exit "$rc"
EOF
  chmod +x "$TOP/bin/gh"

  # the runner: notes the run, does the case's part, commits and answers
  cat >"$TOP/agent.sh" <<'EOF'
echo "$MACHINE $TICKET_STAGE" >>"$CASE/runs"
echo "$MACHINE" >>work.txt; git add work.txt; git commit -qm "$TICKET_STAGE by $MACHINE"
[ ! -f "$CASE/agent-$MACHINE" ] || . "$CASE/agent-$MACHINE"
echo "STATUS: GATE protocol=1"
echo "result by $MACHINE"
EOF
}

world() { # <name>
  C=$TOP/$1
  cp -R "$TOP/template" "$C"
  mkdir -p "$C/tmp" "$C/home"
  export CASE=$C HOME=$C/home TMPDIR=$C/tmp FAKE_GH_DIR=$C/gh
  printf '[user]\n name = t\n email = t@t.invalid\n[url "%s"]\n insteadOf = %s\n' "$C/issues.git" "$url" \
    >"$HOME/.gitconfig"
  local m
  for m in A B; do
    git -C "$C/$m/code" remote set-url origin "$C/code.git"
    mkdir -p "$C/$m/config/inventory/p"/{backlog,frame,shape,implement,analyze,done}
    cat >"$C/$m/config/inventory/p/settings.yaml" <<EOF
name: Demo
backend:
  type: github-issues
  repository: $url
repository:
  path: $C/$m/code
worktree:
  pattern:
    path: $C/$m/wt/\$TICKET_ID
runner: MACHINE=$m bash "$TOP/agent.sh"
EOF
  done
  P=$C/A/config/inventory/p
  gh=$FAKE_GH_DIR/repos/o/r
  mkdir -p "$gh/permission" "$gh/issues"
  echo github.invalid >"$FAKE_GH_DIR/hosts"; echo tester >"$FAKE_GH_DIR/login"
  echo write >"$gh/permission/tester"; echo write >"$gh/permission/alice"
  : >"$FAKE_GH_DIR/writes.log"; : >"$C/runs"
  export C gh
}

# --- the issue, as people change it ---
_event() { printf '{"__typename":"%s","createdAt":"2026-01-01T10:01:00Z",%s}\n' "$1" "$2" >>"$gh/issues/$n/timeline"; }
_by() { printf '"actor":{"__typename":"User","login":"%s"}' "$1"; }
label() { # <n> <name>
  local n=$1; _event LabeledEvent "$(_by alice),\"label\":{\"name\":\"$2\"}"; echo "$2" >>"$gh/issues/$n/labels"
}
unlabel() { # <n> <name>
  local n=$1; _event UnlabeledEvent "$(_by alice),\"label\":{\"name\":\"$2\"}"
  grep -vx "$2" "$gh/issues/$n/labels" >"$C/tmp/labels" || true; cp "$C/tmp/labels" "$gh/issues/$n/labels"
}
comment() { # <n> <one line of JSON text>
  local n=$1
  _event IssueComment "\"lastEditedAt\":null,\"includesCreatedEdit\":false,\"editor\":null,\"author\":{\"__typename\":\"User\",\"login\":\"alice\"},\"body\":\"$2\""
}
issue() { # <n> [<label>...]: by a writer, who adds each label
  local n=$1 l; shift
  mkdir -p "$gh/issues/$n"; : >"$gh/issues/$n/timeline"; : >"$gh/issues/$n/labels"
  printf '{"number":%s,"state":"OPEN","title":"Title %s","body":"The task of %s.","createdAt":"2026-01-01T10:00:00Z","lastEditedAt":null,"author":{"__typename":"User","login":"alice"},"userContentEdits":{"totalCount":0,"nodes":[]}}\n' \
    "$n" "$n" "$n" >"$gh/issues/$n/issue.json"
  for l in "$@"; do label "$n" "$l"; done
}
close_issue() { sed 's/"state":"OPEN"/"state":"CLOSED"/' "$gh/issues/$1/issue.json" >"$C/tmp/i"; cp "$C/tmp/i" "$gh/issues/$1/issue.json"; }

# --- claims, running and looking ---
commit() { git -C "$C/issues.git" commit-tree "$(git -C "$C/issues.git" mktree </dev/null)" -m "$1"; }
claim() { # <n>: held by a machine; sets sha
  sha=$(commit "claim $1")
  git -C "$C/issues.git" update-ref "refs/sherpa/claims/$1" "$sha"
}
claims() { git -C "$C/issues.git" for-each-ref --format='%(refname:lstrip=3)' refs/sherpa/claims | tr '\n' ' '; }
run() { # <machine> <sherpa args...>: sets out, err and rc
  local m=$1; shift
  out=$(SHERPA_CONFIG_DIR=$C/$m/config bash "$root/bin/sherpa" "$@" 2>"$C/err"); rc=$?
  err=$(cat "$C/err")
}
refused() { # <label> <text>: exit 1, nothing on stdout, one line on stderr
  assert_exit "$1: exit" "$rc" 1
  assert_eq "$1: stdout" "$out" ""
  assert_eq "$1: one line" "$(wc -l <<<"$err" | tr -d ' ')" 1
  assert_contains "$1: reason" "$err" "$2"
}
publish() { # <n> <stage> <done|gate> <action> <run>: a result as the loop posts it
  echo "the result" >"$C/tmp/result"
  SHERPA_CONFIG_DIR=$C/A/config bash -c 'source "$1/scripts/lib/inventory.sh"; source "$2/publish-results.sh"
    github_issues_publish p "$3" "$4" "$5" "$6" "$7" "" "" "$8"' _ \
    "$root" "$here" "$1" "$2" "$3" "$4" "$C/tmp/result" "$5" 2>/dev/null
}
labels() { sort "$gh/issues/$1/labels" | tr '\n' ' '; }
state() { grep -o '"state":"[A-Z]*"' "$gh/issues/$1/issue.json" | cut -d'"' -f4; }
results() { grep -o '<!-- sherpa:result ' "$gh/issues/$1/timeline" | wc -l | tr -d ' '; } # <n>: result comments
writes() { cat "$FAKE_GH_DIR/writes.log"; }
snapshot() { (cd "$P" && find . | sort && find . -type f | sort | while read -r f; do cksum "$f"; done); }
ref() { git -C "$C/code.git" for-each-ref --format='%(refname) %(objectname)'; }
waiting_on_you() { sed -n '/^## Waiting on you$/,/^## Agent running$/p' <<<"$1"; }
group() { sed -n "/^## $2\$/,/^## /p" <<<"$1" | grep '^- ' | sed 's/.*sherpa-o-r-\([0-9]*\).*/\1/' | tr '\n' ' '; }
no_stop() { # a claim can be dropped again once this file is gone
  printf '#!/bin/sh\n[ ! -e "%s" ]\n' "$C/nodrop" >"$C/issues.git/hooks/update"
  chmod +x "$C/issues.git/hooks/update"
  : >"$C/nodrop"
}

# ------------------------------------------------------------------ board

case_board() {
  issue 1 sherpa:frame
  issue 2 sherpa:shape sherpa:waiting
  issue 3 sherpa:implement; claim 3
  issue 4
  # a dead run of this machine: the loop would settle it, the board must not
  issue 5 sherpa:analyze sherpa:running; claim 5
  mkdir -p "$P/claims"; echo "$sha 999999999 analyze" >"$P/claims/sherpa-o-r-5"
  printf '# Stale\n' >"$P/frame/sherpa-o-r-9.md"
  echo "the old board" >"$P/board.md"
  local before; before=$(snapshot)

  run A board p
  assert_exit "board: exit" "$rc" 0
  assert_eq "board: quiet" "$err" ""
  assert_contains "board: name" "$out" "# Demo"
  assert_eq "board: waiting" "$(group "$out" "Waiting on you")" "2 "
  assert_eq "board: running" "$(group "$out" "Agent running")" "3 5 "
  assert_eq "board: queued" "$(group "$out" "Queued for agent")" "1 "
  assert_contains "board: line" "$out" "- [Title 2](shape/sherpa-o-r-2.md) — shape (decision)"
  assert_not_contains "board: not a ticket" "$out" "Title 4"
  assert_not_contains "board: no old copy" "$out" "Stale"
  assert_eq "board: project folder" "$(snapshot)" "$before"
  assert_eq "board: no write" "$(writes)" ""
  assert_eq "board: claims" "$(claims)" "3 5 "
  assert_eq "board: temp removed" "$(ls -A "$C/tmp")" ""
}

# a GitHub project board: `board` reads GitHub too, so old copies never pass for the board
case_github-project-board() {
  local board=https://github.invalid/users/alice/projects/4 n column before
  local github_project=$FAKE_GH_DIR/projects/users/alice/4
  mkdir -p "$github_project"
  printf '%s\n' Backlog Frame Shape Implement Analyze Done >"$github_project/columns"
  sed -i.bak "s|type: github-issues|type: github-projects\\
  project: $board|" "$P/settings.yaml"
  rm "$P/settings.yaml.bak"
  for n in 1 2; do
    column=Shape; [ "$n" = 1 ] || column=Backlog
    issue "$n"
    _event ProjectV2ItemStatusChangedEvent "$(_by alice),\"status\":\"$column\",\"project\":{\"url\":\"$board\"}"
    printf '{"createdAt":"2026-01-01T10:00:00Z","isArchived":false,"project":{"url":"%s"},"fieldValueByName":{"name":"%s"}}\n' \
      "$board" "$column" >"$gh/issues/$n/cards"
    printf '{"type":"ISSUE","isArchived":false,"fieldValueByName":{"name":"%s"},"content":{"number":%s,"state":"OPEN","repository":{"nameWithOwner":"o/r"}}}\n' \
      "$column" "$n" >>"$github_project/items"
  done
  printf '# Stale\n' >"$P/frame/sherpa-o-r-9.md"
  echo "the old board" >"$P/board.md"
  before=$(snapshot)

  run A board p
  assert_exit "project board: exit" "$rc" 0
  assert_eq "project board: quiet" "$err" ""
  assert_eq "project board: queued" "$(group "$out" "Queued for agent")" "1 "
  assert_contains "project board: the card's stage" "$out" "shape/sherpa-o-r-1.md"
  assert_not_contains "project board: no old copy" "$out" "Stale"
  assert_not_contains "project board: no old board" "$out" "the old board"

  echo "the old board" >"$P/board.md"; before=$(snapshot)
  printf '%s\n' Backlog Framing Shape Implement Analyze Done >"$github_project/columns"
  run A board p
  refused "project column" "no board to show: the project $board lacks the Status column(s): Frame"

  sed -i.bak 's|projects/4$|projects/4/views/1|' "$P/settings.yaml"; rm "$P/settings.yaml.bak"
  run A board p
  refused "project view URL" "backend.project: takes the project's URL without a view"
  sed -i.bak 's|/views/1$||' "$P/settings.yaml"; rm "$P/settings.yaml.bak"

  assert_eq "project board: project folder" "$(snapshot)" "$before"
  assert_eq "project board: no write" "$(writes)" ""
}

case_unreachable() {
  issue 1 sherpa:frame; claim 1
  echo "the old board" >"$P/board.md"
  printf '# Stale\n' >"$P/frame/sherpa-o-r-1.md"
  local before; before=$(snapshot)

  echo "GET repos/o/r/issues" >"$FAKE_GH_DIR/fail"
  run A board p
  refused "no list" "no board to show: cannot list the issues of o/r"
  rm "$FAKE_GH_DIR/fail"

  mv "$C/issues.git" "$C/away.git"
  run A board p
  refused "no claims" "no board to show: cannot read the claims of $url"
  run A release p 1
  refused "release: no claims" "the claims on GitHub cannot be read, so nothing was changed: cannot read the claims of $url"
  mv "$C/away.git" "$C/issues.git"

  assert_eq "unreachable: project folder" "$(snapshot)" "$before"
  assert_eq "unreachable: no write" "$(writes)" ""
  assert_eq "unreachable: claim" "$(claims)" "1 "
}

case_leftout() {
  issue 1 sherpa:frame
  issue 2 sherpa:frame
  echo '{"data":' >"$gh/issues/2/response.0"
  run A board p
  assert_exit "left out: exit" "$rc" 0
  assert_contains "left out: named" "$err" "issue #2 left out"
  assert_eq "left out: the rest" "$(group "$out" "Queued for agent")" "1 "
}

case_local() {
  local settings=$P/settings.yaml
  printf '# Mine\n' >"$P/backlog/mine.md"
  printf 'repository:\n  path: %s\n' "$C/A/code" >"$settings"
  run A board p
  assert_exit "local: exit" "$rc" 0
  assert_contains "local: ticket" "$out" "- [Mine](backlog/mine.md) — backlog"
  assert_eq "local: board.md" "$(cat "$P/board.md")" "$out"
  run A release p 1
  refused "local: release" "release is for GitHub boards only, and p is a local one"

  # a local board with a broken file still shows, as it did
  printf 'name: [\n' >"$settings"
  run A board p
  assert_exit "broken old local: exit" "$rc" 0
  assert_contains "broken old local: board" "$out" "[Mine]"
  printf 'backend:\n  type: local\nname: [\n' >"$settings"
  run A board p
  assert_exit "broken local: exit" "$rc" 0
  assert_contains "broken local: board" "$out" "[Mine]"

  echo "the old board" >"$P/board.md"
  printf 'backend:\n  type: github-issues\n  repository: http://github.invalid/o/r\n' >"$settings"
  run A board p
  refused "bad url" "sherpa: settings.yaml: backend.repository:"
  run A release p 1
  refused "bad url: release" "sherpa: settings.yaml: backend.repository:"
  printf 'backend:\n  type: github-issues\n  repository: %s\nname: [\n' "$url" >"$settings"
  run A board p
  refused "broken github" "sherpa: settings.yaml"
  assert_eq "broken github: board.md" "$(cat "$P/board.md")" "the old board"
}

# ------------------------------------------------------------------ release

case_bad() {
  issue 1 sherpa:frame sherpa:running
  run A release p 1
  refused "no claim" "no machine holds issue #1, so there is nothing to release"

  claim 1
  local args n
  for args in "release" "release p" "release p 1 2"; do
    # shellcheck disable=SC2086
    run A $args
    assert_exit "usage [$args]" "$rc" 2
    assert_contains "usage text [$args]" "$err" "usage: sherpa init"
  done
  for n in 0 01 x 1x -1 1/../2 ""; do
    run A release p "$n"
    assert_exit "number [$n]" "$rc" 2
    assert_eq "number [$n]: text" "$err" "sherpa: release needs an issue number, like 12"
  done
  run A release nope 1
  refused "unknown project" "sherpa: unknown project: nope"
  run A release ../inventory/p 1
  refused "project outside" "sherpa: unknown project: ../inventory/p"

  out=$(bash "$here/release-claim.sh" p 2>&1); rc=$?
  assert_exit "release-claim.sh: usage" "$rc" 2
  out=$(bash "$here/show-board.sh" 2>&1); rc=$?
  assert_exit "show-board.sh: usage" "$rc" 2

  run A help
  assert_contains "help: release" "$out" "sherpa release <project> <issue number>"
  assert_contains "help: warning" "$(tr -s ' \n' '  ' <<<"$out")" "only when the machine that holds the issue is off (asleep is not off), or its loop is stopped and no run of the issue is left there"
  assert_contains "help: whole" "$out" "sherpa help"

  assert_eq "bad: no write" "$(writes)" ""
  assert_eq "bad: claim" "$(claims)" "1 "
}

case_release() {
  issue 1 sherpa:shape sherpa:running; claim 1
  # paused during the run: parking it again must still count
  issue 2 sherpa:shape sherpa:waiting; claim 2
  printf '# Stale\n' >"$P/shape/sherpa-o-r-1.md"
  local before n; before=$(snapshot)

  for n in 1 2; do
    run A release p "$n"
    assert_exit "release $n: exit" "$rc" 0
    assert_eq "release $n: quiet" "$err" ""
    assert_eq "release $n: line" "$out" \
      "released issue #$n: a notice is posted and it is parked with fix; remove sherpa:waiting to run it again"
    assert_eq "release $n: labels" "$(labels "$n")" "sherpa:shape sherpa:waiting "
    assert_eq "release $n: one notice" "$(results "$n")" 1
  done
  assert_contains "release: notice" "$(cat "$gh/issues/1/timeline")" \
    "sherpa could not finish the shape stage: claim released by hand, and work that was not pushed is still on that machine"
  assert_eq "release: claims" "$(claims)" ""
  assert_eq "release: project folder" "$(snapshot)" "$before"
  run B board p
  assert_contains "release: board 1" "$(waiting_on_you "$out")" "shape/sherpa-o-r-1.md) — shape (fix)"
  assert_contains "release: board 2" "$(waiting_on_you "$out")" "shape/sherpa-o-r-2.md) — shape (fix)"
}

case_live() {
  issue 1 sherpa:shape sherpa:running; claim 1
  set -m; sleep 30 </dev/null >/dev/null 2>&1 & local pid=$!; set +m
  mkdir -p "$P/claims"
  echo "$sha $pid shape" >"$P/claims/sherpa-o-r-1"
  run A release p 1
  refused "live" "issue #1 is being run on this machine: process group $pid still has processes"
  assert_contains "live: how to look" "$(eval "$(sed 's/.*`\(.*\)`.*/\1/' <<<"$err")")" "sleep 30"
  assert_contains "live: what next" "$err" "end them first"
  assert_eq "live: no write" "$(writes)" ""
  assert_eq "live: claim" "$(claims)" "1 "

  # the record is of a claim this run lost
  local other; other=$(commit other)
  echo "$other $pid shape" >"$P/claims/sherpa-o-r-1"
  run A release p 1
  assert_exit "lost record: exit" "$rc" 0
  assert_eq "lost record: claims" "$(claims)" ""
  assert_eq "lost record: kept" "$(cat "$P/claims/sherpa-o-r-1")" "$other $pid shape"

  kill "$pid"; wait "$pid" 2>/dev/null
  unlabel 1 sherpa:waiting; claim 1
  echo "$sha $pid shape" >"$P/claims/sherpa-o-r-1"
  run A release p 1
  assert_exit "dead: exit" "$rc" 0
  assert_eq "dead: claims" "$(claims)" ""
}

case_posted() {
  # posted in full, the park and the close failed
  issue 1 sherpa:frame sherpa:running; claim 1
  echo 1 >"$FAKE_GH_DIR/writes_left"; publish 1 frame gate approval "$sha"
  issue 2 sherpa:analyze sherpa:running; claim 2
  echo 1 >"$FAKE_GH_DIR/writes_left"; publish 2 analyze done review "$sha"
  issue 3 sherpa:frame sherpa:running; claim 3
  echo 1 >"$FAKE_GH_DIR/writes_left"; publish 3 frame gate approval "$sha"
  assert_eq "posted: not parked yet" "$(labels 1)" "sherpa:frame sherpa:running "
  local three=$sha

  rm "$FAKE_GH_DIR/writes_left"
  # once settled, the issue is not read again: a read that fails then changes nothing
  echo "DELETE repos/o/r/issues/1/labels/sherpa:running" >"$C/when"
  echo "echo '{\"data\":' >\"\$gh/issues/1/response.0\"" >"$C/do"
  run A release p 1
  assert_exit "posted: exit" "$rc" 0
  assert_eq "posted: line" "$out" "released issue #1: what was already posted stays the result, and its last steps are done"
  assert_eq "posted: labels" "$(labels 1)" "sherpa:frame sherpa:waiting "
  assert_eq "posted: no notice" "$(results 1)" 1
  run A release p 2
  assert_exit "posted done: exit" "$rc" 0
  assert_eq "posted done: closed" "$(state 2) $(labels 2)" "CLOSED "
  assert_eq "posted done: no notice" "$(results 2)" 1

  echo 0 >"$FAKE_GH_DIR/writes_left"
  run A release p 3
  refused "settle fails" "issue #3 is not released: its result is already posted, but #3: cannot add the label sherpa:waiting"
  assert_contains "settle fails: safe" "$err" "running the command again is safe"
  assert_eq "settle fails: claim" "$(claims)" "3 "
  rm "$FAKE_GH_DIR/writes_left"
  run A release p 3
  assert_exit "settle again: exit" "$rc" 0
  assert_eq "settle again: labels" "$(labels 3)" "sherpa:frame sherpa:waiting "
  assert_eq "settle again: no notice" "$(results 3)" 1
  assert_eq "settle again: claims" "$(claims)" ""
  rm "$gh/issues/1/response.0"
  run B board p
  assert_contains "posted: the action stays" "$(waiting_on_you "$out")" "frame/sherpa-o-r-1.md) — frame (approval)"
}

# the loop's own recovery posts its notice and cannot drop the claim: release finds that notice
case_recovered() {
  issue 1 sherpa:shape sherpa:running; claim 1
  mkdir -p "$P/claims"; echo "$sha 999999999 shape" >"$P/claims/sherpa-o-r-1"
  no_stop
  run A loop p --once
  assert_contains "recovered: notice" "$(cat "$gh/issues/1/timeline")" "the loop stopped during this run"
  assert_eq "recovered: claim" "$(claims)" "1 "
  rm "$C/nodrop"
  run B release p 1
  assert_exit "recovered: exit" "$rc" 0
  assert_eq "recovered: one notice" "$(results 1)" 1
  assert_eq "recovered: claims" "$(claims)" ""
}

case_closed() {
  issue 1 sherpa:frame sherpa:running; claim 1; close_issue 1
  issue 2 sherpa:running; claim 2
  local n
  for n in 1 2; do
    : >"$FAKE_GH_DIR/writes.log"
    echo 0 >"$FAKE_GH_DIR/writes_left"
    run A release p "$n"
    refused "closed $n: write fails" "issue #$n is not released: #$n: cannot remove the label sherpa:running"
    assert_contains "closed $n: claim" "$(claims)" "$n "
    rm "$FAKE_GH_DIR/writes_left"
    : >"$FAKE_GH_DIR/writes.log"
    run A release p "$n"
    assert_exit "closed $n: exit" "$rc" 0
    assert_eq "closed $n: line" "$out" "released issue #$n: it is closed or opted out, so nothing was posted"
    assert_eq "closed $n: one write" "$(writes)" "DELETE repos/o/r/issues/$n/labels/sherpa:running "
  done
  assert_eq "closed: claims" "$(claims)" ""
}

case_unreadable() {
  issue 1 sherpa:shape sherpa:running; claim 1
  # one read fails: a result may be posted already, so no later read may lead to a notice
  echo '{"data":' >"$gh/issues/1/response.0"
  echo "graphql -f query" >"$C/when"
  echo 'rm "$gh/issues/1/response.0"' >"$C/do"
  run A release p 1
  refused "no answer" "issue #1 cannot be read, so nothing was changed: "
  assert_contains "no answer: what next" "$err" "If GitHub could not be reached, run release again"

  # readable, but an earlier stage's result misses a part
  local n=2 stage heading
  for stage in frame:Frame implement:Implementation; do
    heading=${stage#*:} stage=${stage%:*}
    issue "$n" sherpa:analyze sherpa:running; claim "$n"
    comment "$n" "<!-- sherpa:result stage=${heading,,} run=$(printf '%040d' 7) part=1/2 action=approval code=- -->\\n## $heading (part 1 of 2)\\ntext\\n<!-- /sherpa:result -->"
    run A release p "$n"
    refused "missing $heading" "issue #$n is not released: issue unreadable: #$n: the newest $heading result misses a part."
    assert_contains "missing $heading: way out" "$err" \
      "Move the stage label back to sherpa:$stage, the stage of that result, then run release again"
    n=$((n + 1))
  done

  assert_eq "unreadable: no write" "$(writes)" ""
  assert_eq "unreadable: claims" "$(claims)" "1 2 3 "
}

# a machine is lost between two parts of a result and the stage label is moved on: the way out that
# release names works
case_halfposted() {
  issue 1 sherpa:shape
  # A's run posts two parts and is killed, as a whole, once the first is on the issue
  echo 'echo "STATUS: GATE protocol=1"; seq 20000; exit 0' >"$C/agent-A"
  echo "POST repos/o/r/issues/1/comments" >"$C/when"
  echo 'read -r _ pgid _ <"$CASE/A/config/inventory/p/claims/sherpa-o-r-1"; kill -KILL -- -"$pgid"' >"$C/do"
  run A loop p --once
  assert_eq "half: one part of two" "$(grep -o 'part=[0-9]*/[0-9]*' "$gh/issues/1/timeline" | tr '\n' ' ')" "part=1/2 "
  assert_eq "half: left running" "$(labels 1)$(claims)" "sherpa:running sherpa:shape 1 "

  unlabel 1 sherpa:shape; label 1 sherpa:implement
  run B release p 1
  refused "half: moved on" "issue #1 is not released: issue unreadable: #1: the newest Plan result misses a part."
  assert_contains "half: way out" "$err" \
    "Move the stage label back to sherpa:shape, the stage of that result, then run release again"

  unlabel 1 sherpa:implement; label 1 sherpa:shape
  run B release p 1
  assert_exit "half: back" "$rc" 0
  assert_contains "half: notice" "$out" "a notice is posted and it is parked with fix"
  assert_eq "half: parked" "$(labels 1)" "sherpa:shape sherpa:waiting "
  assert_eq "half: dropped" "$(claims)" ""

  unlabel 1 sherpa:waiting
  run B loop p --once
  assert_contains "half: B runs it" "$out" "TICKET p/sherpa-o-r-1 shape: gate"
  assert_eq "half: B's result is there" "$(results 1)" 3
  # a whole plan is what the next stage needs: the issue reads again after moving on
  unlabel 1 sherpa:shape; label 1 sherpa:implement
  run B board p
  assert_eq "half: next stage" "$(group "$out" "Queued for agent")" "1 "
  assert_eq "half: next stage quiet" "$err" ""
}

# each write of a release fails in turn, and a second run finishes it
case_fail() { # <which>
  issue 1 sherpa:shape sherpa:waiting sherpa:running; claim 1
  local said
  case $1 in
    1) echo 0 >"$FAKE_GH_DIR/writes_left"; said="not released: nothing was changed, as #1: cannot remove the label sherpa:waiting" ;;
    2) echo 1 >"$FAKE_GH_DIR/writes_left"; said="not released: sherpa:waiting is removed, but #1: cannot post part 1 of 1" ;;
    3) echo 2 >"$FAKE_GH_DIR/writes_left"; said="not released: the notice is posted, but #1: cannot add the label sherpa:waiting" ;;
    4) echo 3 >"$FAKE_GH_DIR/writes_left"; said="not released: the notice is posted and the issue parked, but #1: cannot remove the label sherpa:running" ;;
    5) no_stop; said="not released: a notice is posted and it is parked with fix, but claim for issue 1 not dropped" ;;
    6) # the drop fails and the claims cannot be read
      echo "DELETE repos/o/r/issues/1/labels/sherpa:running" >"$C/when"
      echo 'mv "$CASE/issues.git" "$CASE/away.git"' >"$C/do"
      said="not released: a notice is posted and it is parked with fix, but claim for issue 1 not dropped" ;;
  esac
  run A release p 1
  refused "fail $1" "$said"
  assert_contains "fail $1: safe" "$err" "The claim is kept, and running the command again is safe"
  [ "$1" != 6 ] || mv "$C/away.git" "$C/issues.git"
  assert_eq "fail $1: claim" "$(claims)" "1 "

  rm -f "$FAKE_GH_DIR/writes_left" "$C/nodrop"
  run A release p 1
  assert_exit "fail $1: again" "$rc" 0
  assert_eq "fail $1: one notice" "$(results 1)" 1
  assert_eq "fail $1: labels" "$(labels 1)" "sherpa:shape sherpa:waiting "
  assert_eq "fail $1: claims" "$(claims)" ""
  run B board p
  assert_contains "fail $1: board" "$(waiting_on_you "$out")" "shape (fix)"
}

# another machine takes the claim after it was read
case_taken() {
  issue 1 sherpa:shape sherpa:running; claim 1
  local other; other=$(commit other)
  echo "DELETE repos/o/r/issues/1/labels/sherpa:running" >"$C/when"
  echo "git -C \"\$CASE/issues.git\" update-ref refs/sherpa/claims/1 $other" >"$C/do"
  run A release p 1
  assert_exit "taken: exit" "$rc" 1
  assert_eq "taken: stdout" "$out" ""
  assert_eq "taken: one line" "$(wc -l <<<"$err" | tr -d ' ')" 1
  assert_contains "taken: why" "$err" "The claim changed meanwhile, so it is left as it is"
  assert_not_contains "taken: no second try" "$err" "again is safe"
  assert_eq "taken: the new claim stays" "$(git -C "$C/issues.git" rev-parse refs/sherpa/claims/1)" "$other"
}

# the machine was not off: released during its run, another machine runs the issue, then it ends
case_late() {
  issue 1 sherpa:shape
  cat >"$C/agent-A" <<'EOF'
root=$ROOT
( export SHERPA_CONFIG_DIR=$CASE/B/config
  bash "$root/bin/sherpa" release p 1 >"$CASE/released" 2>&1
  unlabel 1 sherpa:waiting
  bash "$root/bin/sherpa" loop p --once >"$CASE/loop-B" 2>&1 )
git -C "$CASE/code.git" for-each-ref --format='%(refname) %(objectname)' >"$CASE/origin"
EOF
  export -f _event _by unlabel
  export ROOT=$root
  run A loop p --once
  assert_eq "late: released" "$(cat "$C/released")" \
    "released issue #1: a notice is posted and it is parked with fix; remove sherpa:waiting to run it again"
  assert_eq "late: both ran" "$(tr '\n' ' ' <"$C/runs")" "A shape B shape "
  assert_contains "late: B's result" "$(cat "$C/loop-B")" "TICKET p/sherpa-o-r-1 shape: gate"
  assert_eq "late: origin unchanged" "$(ref)" "$(cat "$C/origin")"
  assert_contains "late: origin has B's work" "$(git -C "$C/code.git" log -1 --format=%s sherpa-o-r-1)" "shape by B"
  assert_eq "late: notice and B's result only" "$(results 1)" 2
  assert_not_contains "late: nothing of A" "$(cat "$gh/issues/1/timeline")" "result by A"
  assert_contains "late: A says why" "$err" "the claim on issue #1 is lost"
  assert_eq "late: claims" "$(claims)" ""
}

# ------------------------------------------------------------------ a GitHub project board

board_url=https://github.invalid/users/alice/projects/4
on_project() { # turns both machines' settings to a project board
  local m conf list=$FAKE_GH_DIR/projects/users/alice/4
  mkdir -p "$list"
  printf '%s\n' Backlog Frame Shape Implement Analyze Done >"$list/columns"
  : >"$list/items"
  for m in A B; do
    conf=$C/$m/config/inventory/p/settings.yaml
    sed "s|type: github-issues|type: github-projects\\
  project: $board_url|" "$conf" >"$conf.new" && mv "$conf.new" "$conf"
  done
}
drag() { gh fake move o/r "$1" "$board_url" "$2" "${3:-alice}" "${4:-User}"; } # <n> <column> [<login> [<type>]]
card() { issue "$1"; drag "$1" "$2"; } # <n> <column>: an issue whose card a writer moved there
hold() { # <n> <stage>: claimed as the loop does it, by a machine that is off from now on
  bash -c 'source "$1/claim.sh"; github_issues_claim_take "$2" "$3" "$4" "$5"' _ \
    "$here" "$url" "$1" "$2" "$C/tmp/held"
  label "$1" sherpa:running
  : >"$FAKE_GH_DIR/writes.log"
}
# a Status write is a GraphQL mutation or `gh project`, not under repos/; bodies take more lines
card_writes() { writes | grep -E '^(POST|PUT|PATCH|DELETE|PROJECT) ' | grep -vE '^[A-Z]+ repos/' || true; }
noticed() { # <label> <n> <stage>: the notice names that stage, the issue is parked, nothing is held
  assert_eq "$1: one notice" "$(results "$2")" 1
  assert_contains "$1: stage" "$(cat "$gh/issues/$2/timeline")" \
    "sherpa could not finish the $3 stage: claim released by hand"
  assert_eq "$1: labels" "$(labels "$2")" "sherpa:waiting "
  assert_eq "$1: claims" "$(claims)" ""
  assert_eq "$1: no card is written" "$(card_writes)" ""
}

case_project-board() {
  on_project
  card 1 Shape
  card 2 Frame; label 2 sherpa:waiting
  card 3 Implement; hold 3 implement
  issue 4; drag 4 Shape github-project-automation Bot
  : >"$FAKE_GH_DIR/writes.log"
  local before; before=$(snapshot)

  run A board p
  assert_exit "cards: exit" "$rc" 0
  assert_eq "cards: waiting" "$(group "$out" "Waiting on you")" "2 "
  assert_eq "cards: running" "$(group "$out" "Agent running")" "3 "
  assert_eq "cards: queued" "$(group "$out" "Queued for agent")" "1 "
  assert_not_contains "cards: ignored is no ticket" "$out" "Title 4"
  assert_eq "cards: ignored is named" "$err" "github-issues: issue #4 is ignored in the column Shape: \
the last move of the card was not made by a writer; move the card out of Shape and back in"
  assert_eq "cards: project folder" "$(snapshot)" "$before"
  assert_eq "cards: no write" "$(writes)" ""
  assert_eq "cards: claims" "$(claims)" "3 "
}

case_project-release() {
  on_project
  card 1 Shape; hold 1 shape
  run B release p 1
  assert_exit "held: exit" "$rc" 0
  assert_eq "held: line" "$out" \
    "released issue #1: a notice is posted and it is parked with fix; remove sherpa:waiting to run it again"
  noticed held 1 shape
}

case_project-moved() { # a writer moved the card on after the claim
  on_project
  card 1 Shape; hold 1 shape
  drag 1 Implement
  run B release p 1
  assert_exit "moved: exit" "$rc" 0
  noticed moved 1 shape
  assert_not_contains "moved: not the new stage" "$(cat "$gh/issues/1/timeline")" "the implement stage"
}

case_project-ignored() { # <bot|backlog|outsider|archived|nocard>
  on_project
  card 1 Shape; hold 1 shape
  local why="the last move of the card was not made by a writer" f
  local way="move the card out of Implement and back in"
  case $1 in
    bot | backlog) # moving it out and back into Done or Backlog would opt the issue out
      local column=Done; [ "$1" = bot ] || column=Backlog
      drag 1 "$column" github-project-automation Bot
      way="move the card out of $column into a stage column" ;;
    outsider) drag 1 Implement mallory ;;
    archived)
      why="the card is archived" way="restore the card, then move the card out of Shape and back in"
      for f in "$gh/issues/1/cards" "$FAKE_GH_DIR/projects/users/alice/4/items"; do
        sed 's/"isArchived":false/"isArchived":true/' "$f" >"$f.new" && mv "$f.new" "$f"
      done ;;
    nocard) # taken off the project
      why="the issue has no card on the project"
      way="add the issue to the project and move its card into a stage column"
      rm "$gh/issues/1/cards"; : >"$FAKE_GH_DIR/projects/users/alice/4/items" ;;
  esac
  : >"$FAKE_GH_DIR/writes.log"
  run B release p 1
  assert_exit "ignored: exit" "$rc" 0
  assert_eq "ignored: line" "$out" "released issue #1: a notice is posted and it is parked with fix; \
it is ignored ($why), so $way to run it again"
  noticed ignored 1 shape
  assert_eq "ignored: still open" "$(state 1)" OPEN
}

case_project-withdrawn() { # <Backlog|Done|closed>
  on_project
  card 1 Shape; hold 1 shape
  if [ "$1" = closed ]; then close_issue 1; else drag 1 "$1"; fi
  : >"$FAKE_GH_DIR/writes.log"
  run B release p 1
  assert_exit "withdrawn: exit" "$rc" 0
  assert_eq "withdrawn: line" "$out" "released issue #1: it is closed or opted out, so nothing was posted"
  assert_eq "withdrawn: one write" "$(writes)" "DELETE repos/o/r/issues/1/labels/sherpa:running "
  assert_eq "withdrawn: claims" "$(claims)" ""
}

case_project-halfposted() { # an earlier stage's result misses a part: the way out is a card move
  on_project
  card 1 Analyze; hold 1 analyze
  comment 1 "<!-- sherpa:result stage=frame run=$(printf '%040d' 7) part=1/2 action=approval code=- -->\\n## Frame (part 1 of 2)\\ntext\\n<!-- /sherpa:result -->"
  run B release p 1
  refused "half" "issue #1 is not released: issue unreadable: #1: the newest Frame result misses a part."
  assert_contains "half: way out" "$err" \
    "Move the card back to Frame, the column of that result, then run release again"
  assert_eq "half: no write" "$(writes)" ""
  assert_eq "half: claim" "$(claims)" "1 "

  drag 1 Frame
  run B release p 1
  assert_exit "half: the way out works" "$rc" 0
  assert_eq "half: claim dropped" "$(claims)" ""
}

case_project-nameless-claim() { # the claim does not say which stage ran, so no stage is guessed
  on_project
  card 1 Shape; claim 1
  : >"$FAKE_GH_DIR/writes.log"
  run B release p 1
  refused "nameless" "the claim of issue 1 does not name one stage"
  assert_eq "nameless: no write" "$(writes)" ""
  assert_eq "nameless: claim" "$(claims)" "1 "
}

case_project-forged-claim() { # two stage lines are not a stage
  on_project
  card 1 Shape; label 1 sherpa:waiting
  local sha
  sha=$(git -C "$C/issues.git" commit-tree "$(git -C "$C/issues.git" mktree </dev/null)" \
    -m "sherpa claim x" -m $'stage shape\nstage implement')
  git -C "$C/issues.git" update-ref refs/sherpa/claims/1 "$sha"
  : >"$FAKE_GH_DIR/writes.log"
  run B release p 1
  refused "forged" "the claim of issue 1 does not name one stage"
  assert_eq "forged: no write" "$(writes)" ""
  assert_eq "forged: nothing posted" "$(results 1)" 0
  assert_eq "forged: labels" "$(labels 1)" "sherpa:waiting "
  assert_eq "forged: claim" "$(git -C "$C/issues.git" rev-parse refs/sherpa/claims/1)" "$sha"
}

case_project-claim-changed() { # <replaced|dropped>: between the list of claims and the read of one
  on_project
  card 1 Shape; hold 1 shape
  local new=
  if [ "$1" = replaced ]; then
    new=$(commit "another machine")
    echo "git -C '$C/issues.git' update-ref refs/sherpa/claims/1 $new" >"$C/do"
  else echo "git -C '$C/issues.git' update-ref -d refs/sherpa/claims/1" >"$C/do"; fi
  echo "graphql -f query" >"$C/when" # the look for a posted result comes before the claim is read
  run B release p 1
  refused "changed" "issue #1: nothing was changed. The claim changed meanwhile, so it is left as it is"
  assert_not_contains "changed: no rerun advice" "$err" "again"
  assert_eq "changed: no write" "$(writes)" ""
  assert_eq "changed: claim" "$(git -C "$C/issues.git" for-each-ref --format='%(objectname)' refs/sherpa/claims)" "$new"
}

# the loop introduces the board it works on
case_intro() {
  run A loop p --once
  assert_exit "issues: exit" "$rc" 0
  assert_contains "issues: name" "$err" ": looping Demo (p)"
  assert_contains "issues: board" "$err" "  board   github-issues, $url
  code    $C/A/code
"
  assert_not_contains "issues: once" "$err" "next pass at"
  on_project
  run A loop p --once
  assert_exit "project: exit" "$rc" 0
  assert_contains "project: board" "$err" "  board   github-projects, $url, project $board_url
  code    $C/A/code
"
}

CASES=(board github-project-board unreachable leftout local bad release live posted recovered closed unreadable halfposted
  taken late intro
  fail:1 fail:2 fail:3 fail:4 fail:5 fail:6
  project-board project-release project-moved project-ignored:bot project-ignored:backlog project-ignored:outsider project-ignored:archived project-ignored:nocard
  project-withdrawn:Backlog project-withdrawn:Done project-withdrawn:closed project-halfposted
  project-nameless-claim project-forged-claim project-claim-changed:replaced project-claim-changed:dropped)

if [ "${1:-}" = --case ]; then
  IFS=: read -r -a spec <<<"$2"
  fail=0
  world "${2//:/-}"
  "case_${spec[0]}" ${spec[@]+"${spec[@]:1}"}
  [ "$fail" = 0 ] && : >"$C/ok"
  exit "$fail"
fi
[ $# -eq 0 ] || CASES=("$@")

TOP=$(mktemp -d) || exit 1
[ -n "${KEEP:-}" ] && echo "kept: $TOP" || trap 'rm -rf "$TOP"' EXIT
export TOP FAKE_GH=$here/fake-gh.sh GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL SHERPA_CONFIG_DIR SHERPA_SCRIPTS SHERPA_MAX_OUTPUT
setup_top
export PATH="$TOP/bin:$PATH"

printf '%s\n' "${CASES[@]}" |
  xargs -P 8 -I{} bash -c 'n=${3//:/-}; bash "$1" --case "$3" >"$2/$n.log" 2>&1' _ "$here/${0##*/}" "$TOP" {}
failed=0
for name in "${CASES[@]}"; do
  n=${name//:/-}
  [ -e "$TOP/$n/ok" ] && continue
  failed=1
  grep '^FAIL' "$TOP/$n.log" | sed "s|^|$name: |" || { echo "$name: FAIL, the case ended early:"; tail -n 5 "$TOP/$n.log"; }
done
[ "$failed" = 0 ] && echo "PASS: all CLI cases (${#CASES[@]})" || { echo FAILED; exit 1; }
