#!/usr/bin/env bash
# Usage: test-loop.sh [<case>...]   every case, or those named; at most 8 at a time
#        test-loop.sh --case <name>[:<arg>...]   one case (needs the environment the first form sets)
# Input:  none; each case gets two machines (config folder and code clone each), one fake GitHub
#   (fake-gh.sh) and local bare repos for the claims and the code, all under one temp folder with
#   its own HOME and git config. Runs run.sh as `sherpa loop` does, one process group per pass.
#   The project-* cases turn both machines to a GitHub project board (on_project); each of those
#   also fails on a write that could set a card's Status. Needs git, yq, jq, ps. Never touches the network.
# Output: "PASS: all loop cases" or FAIL lines, each with its case, plus "FAILED".
# Exit:   0 when every case passes, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
source "$here/../../../lib/assert.sh"
url=https://github.invalid/o/r

# --- the case's own world ---
world() { # <name>
  C=$TOP/$1
  cp -R "$TOP/template" "$C"
  mkdir -p "$C/tmp" "$C/home" "$C/seen"
  export CASE=$C HOME=$C/home TMPDIR=$C/tmp FAKE_GH_DIR=$C/gh
  printf '[user]\n name = t\n email = t@t.invalid\n[url "%s"]\n insteadOf = %s\n' "$C/issues.git" "$url" \
    >"$HOME/.gitconfig"
  local m
  for m in A B; do
    git -C "$C/$m/code" remote set-url origin "$C/code.git"
    mkdir -p "$C/$m/config/inventory/p"/{backlog,frame,shape,implement,analyze,done}
    cat >"$C/$m/config/inventory/p/settings.yaml" <<EOF
backend:
  type: github-issues
  repository: $url
repository:
  path: $C/$m/code
worktree:
  pattern:
    path: $C/$m/wt/\$TICKET_ID
runner: bash "$TOP/agent.sh"
EOF
  done
  gh=$FAKE_GH_DIR/repos/o/r
  mkdir -p "$gh/permission" "$gh/issues"
  echo github.invalid >"$FAKE_GH_DIR/hosts"; echo tester >"$FAKE_GH_DIR/login"
  echo write >"$gh/permission/tester"; echo write >"$gh/permission/alice"
  : >"$FAKE_GH_DIR/writes.log"; : >"$C/runs"
  export C gh
}
finish_case() { : >"$C/release"; } # a helper left waiting for this ends by itself

# --- the issue, as people change it ---
_event() { printf '{"__typename":"%s","createdAt":"2026-01-01T10:01:00Z",%s}\n' "$1" "$2" >>"$gh/issues/$n/timeline"; }
_by() { printf '"actor":{"__typename":"User","login":"%s"}' "$1"; }
label() { # <n> <name> [<actor>]
  local n=$1; _event LabeledEvent "$(_by "${3:-alice}"),\"label\":{\"name\":\"$2\"}"; echo "$2" >>"$gh/issues/$n/labels"
}
unlabel() { # <n> <name>
  local n=$1; _event UnlabeledEvent "$(_by alice),\"label\":{\"name\":\"$2\"}"
  grep -vx "$2" "$gh/issues/$n/labels" >"$C/tmp/labels" || true; cp "$C/tmp/labels" "$gh/issues/$n/labels"
}
comment() { # <n> <one line>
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

# --- running and looking ---
pass() { rc=0; bash "$TOP/pass.sh" "$1" || rc=$?; } # <machine>
gone() { # <process group>: waits until no process of it is left, so the next pass cannot see one
  local i
  for ((i = 0; i < 500; i++)); do kill -0 -- -"$1" 2>/dev/null || return 0; sleep 0.02; done
  echo "FAIL [gone]: processes of $1 stay"; fail=1
}
group_of() { cat "$C/pg-$1"; } # <machine>: of its last pass
labels() { sort "$gh/issues/$1/labels" | tr '\n' ' '; }
state() { grep -o '"state":"[A-Z]*"' "$gh/issues/$1/issue.json" | cut -d'"' -f4; }
nwrites() { grep -cE '^(POST|DELETE|PATCH) ' "$FAKE_GH_DIR/writes.log"; } # gh writes; a comment spans lines
results() { # <n>: "<section>:<part>/<parts>" for every result comment, in order
  { grep -o '<!-- sherpa:result stage=[a-z-]* run=[0-9a-f]* part=[0-9]*/[0-9]*' "$gh/issues/$1/timeline" || true; } |
    sed 's/.*stage=\([a-z-]*\) run=[0-9a-f]* part=/\1:/' | tr '\n' ' '
}
posted() { cat "$gh/issues/$1/timeline"; }
claims() { git -C "$C/issues.git" for-each-ref --format='%(refname:lstrip=3)' refs/sherpa/claims | tr '\n' ' '; }
records() { ls "$C/$1/config/inventory/p/claims" 2>/dev/null | tr '\n' ' '; } # <machine>
branch() { git -C "$C/code.git" rev-parse -q --verify "refs/heads/sherpa-o-r-$1" || echo none; } # <n>
tip() { git -C "$C/$1/code" rev-parse -q --verify "refs/heads/sherpa-o-r-$2" || echo none; } # <machine> <n>
runs() { tr '\n' ' ' <"$C/runs"; }
board() { cat "$C/$1/config/inventory/p/board.md"; } # <machine>
nothing_held() { # <label> <machine>
  assert_eq "$1: claims" "$(claims)" ""
  assert_eq "$1: records" "$(records "$2")" ""
}
agent() { cat >"$C/agent-$1"; } # <stage>: stdin is sourced by the runner in that stage, in the worktree
at() { export AT="$1" COUNT=A; rm -f "$C/n" "$C/seq"; cat >"$C/do"; } # <"before N"|"after N">: stdin runs there
calm() { unset AT COUNT; }
stop_group() { printf 'kill -%s -- -"$(cat "$CASE/pg-$MACHINE")"\n' "$1"; } # <KILL|TERM>
export -f _event _by label unlabel close_issue # the runner changes the issue too

# ---------------------------------------------------------------- the normal path

section() { # <machine> <stage> <marker> <run number>: the section of the ticket that run was given
  sed -n "/^<!-- sherpa:$3 -->\$/,/^<!-- \/sherpa:$3 -->\$/p" "$C/seen/$4" | sed '1d;$d'
}
given() { # <run number> <label> <earlier markers...>: the task, each earlier result and the answers
  local i=$1 l=$2 m stage
  shift 2
  assert_contains "$l: title" "$(cat "$C/seen/$i")" "# Title 1"
  assert_contains "$l: task" "$(cat "$C/seen/$i")" "The task of 1."
  for m in "$@"; do
    section - - "$m" "$i" >"$C/tmp/section"
    case $m in plan) stage=shape ;; implementation) stage=implement ;; *) stage=$m ;; esac
    cmp -s "$C/tmp/section" "$C/result-$stage" ||
      { echo "FAIL [$l]: the $m section is not the result, byte for byte"; fail=1; }
  done
}
# the stderr of a pass with the times, the seconds taken and the worktree taken out: a quiet pass
# says exactly its progress lines, and any other line stays and fails the comparison
said() { # <machine>
  sed -E -e 's/^[0-9]{2}:[0-9]{2}:[0-9]{2} p: /p: /' -e 's/(finished|failed) after [0-9hms]+/\1 after N/' \
    -e 's|^(p: [^ ]+: [a-z]+ running in )/.*|\1WT|' "$C/err-$1"
}
ran() { # <n> <stage> <how it ended>: all that a pass which ran that one issue says
  printf 'p: looking for queued tickets\n\np: sherpa-o-r-%s: picked up for %s\np: sherpa-o-r-%s: %s running in WT\np: sherpa-o-r-%s: %s %s\n\np: pass finished: 1 run, 0 failed' \
    "$1" "$2" "$1" "$2" "$1" "$2" "$3"
}
nothing_said=$'p: looking for queued tickets\np: nothing queued'
case_handoff() {
  issue 1 sherpa:frame
  pass A
  assert_exit "frame: exit" "$rc" 0
  assert_eq "frame: line" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 frame: gate"
  given 1 frame
  assert_eq "frame: quiet" "$(said A)" "$(ran 1 frame 'finished after N, waiting on you (approval)')"
  assert_eq "frame: labels" "$(labels 1)" "sherpa:frame sherpa:waiting "
  assert_eq "frame: no commit, no branch" "$(branch 1)" none
  nothing_held frame A
  assert_contains "frame: board" "$(board A)" "## Waiting on you"$'\n\n'"- [Title 1](frame/sherpa-o-r-1.md) — frame (approval)"
  assert_eq "frame: output kept" "$(cat "$C/A/config/inventory/p/sherpa-o-r-1.last-run.txt")" "$(cat "$C/result-frame")"
  pass B
  assert_eq "frame: waiting issue is not run again" "$(runs)" "A frame "

  comment 1 "answer for shape"; unlabel 1 sherpa:frame; label 1 sherpa:shape
  pass B
  assert_eq "shape: line" "$(cat "$C/out-B")" "TICKET p/sherpa-o-r-1 shape: gate"
  given 2 shape frame
  assert_not_contains "shape: no code yet" "$(cat "$C/seen/2")" "code:"
  assert_contains "shape: answers" "$(cat "$C/seen/2")" "answer for shape"
  assert_eq "shape: labels" "$(labels 1)" "sherpa:shape sherpa:waiting "
  assert_eq "shape: pushed" "$(branch 1)" "$(tip B 1)"
  nothing_held shape B

  comment 1 "answer for implement"; unlabel 1 sherpa:shape; label 1 sherpa:implement
  pass A
  given 3 implement frame plan
  assert_contains "implement: first answer" "$(cat "$C/seen/3")" "answer for shape"
  assert_contains "implement: second answer" "$(cat "$C/seen/3")" "answer for implement"
  assert_contains "implement: code" "$(cat "$C/seen/3")" "code: \"$(git -C "$C/B/code" rev-parse sherpa-o-r-1)\""
  assert_eq "implement: pushed" "$(branch 1)" "$(tip A 1)"
  assert_eq "implement: has the commit of shape" "$(git -C "$C/code.git" log --format=%s "$(branch 1)" | tr '\n' ' ')" \
    "implement shape seed "

  unlabel 1 sherpa:implement; label 1 sherpa:analyze
  pass B
  assert_eq "analyze: line" "$(cat "$C/out-B")" "TICKET p/sherpa-o-r-1 analyze: done"
  given 4 analyze frame plan implementation
  assert_eq "analyze: brought the code" "$(tip B 1)" "$(branch 1)"
  assert_eq "closed" "$(state 1)" CLOSED
  assert_eq "closed: labels" "$(labels 1)" ""
  assert_eq "results" "$(results 1)" "frame:1/1 plan:1/1 implementation:1/1 analysis:1/1 "
  assert_eq "runs" "$(runs)" "A frame B shape A implement B analyze "
  nothing_held closed B
  assert_not_contains "closed: board" "$(board B)" "sherpa-o-r-1"
  pass A
  assert_eq "closed: stays closed" "$(runs)" "A frame B shape A implement B analyze "
}

case_opencode() { # `agent: opencode` in place of the runner: only its last message is the posted result
  local conf=$C/A/config/inventory/p/settings.yaml
  sed -i.bak 's/^runner: .*/agent: opencode/' "$conf"
  mkdir "$C/bin"; cat >"$C/bin/opencode" <<'EOF'
#!/usr/bin/env bash
text() { jq -Rsc --arg m "$1" '{type: "text", part: {messageID: $m, text: .}}'; }  # <message>, the text on stdin
finish() { printf '{"type":"step_finish","part":{"messageID":"%s","reason":"stop"}}\n' "$1"; }  # <message>
echo "interim words" | text m1; finish m1
bash "$TOP/agent.sh" | text m2; finish m2
EOF
  chmod +x "$C/bin/opencode"; PATH=$C/bin:$PATH
  issue 1 sherpa:frame
  pass A
  assert_exit "exit" "$rc" 0
  assert_eq "line" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 frame: gate"
  given 1 frame
  assert_eq "labels" "$(labels 1)" "sherpa:frame sherpa:waiting "
  assert_contains "result posted" "$(posted 1)" "result of frame by A"
  assert_not_contains "only the last message" "$(posted 1)" "interim words"
  assert_not_contains "no events posted" "$(posted 1)" "messageID"
  nothing_held frame A
}

# ---------------------------------------------------------------- the writes of a run

long_result() { # an implement result of two comments
  agent implement <<'A'
awk 'BEGIN { for (i = 1; i <= 1200; i++) printf "line %d of a long result, to make two comments of it\n", i }' >>"$CASE/result-implement"
A
}
prepare() { # <gate|done>: a stale sherpa:waiting, so that removing it is a real write
  if [ "$1" = gate ]; then issue 1 sherpa:waiting sherpa:implement; long_result
  else issue 1 sherpa:waiting sherpa:analyze; fi
}
seq_is() { # <label> <expected writes>
  assert_eq "$1" "$(sed 's/[0-9a-f]\{40\}:/SHA:/; s|repos/o/r/issues/1|#|' "$C/seq" | tr '\n' ,)" "$2"
}
CLAIM='git push SHA:refs/sherpa/claims/1,' DROP='git push :refs/sherpa/claims/1,'
UNWAIT='gh DELETE #/labels/sherpa:waiting,' RUNNING='gh POST #/labels,'
BRANCH='git push refs/heads/sherpa-o-r-1:refs/heads/sherpa-o-r-1,' COMMENT='gh POST #/comments,'
PARK='gh POST #/labels,gh DELETE #/labels/sherpa:running,'
# the kill and interrupt points below count these writes
case_writes() {
  local l
  prepare gate
  at never </dev/null; pass A
  seq_is "gate writes" "$CLAIM$UNWAIT$RUNNING$BRANCH$COMMENT$COMMENT$PARK$DROP"
  assert_eq "every gh write is counted" "$(grep -c '^gh ' "$C/seq")" "$(nwrites)"
  calm
  : >"$gh/issues/1/labels"; : >"$gh/issues/1/timeline"; label 1 sherpa:waiting; label 1 sherpa:analyze
  at never </dev/null; pass A
  l='gh DELETE #/labels/sherpa:'
  seq_is "done writes" "$CLAIM$UNWAIT$RUNNING${COMMENT}gh PATCH #,${l}frame,${l}shape,${l}implement,${l}analyze,${l}waiting,${l}running,$DROP"
}

# ---------------------------------------------------------------- a kill or a signal around a write

# <gate|done> <writes made before the stop>: what must be on the issue once a later pass is through
outcome() {
  local kind=$1 made=$2 posted_at=6 stage=implement results='implementation:1/2 implementation:2/2 '
  [ "$kind" = gate ] || { posted_at=4 stage=analyze results='analysis:1/1 '; }
  if [ "$made" -gt 0 ] && [ "$made" -lt "$posted_at" ]; then
    results='last-run:1/1 '
    [ "$kind" != gate ] || [ "$made" != 5 ] || results='implementation:1/2 last-run:1/1 '
    assert_contains "$kind $made: notice" "$(posted 1)" \
      "could not finish the $stage stage: the loop stopped during this run; the full log"
    assert_eq "$kind $made: state" "$(state 1)" OPEN
    assert_eq "$kind $made: labels" "$(labels 1)" "sherpa:$stage sherpa:waiting "
  elif [ "$kind" = gate ]; then
    assert_eq "$kind $made: labels" "$(labels 1)" "sherpa:implement sherpa:waiting "
  else
    assert_eq "$kind $made: state" "$(state 1)" CLOSED
    assert_eq "$kind $made: labels" "$(labels 1)" ""
  fi
  assert_eq "$kind $made: results" "$(results 1)" "$results"
  # commits reach origin whenever there are any; nothing runs twice
  [ "$kind" != gate ] || assert_eq "$kind $made: branch" "$(branch 1)" "$(tip A 1)"
  case $made in
    1 | 2) assert_eq "$kind $made: runs" "$(runs)" "" ;;
    *) assert_eq "$kind $made: runs" "$(runs)" "A $stage " ;;
  esac
}
settled() { # <label>: nothing is held, and one more pass does nothing
  local writes ran
  nothing_held "$1" A
  writes=$(cat "$FAKE_GH_DIR/writes.log") ran=$(runs)
  pass A
  assert_exit "$1: idle pass" "$rc" 0
  assert_eq "$1: idle writes" "$(cat "$FAKE_GH_DIR/writes.log")" "$writes"
  assert_eq "$1: idle runs" "$(runs)" "$ran"
}
made() { [ "$1" = before ] && echo $(($2 - 1)) || echo "$2"; } # <before|after> <N>

case_kill() { # <gate|done> <before|after> <N>: the machine stops there
  prepare "$1"
  at "$2 $3" < <(stop_group KILL)
  pass A
  assert_exit "killed" "$rc" 137
  gone "$(group_of A)"; calm
  pass A
  assert_exit "next pass" "$rc" 0
  outcome "$1" "$(made "$2" "$3")"
  settled "after the kill"
}
case_term() { # <before|after> <N>: the loop is told to stop there, in a gate run
  local m
  prepare gate
  at "$1 $2" < <(stop_group TERM)
  pass A
  assert_exit "stopped" "$rc" 143
  gone "$(group_of A)"; calm
  m=$(made "$1" "$2")
  if [ "$1 $2" = "before 1" ]; then
    assert_eq "no claim" "$(claims)" ""
  elif [ "$m" -lt 3 ] || [ "$1 $2" = "after 3" ]; then
    # finish had not started: the claim is given back and the issue stays queued
    nothing_held "interrupted" A
    assert_eq "no result" "$(results 1)" ""
    assert_not_contains "not running" "$(labels 1)" sherpa:running
    # before the claim is checked against GitHub again, the issue is not written at all
    [ "$m" -gt 1 ] || assert_eq "no issue write" "$(cat "$FAKE_GH_DIR/writes.log")" ""
    m=0
  else
    # finish had started: the claim stays for the next pass
    assert_eq "record kept" "$(records A)" "sherpa-o-r-1 "
    [ "$1 $2" = "after 9" ] || assert_eq "claim kept" "$(claims)" "1 "
  fi
  pass A
  assert_exit "next pass" "$rc" 0
  outcome gate "$m"
  settled "after the signal"
}
case_rekill() { # <first stop> <before|after> <N>: the machine stops again, while recovering
  prepare gate
  at "before $1" < <(stop_group KILL)
  pass A; gone "$(group_of A)"
  at "$2 $3" < <(stop_group KILL)
  pass A
  assert_exit "killed in recovery" "$rc" 137
  gone "$(group_of A)"; calm
  pass A
  assert_exit "next pass" "$rc" 0
  outcome gate $(($1 - 1))
  settled "after two kills"
}
case_recovery-writes() {
  prepare gate
  at "before 4" < <(stop_group KILL)
  pass A; gone "$(group_of A)"
  at never </dev/null; pass A
  seq_is "recovery writes" "$BRANCH$UNWAIT$COMMENT$PARK$DROP"
}

# ---------------------------------------------------------------- two machines at once

case_together() {
  local a b
  issue 1 sherpa:frame
  bash "$TOP/pass.sh" A & a=$!
  bash "$TOP/pass.sh" B & b=$!
  wait "$a" || { echo "FAIL [together]: A failed"; fail=1; }
  wait "$b" || { echo "FAIL [together]: B failed"; fail=1; }
  assert_eq "one run" "$(wc -l <"$C/runs" | tr -d ' ')" 1
  assert_eq "one result" "$(results 1)" "frame:1/1 "
  assert_eq "claims" "$(claims)" ""
  assert_eq "records" "$(records A)$(records B)" ""
}
case_taken() { # another machine takes the claim between this one's list and claim
  issue 1 sherpa:frame
  at "before 1" <<'A'
MACHINE=other bash -c 'source "$1"; github_issues_claim_take "$2" 1 frame "$CASE/other"' _ "$HERE/claim.sh" https://github.invalid/o/r
A
  pass A
  assert_exit "exit" "$rc" 0
  assert_eq "skipped without a line" "$(cat "$C/out-A")" ""
  assert_eq "no run" "$(runs)" ""
  assert_eq "no issue write" "$(cat "$FAKE_GH_DIR/writes.log")" ""
  assert_eq "no record" "$(records A)" ""
  assert_eq "the other claim stays" "$(claims)" "1 "
}
case_finished-between() { # B runs the whole stage between A's list and A's claim
  issue 1 sherpa:frame
  at "before 1" <<'A'
bash "$TOP/pass.sh" B
A
  pass A
  assert_exit "exit" "$rc" 0
  assert_eq "skipped without a line" "$(cat "$C/out-A")" ""
  assert_eq "run once" "$(runs)" "B frame "
  assert_eq "one result" "$(results 1)" "frame:1/1 "
  assert_eq "only B wrote" "$(nwrites)" 5
  nothing_held "given back" A
  assert_contains "A's board" "$(board A)" "## Waiting on you"$'\n\n'"- [Title 1]"
}
case_held() { # B looks while A runs
  issue 1 sherpa:frame
  agent frame <<'A'
bash "$TOP/pass.sh" B
cp "$CASE/B/config/inventory/p/board.md" "$CASE/board-B"
A
  pass A
  assert_eq "one run" "$(runs)" "A frame "
  assert_eq "B's pass" "$(cat "$C/out-B")" ""
  assert_contains "B's board" "$(cat "$C/board-B")" "## Agent running"$'\n\n'"- [Title 1]"
  assert_eq "one result" "$(results 1)" "frame:1/1 "
}

# ---------------------------------------------------------------- the issue or the claim changes during a run

kept() { # <label> <file under the project folder>: the output stayed on this machine
  assert_contains "$1: output kept" "$(cat "$C/A/config/inventory/p/$2" 2>&1)" "result of implement by A"
}
failed_line() { assert_eq "$1: line" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 implement: failed"; assert_exit "$1: exit" "$rc" 1; }
unsettled() { # <label> <reason>: the last pass of A went on, and named the run it could not settle
  assert_exit "$1: the pass goes on" "$rc" 0
  assert_contains "$1: named" "$(cat "$C/err-A")" "github-issues: the run of sherpa-o-r-1 is not settled yet: $2"
}
alive_line() { # <label> <group>: the last pass of A said why the claim stays
  assert_contains "$1: says so" "$(cat "$C/err-A")" \
    "github-issues: the run of sherpa-o-r-1 may still have processes in group $2, so its claim stays"
}
case_closed() {
  issue 1 sherpa:implement
  agent implement <<'A'
close_issue 1
A
  pass A
  failed_line closed
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "running removed" "$(labels 1)" "sherpa:implement "
  nothing_held closed A
  kept closed sherpa-o-r-1.lost-output.txt
}
case_opted-out() {
  issue 1 sherpa:implement
  agent implement <<'A'
unlabel 1 sherpa:implement
A
  pass A
  failed_line "opted out"
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "running removed" "$(labels 1)" ""
  nothing_held "opted out" A
  kept "opted out" sherpa-o-r-1.lost-output.txt
}
case_closed-unwritable() { # ... and sherpa:running cannot be removed
  issue 1 sherpa:implement
  agent implement <<'A'
close_issue 1
echo 'DELETE repos/o/r/issues/1/labels/sherpa:running' >"$FAKE_GH_DIR/fail"
A
  pass A
  failed_line unwritable
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  pass A
  unsettled closed "sherpa:running cannot be removed"
  assert_eq "still kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  rm "$FAKE_GH_DIR/fail"
  pass A
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "running removed" "$(labels 1)" "sherpa:implement "
  settled "closed, later"
}
case_closed-drop-fails() { # ... and the claim cannot be dropped
  issue 1 sherpa:implement
  agent implement <<'A'
close_issue 1
A
  at "before 6" <<'A'
exit 1
A
  pass A; calm
  failed_line "drop fails"
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  pass A
  settled "dropped later"
}
case_released() {
  issue 1 sherpa:implement
  agent implement <<'A'
git -C "$CASE/issues.git" update-ref -d refs/sherpa/claims/1
A
  pass A
  failed_line released
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "labels left" "$(labels 1)" "sherpa:implement sherpa:running "
  assert_eq "nothing pushed" "$(branch 1)" none
  assert_eq "record gone" "$(records A)" ""
  assert_contains "board shows the issue as it is" "$(board A)" "## Queued for agent"$'\n\n'"- [Title 1]"
  kept released implement/sherpa-o-r-1.lost-output.txt
}
case_released-during-push() { # the claim is released while the branch is being pushed
  issue 1 sherpa:implement
  at "after 4" <<'A'
git -C "$CASE/issues.git" update-ref -d refs/sherpa/claims/1
A
  pass A; calm
  failed_line "released in push"
  assert_eq "pushed by then" "$(branch 1)" "$(tip A 1)"
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "no label change" "$(nwrites)$(labels 1)" "2sherpa:implement sherpa:running "
  assert_eq "record gone" "$(records A)" ""
  kept "released in push" implement/sherpa-o-r-1.lost-output.txt
}
case_claim-unreadable() {
  issue 1 sherpa:implement
  agent implement <<'A'
mv "$CASE/issues.git" "$CASE/issues.away"
A
  pass A
  failed_line unreadable
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "nothing pushed" "$(branch 1)" none
  assert_eq "record kept" "$(records A)" "sherpa-o-r-1 "
  kept unreadable implement/sherpa-o-r-1.lost-output.txt
  pass A
  assert_exit "still unreadable" "$rc" 1
  assert_eq "still nothing posted" "$(results 1)" ""
  assert_eq "record still kept" "$(records A)" "sherpa-o-r-1 "
  mv "$C/issues.away" "$C/issues.git"
  pass A
  assert_eq "notice" "$(results 1)" "last-run:1/1 "
  assert_eq "pushed by recovery" "$(branch 1)" "$(tip A 1)"
  settled "claim read again"
}
case_issue-unreadable() {
  issue 1 sherpa:implement
  agent implement <<'A'
echo 'POST graphql' >"$FAKE_GH_DIR/fail"
A
  pass A
  failed_line unreadable
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  kept unreadable sherpa-o-r-1.lost-output.txt
  pass A
  unsettled "still unreadable" "the result on the issue cannot be read or finished"
  assert_eq "still kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  rm "$FAKE_GH_DIR/fail"
  pass A
  assert_eq "notice" "$(results 1)" "last-run:1/1 "
  settled "issue read again"
}

# ---------------------------------------------------------------- a write GitHub refuses

case_post-fails() {
  issue 1 sherpa:implement
  agent implement <<'A'
echo 'POST repos/o/r/issues/1/comments' >"$FAKE_GH_DIR/fail"
A
  pass A
  failed_line "post fails"
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  kept "post fails" implement/sherpa-o-r-1.lost-output.txt
  pass A
  unsettled "notice fails too" "the notice cannot be posted"
  assert_eq "not run again" "$(runs)" "A implement "
  assert_eq "still kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  assert_contains "board while unsettled" "$(board A)" "## Agent running"$'\n\n'"- [Title 1]"
  rm "$FAKE_GH_DIR/fail"
  pass A
  assert_eq "notice" "$(results 1)" "last-run:1/1 "
  settled "posted later"
}
case_park-fails() { # the result is on the issue: it is never covered by a notice
  issue 1 sherpa:implement
  agent implement <<'A'
echo 'POST repos/o/r/issues/1/labels' >"$FAKE_GH_DIR/fail"
A
  pass A
  failed_line "park fails"
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  pass A
  unsettled "park fails again" "the result on the issue cannot be read or finished"
  assert_eq "no notice" "$(results 1)" "implementation:1/1 "
  rm "$FAKE_GH_DIR/fail"
  pass A
  assert_eq "still no notice" "$(results 1)" "implementation:1/1 "
  assert_eq "parked" "$(labels 1)" "sherpa:implement sherpa:waiting "
  settled "parked later"
}
case_drop-fails() {
  issue 1 sherpa:frame
  ln -s "$C/nowhere/x" "$C/A/config/inventory/p/sherpa-o-r-1.last-run.txt" # the copy of the output fails
  at "before 7" <<'A'
exit 1
A
  pass A; calm
  assert_exit "the result is posted" "$rc" 0
  assert_eq "line" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 frame: gate"
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  pass A
  assert_eq "no notice" "$(results 1)" "frame:1/1 "
  settled "dropped later"
}
case_unreadable-after-drop() {
  issue 1 sherpa:frame
  at "after 7" <<'A'
echo 'POST graphql' >"$FAKE_GH_DIR/fail"
A
  pass A; calm
  assert_exit "the result is posted" "$rc" 0
  assert_eq "line" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 frame: gate"
  nothing_held dropped A
}
case_unwait-fails-once() {
  issue 1 sherpa:waiting sherpa:frame
  at "before 2" <<'A'
echo 'gh: Server Error (HTTP 502)' >&2; exit 1
A
  pass A; calm
  assert_exit "exit" "$rc" 1
  assert_eq "line" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 frame: failed"
  assert_eq "no runner" "$(runs)" ""
  assert_contains "reason" "$(posted 1)" "frame stage: the sherpa:waiting label could not be removed; the full"
  assert_eq "parked" "$(labels 1)" "sherpa:frame sherpa:waiting "
  settled "failed run"
}
case_unwait-keeps-failing() { # two issues: the second one is not touched by the first one's failure
  issue 1 sherpa:waiting sherpa:frame
  issue 2 sherpa:frame
  echo 'DELETE repos/o/r/issues/1/labels/sherpa:waiting' >"$FAKE_GH_DIR/fail"
  pass A
  assert_exit "exit" "$rc" 1
  assert_eq "only the second ran" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 frame: failed"$'\n'"TICKET p/sherpa-o-r-2 frame: gate"
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  pass A
  unsettled "recovery cannot write" "the notice cannot be posted"
  assert_eq "still nothing posted" "$(results 1)" ""
  assert_eq "still kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  rm "$FAKE_GH_DIR/fail"
  pass A
  assert_eq "notice" "$(results 1)" "last-run:1/1 "
  assert_eq "parked" "$(labels 1)" "sherpa:frame sherpa:waiting "
  settled "removed later"
}

# ---------------------------------------------------------------- output and code that must not be passed on

safe() { # <label>: no git output, path or address in what was posted
  local w
  for w in "$CASE" 'fatal:' 'remote:' 'error:' '! [' 'https:'; do assert_not_contains "$1: safe" "$(posted 1)" "$w"; done
}
refuse_pushes() { printf '#!/bin/sh\nexit 1\n' >"$C/code.git/hooks/pre-receive"; chmod +x "$C/code.git/hooks/pre-receive"; }
case_cut() {
  issue 1 sherpa:frame
  agent frame <<'A'
awk 'BEGIN { for (i = 1; i <= 100; i++) print "line " i " of too much" }' >>"$CASE/result-frame"
A
  export SHERPA_MAX_OUTPUT=300
  pass A
  unset SHERPA_MAX_OUTPUT
  assert_exit "exit" "$rc" 1
  assert_contains "reason" "$(posted 1)" "frame stage: the output was too long and was cut; the full"
  assert_not_contains "the cut text is not posted" "$(posted 1)" "of too much"
  assert_contains "kept here" "$(cat "$C/A/config/inventory/p/sherpa-o-r-1.last-run.txt")" "[truncated: output was over 300 bytes]"
  unlabel 1 sherpa:frame; label 1 sherpa:shape
  pass B
  assert_not_contains "no frame section" "$(cat "$C/seen/2")" "sherpa:frame -->"
}
case_cut-crash() { # a run that failed for another reason keeps that reason
  issue 1 sherpa:frame
  agent frame <<'A'
echo "STATUS: GATE protocol=1"
awk 'BEGIN { for (i = 1; i <= 100; i++) print "line " i " of too much" }'
exit 1
A
  export SHERPA_MAX_OUTPUT=300
  pass A
  assert_contains "reason" "$(posted 1)" "frame stage: runner exited with code 1; the full"
}
case_push-refused() {
  issue 1 sherpa:implement
  refuse_pushes
  pass A
  failed_line refused
  assert_contains "reason" "$(posted 1)" "implement stage: origin refused the push"
  assert_contains "reason ends" "$(posted 1)" "then run the stage again; the full log"
  safe refused
  assert_eq "a failure" "$(results 1)" "last-run:1/1 "
  assert_contains "no code recorded" "$(posted 1)" "action=fix code=-"
  assert_eq "parked" "$(labels 1)" "sherpa:implement sherpa:waiting "
  nothing_held refused A
}
case_push-refused-crash() { # both reasons
  issue 1 sherpa:implement
  refuse_pushes
  agent implement <<'A'
exit 1
A
  pass A
  assert_contains "reason" "$(posted 1)" "implement stage: runner exited with code 1. origin refused the push"
  safe "refused and crashed"
}
case_push-refused-unreadable() { # the agent's own line is left out, the push reason is not
  issue 1 sherpa:implement
  refuse_pushes
  agent implement <<'A'
echo "STATUS: see /etc/hosts"
exit 0
A
  pass A
  assert_contains "reason" "$(posted 1)" "implement stage: unreadable STATUS line. origin refused the push"
  assert_not_contains "not the line" "$(posted 1)" /etc/hosts
}
case_branch-recreated() {
  issue 1 sherpa:implement
  git -C "$TOP/seed" commit-tree -p main -m newer "main^{tree}" >"$C/tmp/newer"
  git -C "$TOP/seed" push -q "$C/code.git" "$(cat "$C/tmp/newer"):refs/heads/newer"
  agent implement <<'A'
git fetch -q origin && git checkout -qB sherpa-o-r-1 origin/newer
A
  pass A
  failed_line recreated
  assert_contains "reason" "$(posted 1)" "implement stage: The run's commits did not reach the ticket's branch on origin"
  safe recreated
  assert_eq "no branch" "$(branch 1)" none
}
case_branch-gone() { # the worktree hook fails: no runner, and nothing is pushed
  issue 1 sherpa:shape
  pass A
  git -C "$C/code.git" update-ref -d refs/heads/sherpa-o-r-1
  unlabel 1 sherpa:shape; label 1 sherpa:implement
  pass A
  failed_line "branch gone"
  assert_eq "no second run" "$(runs)" "A shape "
  assert_contains "reason" "$(posted 1)" "implement stage: origin has no branch for this ticket"
  safe "branch gone"
  assert_eq "nothing pushed" "$(branch 1)" none
  nothing_held "branch gone" A
}

# ---------------------------------------------------------------- what the loop must leave alone

case_not-opted-in() {
  issue 2
  issue 3
  label 3 sherpa:frame mallory; label 3 sherpa:waiting mallory; label 3 sherpa:running mallory
  issue 4
  label 4 sherpa:shape mallory
  pass A
  assert_exit "exit" "$rc" 0
  assert_eq "no run" "$(runs)" ""
  assert_eq "no write" "$(cat "$FAKE_GH_DIR/writes.log")" ""
  assert_eq "no claim" "$(claims)$(records A)" ""
}
case_foreign-tickets() { # own tickets, and copies and records of the repository named before
  local d=$C/A/config/inventory/p old
  issue 1 sherpa:frame
  printf '# an own ticket\n' >"$d/frame/1.md"
  printf '# an old copy\n' >"$d/frame/sherpa-x-y-1.md"
  mkdir -p "$d/claims"
  old="$(printf '%040d' 1) 999999 frame"
  echo "$old" >"$d/claims/sherpa-x-y-1"
  pass A
  assert_exit "exit" "$rc" 0
  assert_eq "only the issue ran" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 frame: gate"
  assert_contains "with its own text" "$(cat "$C/seen/1")" "The task of 1."
  assert_eq "the old record stays" "$(cat "$d/claims/sherpa-x-y-1")" "$old"
}
case_refresh-fails() {
  issue 1 sherpa:frame
  pass A
  assert_contains "on the board" "$(board A)" sherpa-o-r-1
  echo 'GET repos/o/r/issues' >"$FAKE_GH_DIR/fail"
  pass A
  assert_exit "exit" "$rc" 1
  assert_not_contains "no old board" "$(board A)" sherpa-o-r-1
  assert_eq "no run" "$(runs)" "A frame "
}

# ---------------------------------------------------------------- an interrupt while the runner works

case_interrupt() {
  issue 1 sherpa:implement
  agent implement <<'A'
[ -e "$CASE/once" ] || { : >"$CASE/once"; kill -TERM -- -"$(cat "$CASE/pg-$MACHINE")"; }
A
  pass A
  assert_exit "stopped" "$rc" 143
  nothing_held interrupted A
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "not running" "$(labels 1)" "sherpa:implement "
  assert_eq "commit pushed" "$(branch 1)" "$(tip A 1)"
  pass A
  assert_eq "still queued" "$(runs)" "A implement A implement "
  assert_eq "result" "$(results 1)" "implementation:1/1 "
}
case_interrupt-second() { # the first ticket of the pass finished; the second one is interrupted
  issue 1 sherpa:frame
  issue 2 sherpa:frame
  agent frame <<'A'
! grep -q '^# Title 2' "$TICKET_FILE" || kill -TERM -- -"$(cat "$CASE/pg-$MACHINE")"
A
  pass A
  assert_exit "stopped" "$rc" 143
  nothing_held interrupted A
  assert_eq "not running" "$(labels 2)" "sherpa:frame "
}
case_interrupt-released() {
  issue 1 sherpa:implement
  agent implement <<'A'
git -C "$CASE/issues.git" update-ref -d refs/sherpa/claims/1
kill -TERM -- -"$(cat "$CASE/pg-$MACHINE")"
A
  pass A
  assert_exit "stopped" "$rc" 143
  assert_eq "labels left" "$(labels 1)" "sherpa:implement sherpa:running "
  assert_eq "nothing pushed" "$(branch 1)" none
}
case_interrupt-released-during-push() { # the claim is released while the interrupt pushes
  issue 1 sherpa:implement
  agent implement <<'A'
kill -TERM -- -"$(cat "$CASE/pg-$MACHINE")"
A
  at "after 4" <<'A'
git -C "$CASE/issues.git" update-ref -d refs/sherpa/claims/1
A
  pass A; calm
  assert_exit "stopped" "$rc" 143
  assert_eq "pushed by then" "$(branch 1)" "$(tip A 1)"
  assert_eq "labels left" "$(labels 1)" "sherpa:implement sherpa:running "
  assert_eq "record gone" "$(records A)" ""
}
case_interrupt-slow-helper() { # a helper that needs a moment to end does not keep the claim
  issue 1 sherpa:implement
  agent implement <<'A'
(trap '' TERM; sleep 1) >/dev/null 2>&1 &
kill -TERM -- -"$(cat "$CASE/pg-$MACHINE")"
A
  pass A
  assert_exit "stopped" "$rc" 143
  nothing_held "helper ended" A
}
straggler_stays() { # <label> <group>: while it lives, its claim stays
  local writes
  assert_eq "$1: claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  writes=$(cat "$FAKE_GH_DIR/writes.log")
  pass A
  assert_exit "$1: pass beside it" "$rc" 0
  alive_line "$1: recovery" "$2"
  assert_eq "$1: claim still kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  assert_eq "$1: no write" "$(cat "$FAKE_GH_DIR/writes.log")" "$writes"
  assert_eq "$1: no second run" "$(runs)" "A implement "
  assert_contains "$1: board" "$(board A)" "## Agent running"$'\n\n'"- [Title 1]"
  : >"$C/release"
  gone "$2"
  pass A
  assert_eq "$1: notice once it is gone" "$(results 1)" "last-run:1/1 "
  settled "$1"
}
case_interrupt-straggler() { # a helper that ignores the signal outlives the interrupted loop
  issue 1 sherpa:implement
  agent implement <<'A'
(trap '' TERM; until [ -e "$CASE/release" ] || [ ! -d "$CASE" ]; do sleep 0.05; done) >/dev/null 2>&1 &
kill -TERM -- -"$(cat "$CASE/pg-$MACHINE")"
A
  pass A
  assert_exit "stopped" "$rc" 143
  alive_line interrupt "$(group_of A)"
  straggler_stays straggler "$(group_of A)"
}
case_agent-outlives-loop() { # the loop is killed, the agent goes on
  issue 1 sherpa:implement
  agent implement <<'A'
kill -KILL "$(cat "$CASE/pg-$MACHINE")"
until [ -e "$CASE/release" ] || [ ! -d "$CASE" ]; do sleep 0.05; done
exit 0
A
  pass A
  assert_exit "killed" "$rc" 137
  straggler_stays outlives "$(group_of A)"
}

# ---------------------------------------------------------------- recovery, when more than the claim matters

crashed() { # a gate run killed with its commit made and not pushed
  prepare gate
  at "before 4" < <(stop_group KILL)
  pass A; gone "$(group_of A)"; calm
}
dropped_quietly() { # <label>: given up without a notice
  assert_not_contains "$1: no notice" "$(posted 1)" "sherpa:result"
  nothing_held "$1" A
}
case_shared-group() { # a wrapper runs the next pass in the group the dead run had
  crashed
  cat >"$C/wrapper" <<'A'
read -r sha pgid stage <"$1"
printf '%s %s %s\n' "$sha" "$$" "$stage" >"$1"
bash "$RUN" p
exit $?
A
  set -m
  MACHINE=A SHERPA_CONFIG_DIR=$C/A/config bash "$C/wrapper" "$C/A/config/inventory/p/claims/sherpa-o-r-1" >"$C/out-wrapper" 2>&1 &
  wait $! || { echo "FAIL [shared group]: the pass failed"; fail=1; }
  set +m
  outcome gate 3
  nothing_held "shared group" A
}
case_no-process-list() { # when ps cannot tell, the claim stays
  crashed
  mkdir "$C/bin"
  printf '#!/bin/sh\n[ "$1" != -A ] || exit 1\nexec "%s" "$@"\n' "$(command -v ps)" >"$C/bin/ps"
  chmod +x "$C/bin/ps"
  PATH="$C/bin:$PATH" pass A
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  assert_eq "nothing posted" "$(results 1)" ""
}
case_self-parent() { # a ps that lists a process as its own parent, as pid 0 can be, ends both walks
  local p i pgid
  crashed
  read -r _ pgid _ <"$C/A/config/inventory/p/claims/sherpa-o-r-1"
  mkdir "$C/bin"
  # pid 0 as its own parent, and one process of the dead run's group under it
  printf '#!/bin/sh\n"%s" "$@" || exit\n[ "$1" != -A ] || printf "0 0 0\\n999999999 0 %s\\n"\n' \
    "$(command -v ps)" "$pgid" >"$C/bin/ps"
  chmod +x "$C/bin/ps"
  PATH="$C/bin:$PATH" bash "$TOP/pass.sh" A & p=$!
  for ((i = 0; i < 300; i++)); do kill -0 "$p" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$p" 2>/dev/null; then
    echo "FAIL [self-parent]: the walk does not end"; fail=1; kill -KILL -- -"$(group_of A)"
  fi
  rc=0; wait "$p" || rc=$?
  assert_exit "exit" "$rc" 0
  alive_line "self-parent" "$pgid"
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  pass A
  assert_eq "notice" "$(results 1)" "last-run:1/1 "
  nothing_held "plain ps" A
}
case_crash-released-during-push() { # another machine takes the claim while recovery pushes
  local writes
  crashed
  writes=$(cat "$FAKE_GH_DIR/writes.log")
  at "after 1" <<'A'
other=$(git -C "$CASE/issues.git" commit-tree "$(git -C "$CASE/issues.git" mktree </dev/null)" -m other)
git -C "$CASE/issues.git" update-ref refs/sherpa/claims/1 "$other"
A
  pass A; calm
  assert_exit "exit" "$rc" 0
  assert_eq "pushed by then" "$(branch 1)" "$(tip A 1)"
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "no label change" "$(cat "$FAKE_GH_DIR/writes.log")" "$writes"
  assert_eq "record gone" "$(records A)" ""
  assert_not_contains "nothing left to settle" "$(cat "$C/err-A")" "not settled"
  assert_eq "the other claim stays" "$(claims)" "1 "
  assert_eq "not run beside it" "$(runs)" "A implement "
}
case_crash-unreadable-during-push() { # the claims cannot be read after recovery pushed
  local writes
  crashed
  writes=$(cat "$FAKE_GH_DIR/writes.log")
  at "after 1" <<'A'
mv "$CASE/issues.git" "$CASE/issues.away"
A
  pass A; calm
  assert_exit "the issues cannot be read" "$rc" 1
  assert_contains "named" "$(cat "$C/err-A")" "the run of sherpa-o-r-1 is not settled yet: its claim cannot be read"
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "no label change" "$(cat "$FAKE_GH_DIR/writes.log")" "$writes"
  assert_eq "record kept" "$(records A)" "sherpa-o-r-1 "
  mv "$C/issues.away" "$C/issues.git"
  pass A
  assert_eq "notice" "$(results 1)" "last-run:1/1 "
  nothing_held "read again" A
}
case_crash-claim-unlisted() { # the claim cannot be read once: nothing is written on a guess
  crashed
  : >"$C/unlisted"
  pass A
  unsettled unlisted "its claim cannot be read"
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "nothing pushed" "$(branch 1)" none
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  assert_eq "not run again" "$(runs)" "A implement "
  pass A
  assert_eq "notice" "$(results 1)" "last-run:1/1 "
  nothing_held "read again" A
}
case_crash-closed() {
  crashed; close_issue 1
  echo 'DELETE repos/o/r/issues/1/labels/sherpa:running' >"$FAKE_GH_DIR/fail"
  pass A
  unsettled closed "sherpa:running cannot be removed"
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  rm "$FAKE_GH_DIR/fail"
  pass A
  assert_eq "running removed" "$(labels 1)" "sherpa:implement "
  assert_eq "a closed issue gets no push" "$(branch 1)" none
  dropped_quietly closed
}
case_crash-opted-out() {
  crashed; unlabel 1 sherpa:implement
  pass A
  assert_eq "running removed" "$(labels 1)" ""
  assert_eq "an opted-out issue gets no push" "$(branch 1)" none
  dropped_quietly "opted out"
}
case_crash-paused() {
  local commit
  crashed; label 1 sherpa:waiting
  commit=$(tip A 1)
  pass A
  assert_eq "running removed" "$(labels 1)" "sherpa:implement sherpa:waiting "
  assert_eq "no second run" "$(runs)" "A implement "
  assert_eq "origin has the commit" "$(branch 1)" "$commit"
  dropped_quietly paused
}
case_crash-paused-push-refused() { # the code is not lost without a word: the claim stays until it is out
  local commit
  crashed; label 1 sherpa:waiting; refuse_pushes
  commit=$(tip A 1)
  pass A
  unsettled "push refused" "origin refused the push of the ticket's branch"
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  assert_eq "labels left" "$(labels 1)" "sherpa:implement sherpa:running sherpa:waiting "
  rm "$C/code.git/hooks/pre-receive"
  pass A
  assert_eq "origin has the commit" "$(branch 1)" "$commit"
  assert_eq "running removed" "$(labels 1)" "sherpa:implement sherpa:waiting "
  dropped_quietly "pushed later"
}
case_crash-moved() { # the maintainer moved the issue on: the new stage runs in the same pass
  local commit
  crashed; unlabel 1 sherpa:implement; label 1 sherpa:analyze
  commit=$(tip A 1)
  pass A
  assert_eq "origin has the commit" "$(branch 1)" "$commit"
  assert_eq "no notice, next stage" "$(results 1)" "analysis:1/1 "
  nothing_held moved A
}
case_crash-released() { # released by hand before this machine came back
  crashed
  git -C "$C/issues.git" update-ref -d refs/sherpa/claims/1
  pass A
  assert_not_contains "nothing left to settle" "$(cat "$C/err-A")" "not settled"
  assert_eq "no notice, the stage runs again" "$(results 1)" "implementation:1/2 implementation:2/2 "
  assert_eq "runs" "$(runs)" "A implement A implement "
  nothing_held released A
}
case_crash-half-posted-failure() { # the notice must not mix with the parts of the run's own failure
  issue 1 sherpa:waiting sherpa:implement
  long_result
  agent implement <<'A'
echo "STATUS: FAILED protocol=1"
awk 'BEGIN { for (i = 1; i <= 1200; i++) printf "line %d of a long failure, to make two comments of it\n", i }'
exit 0
A
  at "before 6" < <(stop_group KILL)
  pass A; gone "$(group_of A)"; calm
  pass A
  assert_eq "results" "$(results 1)" "last-run:1/2 last-run:1/1 "
  assert_contains "the notice is read" "$(cat "$C/A/config/inventory/p/implement/sherpa-o-r-1.md")" \
    "the loop stopped during this run"
  settled "half-posted failure"
}
case_crash-half-posted-moved() { # part 1 of 2 is on the issue and the stage moved on: unreadable, so kept
  prepare gate
  at "before 6" < <(stop_group KILL)
  pass A; gone "$(group_of A)"; calm
  unlabel 1 sherpa:implement; label 1 sherpa:analyze
  issue 2 sherpa:frame # the unsettled issue does not hold up the others
  pass A
  unsettled "cannot read" "the issue cannot be read"
  assert_eq "the other issue ran" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-2 frame: gate"
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  unlabel 1 sherpa:analyze; label 1 sherpa:implement
  pass A
  assert_eq "notice" "$(results 1)" "implementation:1/2 last-run:1/1 "
  nothing_held "moved back" A
}
case_crash-no-checkout() {
  crashed
  sed "s|path: $C/A/code|path: $C/gone|" "$C/A/config/inventory/p/settings.yaml" >"$C/tmp/s"
  cp "$C/tmp/s" "$C/A/config/inventory/p/settings.yaml"
  pass A
  assert_contains "reason" "$(posted 1)" "the loop stopped during this run. The code checkout could not be found, so nothing was pushed; the full"
  nothing_held "no checkout" A
}
case_crash-push-refused() {
  crashed; refuse_pushes
  pass A
  assert_contains "reason" "$(posted 1)" "the loop stopped during this run. origin refused the push"
  safe "refused in recovery"
  nothing_held "refused in recovery" A
}

# ---------------------------------------------------------------- a GitHub project board

export board_url=https://github.invalid/users/alice/projects/4
on_project() { # turns the case's world to a project board with both of GitHub's workflows on
  local m conf
  github_project=$FAKE_GH_DIR/projects/users/alice/4
  mkdir -p "$github_project"
  printf '%s\n' Backlog Frame Shape Implement Analyze Done >"$github_project/columns"
  : >"$github_project/items"; : >"$github_project/item_closed"; : >"$github_project/auto_close"
  for m in A B; do
    conf=$C/$m/config/inventory/p/settings.yaml
    { printf 'backend:\n  type: github-projects\n  project: %s\n' "$board_url"; sed '1,2d' "$conf"; } >"$conf.new"
    mv "$conf.new" "$conf"
  done
}
drag() { gh fake move o/r "$1" "$board_url" "$2" "${3:-alice}" "${4:-User}"; } # <n> <column> [<login> [<type>]]
export -f drag
card() { issue "$1"; drag "$1" "$2"; } # <n> <column>: an issue whose card a writer moved there
card_column() { sed -n 's/.*"fieldValueByName":{"name":"\([^"]*\)".*/\1/p' "$gh/issues/$1/cards"; }
# the loop writes in the repository only: a Status write is a GraphQL mutation or `gh project`
outside_writes() { grep -E '^(POST|PUT|PATCH|DELETE|PROJECT) ' "$FAKE_GH_DIR/writes.log" | grep -vE '^[A-Z]+ repos/' || true; }
idle() { # <label> <machine>: one more pass runs and writes nothing
  local writes ran
  writes=$(cat "$FAKE_GH_DIR/writes.log") ran=$(runs)
  pass "$2"
  assert_exit "$1: idle pass" "$rc" 0
  assert_eq "$1: idle line" "$(cat "$C/out-$2")" ""
  assert_eq "$1: idle writes" "$(cat "$FAKE_GH_DIR/writes.log")" "$writes"
  assert_eq "$1: idle runs" "$(runs)" "$ran"
}
parked() { # <label> <results>: the result is on the issue, which waits and is open; nothing is held
  assert_eq "$1: results" "$(results 1)" "$2 "
  assert_eq "$1: labels" "$(labels 1)" "sherpa:waiting "
  assert_eq "$1: state" "$(state 1)" OPEN
  nothing_held "$1" A
}
again_in='If the card was moved during this run and nothing starts, move it out of its column and back in.'
move_as() { # <writer|bot|outsider> <column>: the line that moves card 1
  case $1 in
    writer) echo "drag 1 $2" ;;
    bot) echo "drag 1 $2 github-project-automation Bot" ;;
    outsider) echo "drag 1 $2 mallory" ;;
  esac
}

case_project-status-check() { # the check of every project case can fail
  on_project
  assert_eq "nothing yet" "$(outside_writes)" ""
  gh api --hostname github.invalid graphql -f query='mutation{updateProjectV2ItemFieldValue{id}}' >/dev/null 2>&1
  gh project item-edit >/dev/null 2>&1
  assert_eq "both are seen" "$(outside_writes | awk '{ print $1 }' | tr '\n' ' ')" "POST PROJECT "
  : >"$FAKE_GH_DIR/writes.log"
}
case_project-backlog() {
  on_project
  card 1 Backlog
  pass A
  assert_exit "exit" "$rc" 0
  assert_eq "quiet" "$(cat "$C/out-A")$(runs)$(claims)" ""
  assert_eq "nothing but the pass" "$(said A)" "$nothing_said"
  assert_eq "no write" "$(cat "$FAKE_GH_DIR/writes.log")" ""
}
case_project-stages() { # Frame to closed, with a stop at each gate
  on_project
  card 1 Frame
  pass A
  assert_eq "frame: line" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 frame: gate"
  assert_eq "frame: quiet" "$(said A)" "$(ran 1 frame 'finished after N, waiting on you (approval)')"
  parked frame "frame:1/1"
  assert_contains "frame: next" "$(posted 1)" \
    'Next: to accept, move the card to Shape. To ask for changes, comment and remove the `sherpa:waiting` label.'
  idle frame B

  drag 1 Shape; pass B
  assert_eq "shape: line" "$(cat "$C/out-B")" "TICKET p/sherpa-o-r-1 shape: gate"
  given 2 shape frame
  assert_contains "shape: next" "$(posted 1)" 'Next: to accept, move the card to Implement.'
  idle shape A

  drag 1 Implement; pass A
  assert_eq "implement: line" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 implement: gate"
  given 3 implement frame plan
  assert_contains "implement: next" "$(posted 1)" \
    'Next: to accept, move the card to Analyze. To ask for changes, comment, then move the card to Shape.'
  idle implement B

  drag 1 Analyze; pass B
  assert_eq "analyze: line" "$(cat "$C/out-B")" "TICKET p/sherpa-o-r-1 analyze: done"
  given 4 analyze frame plan implementation
  assert_eq "closed" "$(state 1)" CLOSED
  assert_eq "closed: the workflow moved the card" "$(card_column 1)" Done
  assert_eq "closed: labels" "$(labels 1)" ""
  assert_eq "results" "$(results 1)" "frame:1/1 plan:1/1 implementation:1/1 analysis:1/1 "
  assert_eq "runs" "$(runs)" "A frame B shape A implement B analyze "
  nothing_held closed B
  idle closed A
  assert_eq "closed: no warning" "$(said A)" "$nothing_said"
}
case_project-outsiders() { # a bot's and a non-writer's moves start nothing
  on_project
  issue 1; drag 1 Frame github-project-automation Bot
  issue 2; drag 2 Frame mallory
  card 3 Frame; drag 3 Shape github-project-automation Bot
  pass A
  assert_exit "exit" "$rc" 0
  assert_eq "nothing runs" "$(runs)$(claims)" ""
  assert_eq "no write" "$(cat "$FAKE_GH_DIR/writes.log")" ""
  assert_contains "named" "$(cat "$C/err-A")" \
    "issue #1 is ignored in the column Frame: the last move of the card was not made by a writer"
}
case_project-moved-run() { # <writer|bot|outsider> <frame|analyze>: the card moves during a run
  local stage=$2 column=Frame results=frame:1/1
  [ "$stage" = frame ] || { column=Analyze results=analysis:1/1; }
  on_project
  card 1 "$column"
  move_as "$1" Shape | agent "$stage"
  pass A
  assert_eq "line" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 $stage: gate"
  parked "posted and parked" "$results"
  [ "$1" = writer ] || assert_contains "named" "$(cat "$C/err-A")" "issue #1 is ignored in the column Shape"
  assert_contains "the way out is posted" "$(posted 1)" "$again_in"
  idle moved B
  [ "$stage" = frame ] || return 0
  rm "$C/agent-frame"
  drag 1 Backlog; drag 1 Shape; pass B
  assert_eq "a writer's move starts it" "$(runs)" "A frame B shape "
}
case_project-withdrawn-run() { # <Backlog|Done>: a writer takes the card out during a run
  on_project
  card 1 Implement
  [ "$1" = Backlog ] || rm "$github_project/auto_close"
  echo "drag 1 $1" | agent implement
  pass A
  failed_line "withdrawn"
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "labels" "$(labels 1)" ""
  assert_eq "state" "$(state 1)" OPEN
  assert_contains "said" "$(cat "$C/err-A")" "was closed or opted out during the run, so nothing was posted"
  assert_not_contains "no warning" "$(cat "$C/err-A")" "is ignored"
  kept withdrawn sherpa-o-r-1.lost-output.txt
  nothing_held withdrawn A
  idle withdrawn A
}
case_project-closed-run() { # closed during the run: the workflow's move does not count
  on_project
  card 1 Implement
  echo 'gh fake close o/r 1' | agent implement
  pass A
  failed_line "closed"
  assert_eq "the card moved" "$(card_column 1)" Done
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "labels" "$(labels 1)" ""
  assert_not_contains "no warning" "$(cat "$C/err-A")" "is ignored"
  nothing_held closed A
  idle closed A
  assert_eq "no warning later" "$(said A)" "$nothing_said"
}
case_project-send-back() {
  on_project
  card 1 Implement
  pass A
  parked implement "implementation:1/1"
  comment 1 "please change it"; drag 1 Shape; pass B
  assert_eq "line" "$(cat "$C/out-B")" "TICKET p/sherpa-o-r-1 shape: gate"
  assert_contains "the request" "$(cat "$C/seen/2")" "please change it"
  parked shape "implementation:1/1 plan:1/1"
}
case_project-analyze-gate() { # <on|off>: then the card goes to Done, with auto-close on or off
  on_project
  [ "$1" = on ] || rm "$github_project/auto_close"
  card 1 Analyze
  echo status=GATE | agent analyze
  pass A
  parked analyze "analysis:1/1"
  assert_contains "next" "$(posted 1)" \
    'Next: to accept, move the card to Done, or close the issue. To ask for changes, comment, then move the card to Shape.'
  drag 1 Done
  assert_eq "state" "$(state 1)" "$([ "$1" = on ] && echo CLOSED || echo OPEN)"
  idle "in Done" B
  assert_eq "no warning" "$(said B)" "$nothing_said"
}
case_project-item-closed-off() { # no workflow moves the card of a closed issue
  on_project
  rm "$github_project/item_closed"
  card 1 Analyze
  pass A
  assert_eq "line" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 analyze: done"
  assert_eq "closed, the card stays" "$(state 1) $(card_column 1)" "CLOSED Analyze"
  idle closed A
}
case_project-begin-ignored() { # ignored between the list and the claim
  on_project
  card 1 Frame
  at "before 1" <<'A'
drag 1 Frame github-project-automation Bot
A
  pass A; calm
  assert_exit "exit" "$rc" 0
  assert_eq "no run" "$(runs)$(cat "$C/out-A")" ""
  assert_eq "no issue write" "$(nwrites)$(labels 1)" "0"
  nothing_held skipped A
}
# <none|bot|outsider|Backlog> <frame|analyze>: killed with the result posted and nothing done after it;
# the card moves before the next pass
case_project-crash-posted() {
  local stage=$2 column=Frame results=frame:1/1
  [ "$stage" = frame ] || { column=Analyze results=analysis:1/1; }
  on_project
  card 1 "$column"
  # the writes: claim, -waiting, +running, then the comment (no commit, so no push)
  at "after 4" < <(stop_group KILL)
  pass A
  assert_exit "killed" "$rc" 137
  gone "$(group_of A)"
  assert_contains "killed after the comment" "$(tail -n 1 "$C/seq")" "gh POST repos/o/r/issues/1/comments"
  calm
  assert_eq "not parked yet" "$(labels 1)" "sherpa:running "
  case $1 in
    bot | outsider) eval "$(move_as "$1" Shape)" ;;
    Backlog) drag 1 Backlog ;;
  esac
  pass A
  assert_exit "next pass" "$rc" 0
  if [ "$1 $stage" = "none analyze" ]; then
    assert_eq "closed: state and labels" "$(state 1)$(labels 1)" CLOSED
    nothing_held "closed" A
  elif [ "$1" != Backlog ]; then
    parked "recovered" "$results"
    [ "$stage" != analyze ] || assert_contains "the way out is posted" "$(posted 1)" "If it stays open, close it."
  else
    assert_eq "opted out: labels" "$(labels 1)" ""
    assert_eq "opted out: results" "$(results 1)" "$results "
    nothing_held "opted out" A
  fi
  assert_eq "ran once" "$(runs)" "A $stage "
  idle recovered A
}
case_project-crash-unposted() { # <bot|closed|Backlog>: moved or closed, then killed during the run
  on_project
  card 1 Frame
  { case $1 in
      bot) move_as bot Shape ;;
      closed) echo 'gh fake close o/r 1' ;;
      Backlog) echo 'drag 1 Backlog' ;;
    esac
    echo 'kill -KILL -- -"$(cat "$CASE/pg-$MACHINE")"'; } | agent frame
  pass A
  assert_exit "killed" "$rc" 137
  gone "$(group_of A)"
  pass A
  assert_exit "next pass" "$rc" 0
  if [ "$1" = bot ]; then
    parked "notice" "last-run:1/1"
    assert_contains "notice" "$(posted 1)" "the loop stopped during this run"
    assert_contains "the way out is posted" "$(posted 1)" "$again_in"
  else
    assert_eq "nothing posted" "$(results 1)" ""
    assert_eq "labels" "$(labels 1)" ""
    nothing_held "given up" A
  fi
  idle recovered A
}
case_project-renamed-column() { # renamed during the run, then restored
  on_project
  card 1 Frame
  agent frame <<'A'
p=$FAKE_GH_DIR/projects/users/alice/4
for f in "$p/columns" "$p/items" "$FAKE_GH_DIR/repos/o/r/issues/1/cards"; do
  sed 's/^Frame$/Framing/; s/"name":"Frame"/"name":"Framing"/' "$f" >"$f.new"; mv "$f.new" "$f"
done
A
  pass A
  assert_eq "line" "$(cat "$C/out-A")" "TICKET p/sherpa-o-r-1 frame: failed"
  assert_eq "nothing posted" "$(results 1)" ""
  assert_eq "claim kept" "$(claims)$(records A)" "1 sherpa-o-r-1 "
  pass A
  assert_exit "still renamed: exit" "$rc" 1
  assert_contains "still renamed: named" "$(cat "$C/err-A")" "the run of sherpa-o-r-1 is not settled yet"
  assert_eq "still renamed: kept" "$(claims)$(results 1)" "1 "
  local p=$github_project f
  for f in "$p/columns" "$p/items" "$gh/issues/1/cards"; do
    sed 's/Framing/Frame/' "$f" >"$f.new"; mv "$f.new" "$f"
  done
  pass A
  assert_exit "restored: exit" "$rc" 0
  parked restored "last-run:1/1"
  assert_eq "ran once" "$(runs)" "A frame "
  idle restored A
}

# ---------------------------------------------------------------- the harness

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

  cat >"$TOP/shim" <<'EOF'
#!/usr/bin/env bash
# gh and git in front of the fake and the real one: counts the writes of machine $COUNT, and at
# write $AT ("before 3", "after 3") sources $CASE/do. A file $CASE/unlisted fails one claim listing.
if [ -e "$CASE/unlisted" ] && [[ "$*" == *ls-remote*refs/sherpa/claims* ]]; then rm "$CASE/unlisted"; exit 128; fi
write=
if [ "${0##*/}" = git ]; then
  real=("$REAL_GIT")
  for a; do [ "$a" != push ] || write="git push ${*: -1}"; done
else
  real=(bash "$FAKE_GH")
  prev=
  for a; do
    [ -z "$write" ] || { write="$write $a"; break; }
    [ "$prev" != --method ] || [ "$a" = GET ] || write="gh $a"
    prev=$a
  done
fi
[ -n "$write" ] && [ -n "${COUNT:-}" ] && [ "${MACHINE:-}" = "$COUNT" ] || exec "${real[@]}" "$@"
n=$(($(cat "$CASE/n" 2>/dev/null || echo 0) + 1))
echo "$n" >"$CASE/n"
echo "$write" >>"$CASE/seq"
[ "$AT" != "before $n" ] || . "$CASE/do"
"${real[@]}" "$@"
rc=$?
[ "$AT" != "after $n" ] || . "$CASE/do"
exit "$rc"
EOF
  chmod +x "$TOP/shim"
  ln -s ../shim "$TOP/bin/gh"; ln -s ../shim "$TOP/bin/git"

  cat >"$TOP/pass.sh" <<'EOF'
# one pass of machine $1 in its own process group, as `sherpa loop` runs it
set -m
MACHINE=$1 SHERPA_CONFIG_DIR=$CASE/$1/config bash -c \
  'echo $$ >"$CASE/pg-$MACHINE"; exec bash "$RUN" p' \
  >"$CASE/out-$1" 2>"$CASE/err-$1" </dev/null &
wait $!
EOF

  # the runner: notes the run and the ticket it was given, does the case's part, commits in shape
  # and implement, and answers
  cat >"$TOP/agent.sh" <<'EOF'
i=$(($(wc -l <"$CASE/runs") + 1))
echo "$MACHINE $TICKET_STAGE" >>"$CASE/runs"
cp "$TICKET_FILE" "$CASE/seen/$i"
case $TICKET_STAGE in
  shape | implement) echo "$TICKET_STAGE $i" >>work.txt; git add work.txt; git commit -qm "$TICKET_STAGE" ;;
esac
status=GATE
[ "$TICKET_STAGE" != analyze ] || status=DONE
printf 'result of %s by %s\n\n- héllo ✓ {"a": 1} `x` <!-- note -->\n\n' "$TICKET_STAGE" "$MACHINE" >"$CASE/result-$TICKET_STAGE"
[ ! -f "$CASE/agent-$TICKET_STAGE" ] || . "$CASE/agent-$TICKET_STAGE"
echo "STATUS: $status protocol=1"
cat "$CASE/result-$TICKET_STAGE"
EOF
}

CASES=(handoff opencode writes recovery-writes together taken finished-between held closed opted-out closed-unwritable
  closed-drop-fails crash-claim-unlisted
  released claim-unreadable issue-unreadable post-fails park-fails drop-fails unreadable-after-drop
  unwait-fails-once unwait-keeps-failing cut cut-crash push-refused push-refused-crash push-refused-unreadable branch-recreated
  branch-gone not-opted-in foreign-tickets refresh-fails interrupt interrupt-second interrupt-released
  interrupt-slow-helper interrupt-straggler agent-outlives-loop shared-group no-process-list crash-closed
  crash-opted-out crash-paused crash-moved crash-released crash-half-posted-failure crash-half-posted-moved
  crash-no-checkout crash-push-refused released-during-push crash-released-during-push
  crash-unreadable-during-push crash-paused-push-refused self-parent interrupt-released-during-push)
# every write of a run: stopped before it, and after the last one
for i in 1 2 3 4 5 6 7 8 9; do CASES+=("kill:gate:before:$i" "term:before:$i"); done
CASES+=(kill:gate:after:9 term:after:9 term:after:3)
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do CASES+=("kill:done:before:$i"); done
CASES+=(kill:done:after:12)
# every write of recovery: of a run with nothing posted, and of one with the whole result posted
for i in 1 2 3 4 5 6; do CASES+=("rekill:4:before:$i"); done
for i in 1 2 3; do CASES+=("rekill:7:before:$i"); done
CASES+=(rekill:4:after:6 rekill:7:after:3)
CASES+=(project-status-check project-backlog project-stages project-outsiders project-send-back
  project-closed-run project-item-closed-off project-begin-ignored project-renamed-column
  project-withdrawn-run:Backlog project-withdrawn-run:Done project-analyze-gate:on project-analyze-gate:off
  project-crash-unposted:bot project-crash-unposted:closed project-crash-unposted:Backlog)
for i in writer bot outsider; do CASES+=("project-moved-run:$i:frame" "project-moved-run:$i:analyze"); done
for i in none bot outsider Backlog; do CASES+=("project-crash-posted:$i:frame"); done
CASES+=(project-crash-posted:none:analyze project-crash-posted:bot:analyze)
[ $# -eq 0 ] || [ "$1" = --case ] || CASES=("$@")

if [ "${1:-}" = --case ]; then
  IFS=: read -r -a spec <<<"$2"
  fail=0
  world "${2//[: ]/-}"
  trap finish_case EXIT
  "case_${spec[0]}" ${spec[@]+"${spec[@]:1}"}
  [ -z "${github_project:-}" ] || assert_eq "no write of a card's Status" "$(outside_writes)" ""
  [ "$fail" = 0 ] && : >"$C/ok"
  exit "$fail"
fi

TOP=$(mktemp -d) || exit 1
[ -n "${KEEP:-}" ] && echo "kept: $TOP" || trap 'rm -rf "$TOP"' EXIT
export TOP HERE=$here RUN=$here/../../run.sh FAKE_GH=$here/fake-gh.sh GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
export REAL_GIT
REAL_GIT=$(command -v git)
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL AT COUNT SHERPA_MAX_OUTPUT
setup_top
export PATH="$TOP/bin:$PATH"

printf '%s\n' "${CASES[@]}" |
  xargs -P 8 -I{} bash -c 'n=${3//[: ]/-}; bash "$1" --case "$3" >"$2/$n.log" 2>&1' _ "$here/${0##*/}" "$TOP" {}
failed=0
for name in "${CASES[@]}"; do
  n=${name//[: ]/-}
  [ -e "$TOP/$n/ok" ] && continue
  failed=1
  grep '^FAIL' "$TOP/$n.log" | sed "s|^|$name: |" || { echo "$name: FAIL, the case ended early:"; tail -n 5 "$TOP/$n.log"; }
done
[ "$failed" = 0 ] && echo "PASS: all loop cases (${#CASES[@]})" || { echo FAILED; exit 1; }
