#!/usr/bin/env bash
# Usage: test-run.sh
# Input:  none; builds a fake project, a git repo with worktrees, a runner, a fake `claude` and a fake
#   `opencode` (first on PATH) in a temp SHERPA_CONFIG_DIR (its path holds a space) and HOME. Needs yq,
#   jq and git.
# Output: "PASS: all run cases" or FAIL lines plus "FAILED".
# Exit:   0 when every case passes, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
source "$here/../lib/assert.sh"
export SHERPA_CONFIG_DIR="$tmp/cfg dir" HOME="$tmp/home" CTL="$tmp/ctl"
mkdir -p "$HOME" "$CTL"
source "$here/../lib/inventory.sh"
project=p; inv=$(inventory_dir)/$project; conf=$inv/settings.yaml
mkdir -p "$inv"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
repo="$tmp/repo"; git init -q "$repo"; git -C "$repo" commit -q --allow-empty -m init

# the fake runner: logs, runs hook (a bash file), prints err and out, exits rc; each file is
# taken from $CTL as <name>.<ID> first, else <name>
cat >"$tmp/runner.sh" <<'RUNNER'
id=$(basename "$TICKET_FILE" .md)
echo "$TICKET_STAGE|$id|$PWD|$TICKET_FILE|$(cat | wc -c)" >>"$CTL/log"
pick() { if [ -f "$CTL/$1.$id" ]; then echo "$CTL/$1.$id"; else echo "$CTL/$1"; fi; }
[ -f "$(pick hook)" ] && bash "$(pick hook)"
[ -f "$(pick err)" ] && cat "$(pick err)" >&2
[ -f "$(pick out)" ] && cat "$(pick out)"
exit "$(cat "$(pick rc)" 2>/dev/null || echo 0)"
RUNNER
settings() { # <runner> [create]: worktrees live under $tmp/wt/<ID>
  { printf 'repository:\n  path: %s\n' "$repo"; [ -z "$1" ] || echo "runner: '$1'"
    printf 'worktree:\n  pattern:\n    path: %s/wt/$TICKET_ID\n' "$tmp"; [ -z "${2:-}" ] || echo "  create: '$2'"; } >"$conf"
}
settings "bash $tmp/runner.sh"
reset() { rm -rf "$CTL"/* "$inv/.lock" "$inv/board.md" "$tmp/wt" "$inv"/*.lost-output.txt; git -C "$repo" worktree prune
  for s in "${STAGES[@]}"; do rm -rf "${inv:?}/$s"; mkdir -p "$inv/$s"; done; }
mk() { # <stage> <ID> [<parked> <actionNeeded>]
  { [ -z "${3:-}" ] || printf -- '---\nparked: %s\nactionNeeded: %s\n---\n' "$3" "$4"
    printf '# Title %s\nbody words\n' "$2"; } >"$inv/$1/$2.md"
  [ -d "$tmp/wt/$2" ] || git -C "$repo" worktree add -q --detach "$tmp/wt/$2"
}
ctl() { printf '%s' "$2" >"$CTL/$1"; }  # <file> <content>
go() { out=$(bash "$here/run.sh" "$project" 2>"$tmp/rerr" <<<leak); rc=$?; rerr=$(cat "$tmp/rerr"); }
sec() { sed -n "/^<!-- sherpa:$2 -->\$/,/^<!-- \/sherpa:$2 -->\$/p" "$1"; }  # <file> <marker>
count() { grep -c -- "$2" "$1" 2>/dev/null; true; }  # <file> <fixed text>
runs() { [ -f "$CTL/log" ] && wc -l <"$CTL/log" | tr -d ' ' || echo 0; }

# --- one stage through every row of the outcome table
table() { # <stage> <marker> <heading> <default action>
  local L=$1 m=$2 h=$3 d=$4 f="$inv/$1/T-1.md" i
  reset; mk "$L" T-1
  ctl out $'STATUS: GATE protocol=1 actionNeeded=answers\nthe output\n## Waiting on you\nQ1: why?\n'
  ctl err "noise on stderr"; go
  assert_exit "$L gate exit" "$rc" 0; assert_eq "$L gate print" "$out" "TICKET $project/T-1 $L: gate"
  assert_eq "$L gate parked" "$(ticket_get "$f" parked)" "$L"
  assert_eq "$L gate action" "$(ticket_get "$f" actionNeeded)" "answers"
  assert_contains "$L gate heading" "$(cat "$f")" "$h"$'\n'"<!-- sherpa:$m -->"$'\nthe output\n## Waiting on you'
  assert_not_contains "$L STATUS stripped" "$(cat "$f")" "STATUS"
  assert_not_contains "$L stderr kept out" "$(cat "$f")" "noise"
  assert_not_contains "$L no last-run" "$(cat "$f")" "last-run"
  assert_eq "$L runner cwd+env" "$(cat "$CTL/log")" "$L|T-1|$tmp/wt/T-1|$inv/$L/T-1.md|0"

  # default action, preamble before STATUS dropped, lenient on read
  reset; mk "$L" T-1; ctl out $'warming up\nSTATUS: GATE protocol=1\nbody\n'; go
  assert_eq "$L default action" "$(ticket_get "$f" actionNeeded)" "$d"
  assert_eq "$L preamble dropped" "$(sec "$f" "$m")" "<!-- sherpa:$m -->"$'\nbody\n'"<!-- /sherpa:$m -->"
  reset; mk "$L" T-1; ctl out $'STATUS: GATE protocol=1 actionNeeded=bogus\nx\n'; go
  assert_eq "$L unknown action" "$(ticket_get "$f" actionNeeded)" "$d"
  reset; mk "$L" T-1; ctl out $'STATUS: GATE protocol=1 xactionNeeded=answers\nx\n'; go
  assert_eq "$L action anchored" "$(ticket_get "$f" actionNeeded)" "$d"
  reset; mk "$L" T-1; ctl out $'STATUS: GATE protocol=1 actionNeeded=fix\nx\n'; go
  assert_eq "$L action fix refused" "$(ticket_get "$f" actionNeeded)" "$d"

  # DONE
  reset; mk "$L" T-1; ctl out $'STATUS: DONE protocol=1\nverdict\n'; go
  assert_exit "$L done exit" "$rc" 0
  if [ "$L" = analyze ]; then
    f="$inv/done/T-1.md"; assert_eq "$L done print" "$out" "TICKET $project/T-1 $L: done"
    [ -f "$f" ] && [ ! -e "$inv/analyze/T-1.md" ] || { echo "FAIL [$L done move]"; fail=1; }
    assert_eq "$L done fields" "$(ticket_get "$f" parked)|$(ticket_get "$f" actionNeeded)" "|"
    assert_eq "$L done front matter" "$(head -n 1 "$f")" "# Title T-1"
    assert_contains "$L done section" "$(sec "$f" analysis)" "verdict"
  else
    assert_eq "$L done is a gate" "$out" "TICKET $project/T-1 $L: gate"
    assert_eq "$L done parked" "$(ticket_get "$f" parked)/$(ticket_get "$f" actionNeeded)" "$L/$d"
  fi

  # FAILED, exit code, no STATUS, other protocol: all land in last-run, parked with fix
  f="$inv/$L/T-1.md"
  reset; mk "$L" T-1; ctl out $'STATUS: FAILED protocol=1\nit broke\n## Waiting on you\n'; go
  assert_exit "$L failed exit" "$rc" 1; assert_eq "$L failed print" "$out" "TICKET $project/T-1 $L: failed"
  assert_eq "$L failed fields" "$(ticket_get "$f" parked)/$(ticket_get "$f" actionNeeded)" "$L/fix"
  assert_contains "$L failed last-run" "$(sec "$f" last-run)" $'it broke\n## Waiting on you'
  assert_eq "$L failed no stage section" "$(sec "$f" "$m")" ""
  reset; mk "$L" T-1; ctl out $'STATUS: GATE protocol=1\nok\n'; ctl rc 3
  for i in $(seq 1 30); do echo "err line $i"; done >"$CTL/err"; go
  assert_exit "$L rc exit" "$rc" 1
  assert_eq "$L rc fields" "$(ticket_get "$f" parked)/$(ticket_get "$f" actionNeeded)" "$L/fix"
  assert_contains "$L rc code" "$(sec "$f" last-run)" "exit code: 3"
  assert_contains "$L rc stderr tail" "$(sec "$f" last-run)" "err line 30"
  assert_contains "$L rc stderr first kept" "$(sec "$f" last-run)" "err line 11"
  assert_not_contains "$L rc stderr cut" "$(sec "$f" last-run)" "err line 10"
  assert_eq "$L rc no section" "$(sec "$f" "$m")" ""
  assert_contains "$L rc stdout kept" "$(sec "$f" last-run)" $'stdout:\nSTATUS: GATE protocol=1\nok'
  reset; mk "$L" T-1; ctl out $'just talking\n'; go
  assert_exit "$L nostatus exit" "$rc" 1; assert_contains "$L nostatus" "$(sec "$f" last-run)" "no STATUS line"
  assert_contains "$L nostatus stdout kept" "$(sec "$f" last-run)" $'stdout:\njust talking'
  reset; mk "$L" T-1; ctl out $'STATUS: GATE protocol=2\nx\n'; go
  assert_exit "$L proto exit" "$rc" 1
  assert_contains "$L proto" "$(sec "$f" last-run)" "plugin and CLI versions differ"
  assert_contains "$L proto stdout kept" "$(sec "$f" last-run)" $'stdout:\nSTATUS: GATE protocol=2\nx'
  assert_eq "$L proto fields" "$(ticket_get "$f" actionNeeded)" "fix"
}
table frame frame "## Frame" approval
table shape plan "## Plan" approval
table implement implementation "## Implementation" review
table analyze analysis "## Analysis" decision

# --- a good run clears an earlier last-run; the loop ran the ticket again after the user removed the line
reset; mk frame T-1; ctl out $'STATUS: FAILED protocol=1\nbroke\n'; go
f="$inv/frame/T-1.md"; assert_contains "fail first" "$(cat "$f")" "last-run"
ticket_del "$f" actionNeeded
ctl out $'STATUS: GATE protocol=1 actionNeeded=answers\n## Heading\nQ1: a?\n'; go
assert_not_contains "last-run cleared" "$(cat "$f")" "last-run"
assert_eq "second run happened" "$(runs)" 2
assert_eq "parked kept" "$(ticket_get "$f" parked)" "frame"
ticket_del "$f" actionNeeded; go
assert_eq "one section after re-run" "$(count "$f" "<!-- sherpa:frame -->")" 1
assert_eq "one heading after re-run" "$(count "$f" "^## Frame$")" 1
assert_eq "third run happened" "$(runs)" 3
assert_contains "kept body" "$(cat "$f")" $'# Title T-1\nbody words'

# --- tickets nobody should run
reset; mk frame T-1 frame answers; mk shape T-2 shape review; mk backlog T-3; mk done T-4; mk implement T-5 frame approval
ctl out $'STATUS: GATE protocol=1\nx\n'; go
assert_eq "skipped: nothing ran" "$(runs)" 1
assert_eq "only the moved ticket ran" "$out" "TICKET $project/T-5 implement: gate"

# --- order: right to left, one failure does not stop the pass
reset; mk frame T-1; mk analyze T-2; mk implement T-3; mk shape T-4
ctl out $'STATUS: GATE protocol=1\nx\n'; ctl out.T-3 $'STATUS: FAILED protocol=1\nbad\n'; go
assert_eq "order" "$(cut -d'|' -f1,2 "$CTL/log" | tr '\n' ' ')" "analyze|T-2 implement|T-3 shape|T-4 frame|T-1 "
assert_exit "any failed exit" "$rc" 1

# --- the user edits or moves the ticket mid-run
reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1\nx\n'
ctl hook $'printf \'## Answers\\nA1: yes\\n\' >>"$TICKET_FILE"'; go; f="$inv/frame/T-1.md"
assert_contains "answers kept" "$(cat "$f")" $'## Answers\nA1: yes'
assert_eq "section before answers" "$(grep -n -e '^## Frame$' -e '^## Answers$' "$f" | cut -d: -f2 | tr '\n' ' ')" "## Frame ## Answers "
for L in analyze frame; do
  reset; mk "$L" T-1; ctl out $'STATUS: DONE protocol=1\nthe verdict\n'
  ctl hook "mv \"\$TICKET_FILE\" \"$inv/implement/\""; go; f="$inv/implement/T-1.md"
  assert_eq "$L moved print" "$out" "TICKET $project/T-1 $L: gate"
  assert_eq "$L moved parked" "$(ticket_get "$f" parked)" "implement"
  assert_eq "$L moved action" "$(ticket_get "$f" actionNeeded)" "$([ $L = analyze ] && echo decision || echo approval)"
  assert_contains "$L moved output" "$(cat "$f")" "the verdict"
  assert_eq "$L moved not run again" "$(runs)" 1
done
reset; mk frame T-1; mk shape T-2; ctl out $'STATUS: GATE protocol=1\nx\n'
ctl hook.T-1 'rm "$TICKET_FILE"'; go
assert_exit "deleted exit" "$rc" 1; assert_contains "deleted print" "$out" "TICKET $project/T-1 frame: failed"
assert_contains "deleted note" "$rerr" "ticket is gone"
assert_contains "deleted: pass went on" "$out" "TICKET $project/T-2 shape: gate"
reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1\nx\n'
ctl hook $'echo "<!-- sherpa:frame -->" >>"$TICKET_FILE"'; go
assert_exit "broken markers exit" "$rc" 1; assert_contains "broken markers print" "$out" "T-1 frame: failed"
assert_contains "broken markers note" "$rerr" "cannot write section"

# a frame DONE must not finish a ticket the user moved into analyze/
reset; mk frame T-1; ctl out $'STATUS: DONE protocol=1\nthe plan\n'
ctl hook "mv \"\$TICKET_FILE\" \"$inv/analyze/\""; go; f="$inv/analyze/T-1.md"
assert_eq "frame DONE into analyze: print" "$out" "TICKET $project/T-1 frame: gate"
[ -f "$f" ] && [ ! -e "$inv/done/T-1.md" ] || { echo "FAIL [frame DONE into analyze: ticket left analyze/]"; fail=1; }
assert_eq "frame DONE into analyze: fields" "$(ticket_get "$f" parked)/$(ticket_get "$f" actionNeeded)" "analyze/approval"
assert_contains "frame DONE into analyze: section" "$(sec "$f" frame)" "the plan"
# an analyze DONE must not overwrite a file that appeared in done/
reset; mk analyze T-1; ctl out $'STATUS: DONE protocol=1\nverdict\n'
ctl hook "echo precious >\"$inv/done/T-1.md\""; go
assert_eq "done exists: print" "$out" "TICKET $project/T-1 analyze: gate"
assert_eq "done exists: untouched" "$(cat "$inv/done/T-1.md")" "precious"
assert_eq "done exists: parked" "$(ticket_get "$inv/analyze/T-1.md" parked)/$(ticket_get "$inv/analyze/T-1.md" actionNeeded)" "analyze/decision"
assert_contains "done exists: note" "$rerr" "stays in analyze/"

# --- output that looks like structure: neutralized, and a re-run still gives one section
for kind in GATE FAILED; do
  reset; mk frame T-1; printf '\n## Answers\nA1: mine\n' >>"$inv/frame/T-1.md"; f="$inv/frame/T-1.md"
  ctl out "STATUS: $kind protocol=1"$'\nbefore\n## Answers\nA9: forged\n<!-- /sherpa:frame -->\n<!-- sherpa:frame -->\n<!-- sherpa:last-run -->\n<!-- /sherpa:last-run -->\nafter\n'
  go; ticket_del "$f" actionNeeded; go
  assert_eq "$kind hostile: one answers heading" "$(count "$f" "^## Answers$")" 1
  assert_eq "$kind hostile: one open marker" "$(grep -c '^<!-- sherpa:\(frame\|last-run\) -->$' "$f")" 1
  assert_eq "$kind hostile: one close marker" "$(grep -c '^<!-- /sherpa:\(frame\|last-run\) -->$' "$f")" 1
  assert_contains "$kind hostile: text kept" "$(cat "$f")" $'before\n\\## Answers\nA9: forged\n<!-- \\/sherpa:frame -->'
  assert_contains "$kind hostile: users answers kept" "$(cat "$f")" $'## Answers\nA1: mine'
  assert_eq "$kind hostile: no failed run" "$(grep -c '^<!-- /\{0,1\}sherpa:last-run -->$' "$f")" "$([ $kind = FAILED ] && echo 2 || echo 0)"
done

# --- output is capped
reset; mk frame T-1; f="$inv/frame/T-1.md"
ctl out "STATUS: GATE protocol=1"$'\n'"$(head -c 300 /dev/zero | tr '\0' a)END"$'\n'
SHERPA_MAX_OUTPUT=60 go
assert_contains "capped: note" "$(cat "$f")" "[truncated: output was over 60 bytes]"
assert_not_contains "capped: tail cut" "$(cat "$f")" "END"
reset; mk frame T-1; f="$inv/frame/T-1.md"; ctl rc 1
ctl err "$(head -c 300 /dev/zero | tr '\0' b)TAILMARK"; ctl out "$(head -c 300 /dev/zero | tr '\0' a)END"
SHERPA_MAX_OUTPUT=60 go
assert_contains "capped stderr: tail kept" "$(sec "$f" last-run)" "bTAILMARK"
assert_not_contains "capped stderr: bounded" "$(sec "$f" last-run)" "$(head -c 100 /dev/zero | tr '\0' b)"
assert_not_contains "capped stdout: bounded" "$(sec "$f" last-run)" "END"

# --- a write that fails keeps the output, parks the ticket, and the loop stops re-running it
reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1\nthe lost words\n'
ctl hook $'echo "<!-- sherpa:frame -->" >>"$TICKET_FILE"'; go; f="$inv/frame/T-1.md"
assert_eq "lost: not queued" "$(ticket_state "$f" "$project")" "you"
assert_eq "lost: fields" "$(ticket_get "$f" parked)/$(ticket_get "$f" actionNeeded)" "frame/fix"
assert_contains "lost: output kept" "$(cat "$inv/frame/T-1.lost-output.txt")" "the lost words"
assert_contains "lost: path in note" "$rerr" "$inv/frame/T-1.lost-output.txt"
assert_not_contains "lost: board ignores the txt" "$(cat "$inv/board.md")" "lost-output"
go; assert_eq "lost: not run again" "$(runs)" 1
reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1\nthe gone words\n'; ctl hook 'rm "$TICKET_FILE"'; go
assert_contains "gone: output kept" "$(cat "$inv/T-1.lost-output.txt")" "the gone words"
assert_contains "gone: path in note" "$rerr" "$inv/T-1.lost-output.txt"
rm -f "$inv/T-1.lost-output.txt"

# --- a worktree that cannot be made: the reason is parked in the ticket
reset; mk frame T-1; rm -rf "$tmp/wt/T-1"; settings "bash $tmp/runner.sh" 'exit 3'; go; f="$inv/frame/T-1.md"
assert_exit "worktree exit" "$rc" 1; assert_eq "worktree print" "$out" "TICKET $project/T-1 frame: failed"
assert_contains "worktree reason" "$(sec "$f" last-run)" "worktree.create failed"
assert_not_contains "worktree: no exit code" "$(sec "$f" last-run)" "exit code"
assert_eq "worktree fields" "$(ticket_get "$f" parked)/$(ticket_get "$f" actionNeeded)" "frame/fix"
assert_eq "runner not run" "$(runs)" 0
settings "bash $tmp/runner.sh"

# --- the path with a space reaches the runner intact; stdin is empty
reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1\nx\n'; go
assert_eq "TICKET_FILE with space" "$(cut -d'|' -f4,5 "$CTL/log")" "$tmp/cfg dir/inventory/p/frame/T-1.md|0"

# --- the lock
reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1\nx\n'
sleep 30 & live=$!; mkdir "$inv/.lock"; echo "$live" >"$inv/.lock/pid"; go
assert_exit "live lock exit" "$rc" 3; assert_eq "live lock: nothing ran" "$(runs)" 0
assert_eq "live lock kept" "$(cat "$inv/.lock/pid")" "$live"
kill "$live"; wait "$live" 2>/dev/null
sleep 0 & dead=$!; wait "$dead"; echo "$dead" >"$inv/.lock/pid"; go
assert_exit "dead lock exit" "$rc" 0; assert_eq "dead lock: ran" "$(runs)" 1
[ ! -e "$inv/.lock" ] || { echo "FAIL [lock left behind after a normal pass]"; fail=1; }
assert_eq "dead lock: stale dir removed" "$(ls -A "$inv" | grep -c stale)" 0
reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1\nx\n'; mkdir "$inv/.lock"; go
assert_exit "pidless lock exit" "$rc" 0; assert_eq "pidless lock: ran" "$(runs)" 1
reset; mk frame T-1; ctl out $'STATUS: FAILED protocol=1\nx\n'; go
[ ! -e "$inv/.lock" ] || { echo "FAIL [lock left behind after a failed pass]"; fail=1; }

# --- the board: running while the runner sleeps; rewritten by a pass with nothing to run
reset; mk frame T-1; mk shape T-2 shape review; ctl out $'STATUS: GATE protocol=1\nx\n'
ctl hook.T-1 "cp \"$inv/board.md\" \"$CTL/board.during\""; go
during=$(sed -n '/^## Agent running/,/^## Queued/p' "$CTL/board.during")
assert_contains "board: running" "$during" "- [Title T-1](frame/T-1.md) — frame"
assert_not_contains "board: only the running one" "$during" "T-2"
assert_contains "board: queued before" "$(sed -n '/^## Queued/,/^## Backlog/p' "$CTL/board.during")" "none"
assert_contains "board: after" "$(sed -n '/^## Waiting on you/,/^## Agent running/p' "$inv/board.md")" "[Title T-1](frame/T-1.md) — frame (approval)"
reset; mk shape T-2 shape review; echo stale >"$inv/board.md"; go
assert_eq "empty pass exit" "$rc" 0; assert_eq "empty pass prints nothing" "$out" ""
assert_contains "empty pass rewrites board" "$(cat "$inv/board.md")" "[Title T-2](shape/T-2.md) — shape (review)"
assert_not_contains "board not stale" "$(cat "$inv/board.md")" "stale"

# --- the default command: no runner, a fake claude first on PATH records one argument per line
mkdir -p "$tmp/bin"; PATH="$tmp/bin:$PATH"
cat >"$tmp/bin/claude" <<'FAKE'
#!/bin/sh
{ echo "cwd=$PWD stage=$TICKET_STAGE file=$TICKET_FILE stdin=$(cat | wc -c)"; for a; do echo "$a"; done; } >"$CTL/argv"
echo "ran" >>"$CTL/claude-runs"
echo "STATUS: GATE protocol=1"; echo "from claude"
FAKE
chmod +x "$tmp/bin/claude"
dsettings() { # [tools yaml lines]: a settings.yaml with no runner
  { printf 'repository:\n  path: %s\nworktree:\n  pattern:\n    path: %s/wt/$TICKET_ID\n' "$repo" "$tmp"; printf '%s' "${1:-}"; } >"$conf"; }
dargs() { sed 1d "$CTL/argv"; }
f="$inv/frame/T-1.md"; base=$BASE_TOOLS
reset; mk frame T-1; dsettings; go
assert_exit "default exit" "$rc" 0; assert_eq "default print" "$out" "TICKET $project/T-1 frame: gate"
assert_contains "default output" "$(cat "$f")" "from claude"
assert_eq "default cwd, env, stdin" "$(head -n1 "$CTL/argv")" "cwd=$tmp/wt/T-1 stage=frame file=$inv/frame/T-1.md stdin=0"
assert_eq "default argv" "$(dargs)" "-p
/sherpa:frame --unattended \"$inv/frame/T-1.md\"
--permission-mode
acceptEdits
--add-dir
$inv/frame
--allowedTools
$base"
assert_contains "base tools exact" "$base" "Read,Grep,Glob,Edit,Write,Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(git add:*),Bash(git commit:*)"
assert_not_contains "base: no push" "$base" "push"
# tools: appended in order; `tools: []` and no tools key give the base list only
reset; mk implement T-1; dsettings $'tools:\n  - Bash(./gradlew test:*)\n  - "Bash(npm run lint:*)"\n'; go
assert_eq "tools appended" "$(dargs | tail -n1)" "$base,Bash(./gradlew test:*),Bash(npm run lint:*)"
assert_eq "tools stage" "$(dargs | sed -n 2p)" "/sherpa:implement --unattended \"$inv/implement/T-1.md\""
reset; mk frame T-1; dsettings $'tools: []\n'; go; assert_eq "empty tools" "$(dargs | tail -n1)" "$base"
# a tools entry is data: shell syntax in it creates nothing and arrives as a literal entry
for bad in "Bash(x:*); touch $tmp/pwned" "\$(touch $tmp/pwned)" "\`touch $tmp/pwned\`" "x\" \"; touch $tmp/pwned; \""; do
  reset; mk frame T-1; dsettings "tools:
  - '${bad//\'/\'\'}'
"; go
  assert_exit "inject exit" "$rc" 0; [ ! -e "$tmp/pwned" ] || { echo "FAIL [inject]: $bad ran"; fail=1; rm -f "$tmp/pwned"; }
  assert_eq "inject literal" "$(dargs | tail -n1)" "$base,$bad"
done
# a runner wins: it runs, claude does not, tools is ignored
reset; rm -f "$CTL/claude-runs"; mk frame T-1; settings "bash $tmp/runner.sh"; printf 'tools:\n  - Bash(x:*)\n' >>"$conf"
ctl out $'STATUS: GATE protocol=1\nx\n'; go
assert_eq "runner used" "$(runs)" 1; [ ! -e "$CTL/claude-runs" ] || { echo "FAIL [runner set: claude ran]"; fail=1; }
# a bad tools value stops the pass (exit 2) before any ticket; ignored when a runner is set
for bad in $'tools: x\n' $'tools:\n  a: b\n' $'tools:\n  - "a\\nb"\n' $'tools:\n  - 5\n' $'tools:\n  - ""\n'; do
  reset; rm -f "$CTL/claude-runs"; mk frame T-1; dsettings "$bad"; go
  assert_exit "bad tools exit" "$rc" 2; assert_contains "bad tools msg" "$rerr" "tools must be a list"
  assert_eq "bad tools: nothing ran" "$(ls "$CTL" | grep -c claude-runs)" 0
  assert_eq "bad tools: ticket untouched" "$(count "$f" parked)" 0
done
reset; mk frame T-1; settings "bash $tmp/runner.sh"; printf 'tools: x\n' >>"$conf"; ctl out $'STATUS: GATE protocol=1\nx\n'; go
assert_exit "bad tools ignored with runner" "$rc" 0
settings "bash $tmp/runner.sh"

# --- agent: opencode: a fake opencode first on PATH records its arguments and prints $CTL/events
cat >"$tmp/bin/opencode" <<'FAKE'
#!/bin/sh
{ echo "cwd=$PWD stage=$TICKET_STAGE file=$TICKET_FILE stdin=$(cat | wc -c)"; for a; do echo "$a"; done; } >"$CTL/argv"
printf '%s' "$OPENCODE_CONFIG_CONTENT" >"$CTL/config"
echo "noise on stderr" >&2
cat "$CTL/events"; exit "$(cat "$CTL/rc" 2>/dev/null || echo 0)"
FAKE
chmod +x "$tmp/bin/opencode"
osettings() { dsettings "agent: opencode"$'\n'"${1:-}"; }  # [more yaml lines]
text() { jq -cn --arg m "$1" --arg t "$2" '{type: "text", part: {type: "text", messageID: $m, text: $t}}'; }  # <message> <text>
finish() { jq -cn --arg m "$1" --arg r "$2" '{type: "step_finish", part: {type: "step-finish", messageID: $m, reason: $r}}'; }  # <message> <reason>
events() { cat >"$CTL/events"; }
gate() { { text m1 "$1"; finish m1 stop; } | events; }  # <text>
ostart() { reset; rm -f "$CTL/claude-runs"; mk frame T-1; osettings "${1:-}"; }  # [more yaml lines]
failed_with() { # <label> <reason>
  assert_exit "$1 exit" "$rc" 1
  assert_eq "$1 parked" "$(ticket_get "$f" parked)/$(ticket_get "$f" actionNeeded)" "frame/fix"
  assert_contains "$1 reason" "$(cat "$f")" "$2"
}

ostart; gate $'STATUS: GATE protocol=1 actionNeeded=answers\nfrom opencode'; go
assert_exit "opencode exit" "$rc" 0; assert_eq "opencode print" "$out" "TICKET $project/T-1 frame: gate"
assert_eq "opencode parked" "$(ticket_get "$f" parked)/$(ticket_get "$f" actionNeeded)" "frame/answers"
assert_contains "opencode output" "$(sec "$f" frame)" "from opencode"
assert_not_contains "opencode: no events in the ticket" "$(cat "$f")" "messageID"
assert_eq "opencode cwd, env, stdin" "$(head -n1 "$CTL/argv")" "cwd=$tmp/wt/T-1 stage=frame file=$inv/frame/T-1.md stdin=0"
assert_eq "opencode argv" "$(dargs)" "run
--standalone
--archived
--auto
--format
json
Load the \`sherpa-frame\` skill with the skill tool and follow it.

Arguments: --unattended \"$inv/frame/T-1.md\""
assert_eq "opencode deny rule" "$(cat "$CTL/config")" \
  '{"permissions":[{"action":"shell","resource":"git push *","effect":"deny"}]}'
[ ! -e "$CTL/claude-runs" ] || { echo "FAIL [agent opencode: claude ran]"; fail=1; }
for stage in analyze implement shape; do
  reset; mk "$stage" T-1; osettings; gate "STATUS: GATE protocol=1"; go
  assert_eq "opencode $stage: print" "$out" "TICKET $project/T-1 $stage: gate"
  assert_contains "opencode $stage: skill" "$(dargs)" "Load the \`sherpa-$stage\` skill"
  assert_contains "opencode $stage: ticket path" "$(dargs)" "Arguments: --unattended \"$inv/$stage/T-1.md\""
done
# tools has no effect
ostart $'tools:\n  - Bash(npm test:*)\n'; gate "STATUS: GATE protocol=1"; go
assert_exit "opencode tools exit" "$rc" 0
assert_not_contains "opencode tools unused" "$(cat "$CTL/argv" "$CTL/config")" "npm test"

# only the last message counts, and only when it ended with stop
ostart; { echo "not json"; echo '"a string"'; echo '{"type":"error","part":"x"}'
  text m1 $'STATUS: DONE protocol=1\ninterim'; finish m1 stop; echo '{"type":"background_wait"}'
  text m2 "STATUS: GATE protocol=1"; text m2 "last words"; finish m2 stop; echo "not json either"; } | events; go
assert_eq "interim ignored" "$out" "TICKET $project/T-1 frame: gate"
assert_contains "all texts of the last message" "$(sec "$f" frame)" "last words"
assert_not_contains "interim text dropped" "$(cat "$f")" "interim"
ostart; { text m1 "STATUS: GATE protocol=1"; finish m1 stop; finish m2 stop; } | events; go
failed_with "last message without text" "no STATUS line in the output"
assert_contains "events shown" "$(cat "$f")" "last opencode events:"
for reason in tool-calls length; do
  ostart; { text m1 "STATUS: GATE protocol=1"; finish m1 "$reason"; } | events; go
  failed_with "ended by $reason" "no STATUS line in the output"
done
ostart; { text m1 "STATUS: GATE protocol=1"; finish m1 stop; text m2 "cut off"; } | events; go
failed_with "last message unfinished" "no STATUS line in the output"
ostart; printf 'STATUS: GATE protocol=1\nplain words\n' | events; go
failed_with "no JSON at all" "no STATUS line in the output"
assert_not_contains "no JSON: no gate section" "$(cat "$f")" "sherpa:frame"
ostart; : | events; go; failed_with "no output" "no STATUS line in the output"
assert_not_contains "no events to show" "$(cat "$f")" "last opencode events:"

# more output than the size limit: the STATUS line at the end is still found
ostart; { text m1 "$(printf 'x%.0s' {1..5000})"; finish m1 tool-calls
  text m2 $'STATUS: GATE protocol=1\nthe end'; finish m2 stop; } | events
SHERPA_MAX_OUTPUT=1000 go; assert_exit "long events exit" "$rc" 0; assert_contains "long events" "$(sec "$f" frame)" "the end"

# a failed run: the code, its stderr and shortened events are in the ticket
ostart; text m1 "$(printf 'y%.0s' {1..5000})" | events; ctl rc 3; go
failed_with "opencode fails" "runner exited with code 3"
assert_contains "stderr kept" "$(cat "$f")" "noise on stderr"
assert_eq "events shortened" "$(grep '"messageID"' "$f" | wc -c | tr -d ' ')" 1001
ostart; gate $'STATUS: GATE protocol=1\nsaid before failing'; ctl rc 1; go
failed_with "a gate and a failure" "runner exited with code 1"
assert_contains "last message kept" "$(cat "$f")" "said before failing"
assert_contains "a failure shows the events" "$(cat "$f")" "last opencode events:"

# a bad agent, or no jq, stops the pass (exit 2) before any ticket, and names the problem
refused() { # <label> <text on stderr>
  assert_exit "$1 exit" "$rc" 2; assert_contains "$1 msg" "$rerr" "$2"
  [ ! -e "$CTL/argv" ] && [ ! -e "$CTL/claude-runs" ] || { echo "FAIL [$1: something ran]"; fail=1; }
  assert_eq "$1: ticket untouched" "$(count "$f" parked)" 0
  assert_eq "$1: still queued" "$(ticket_state "$f" "$project")" queued
}
for bad in codex Claude 'claude*' '"*"' '' '""' null '"null"' 5 false '[opencode]' '[]' '{a: opencode}'; do
  reset; rm -f "$CTL/claude-runs"; mk frame T-1; dsettings "agent: $bad"$'\n'; go
  refused "agent '$bad'" "agent must be claude or opencode"
done
mkdir -p "$tmp/nojq"
for t in bash cat yq git dirname basename mktemp mkdir rm env; do ln -sf "$(command -v "$t")" "$tmp/nojq/$t"; done
ostart; gate "STATUS: GATE protocol=1"
out=$(PATH="$tmp/bin:$tmp/nojq" bash "$here/run.sh" "$project" 2>"$tmp/rerr" </dev/null); rc=$?; rerr=$(cat "$tmp/rerr")
refused "no jq" "agent: opencode needs jq"

# claude named, and a runner that wins over `agent`
reset; mk frame T-1; dsettings $'agent: claude\n'; go
assert_exit "agent claude exit" "$rc" 0; assert_eq "agent: claude" "$(dargs | tail -n1)" "$base"
for agent in codex opencode; do
  reset; mk frame T-1; settings "bash $tmp/runner.sh"; printf 'agent: %s\n' "$agent" >>"$conf"
  ctl out $'STATUS: GATE protocol=1\nplain runner text\n'; go
  assert_exit "runner over agent $agent" "$rc" 0; assert_eq "runner ran, agent $agent" "$(runs)" 1
  assert_contains "runner output is not read as events" "$(sec "$f" frame)" "plain runner text"
done
settings "bash $tmp/runner.sh"

# --- source: files are sourced before the runner (not before the default command); stdout stays out of STATUS
srcf="$tmp/run-src.sh"
printf 'myrun() { echo "STATUS: GATE protocol=1"; echo "via fn $TICKET_STAGE $SEQ"; }\nSEQ=a\necho "STATUS: FAILED protocol=1"\n' >"$srcf"
printf 'SEQ+=b\n' >"$tmp/run-src2.sh"
sset() { settings "$1"; printf '%s\n' "$2" >>"$conf"; }  # <runner> <source yaml lines>
reset; mk frame T-1; sset myrun "source:
  - $srcf
  - $tmp/run-src2.sh"; go
assert_exit "source runner exit" "$rc" 0; assert_eq "source runner print" "$out" "TICKET $project/T-1 frame: gate"
assert_contains "source runner: fn and order" "$(cat "$inv/frame/T-1.md")" "via fn frame ab"
assert_not_contains "source stdout not parsed" "$(cat "$inv/frame/T-1.md")" "STATUS"
reset; mk frame T-1; sset myrun "source: '$tmp/dir with \$(touch $tmp/pwned6)/x.sh'"; mkdir -p "$tmp/dir with \$(touch $tmp/pwned6)"
printf 'SEQ=odd\nmyrun() { echo "STATUS: GATE protocol=1"; echo "$SEQ"; }\n' >"$tmp/dir with \$(touch $tmp/pwned6)/x.sh"; go
assert_contains "source path literal" "$(cat "$inv/frame/T-1.md")" "odd"
[ ! -e "$tmp/pwned6" ] || { echo "FAIL [source path was run]"; fail=1; }
reset; mk frame T-1; sset myrun "source: $tmp/missing-src.sh"; go
assert_exit "source missing exit" "$rc" 1; assert_contains "source missing names the file" "$(cat "$inv/frame/T-1.md")" "settings.yaml: source $tmp/missing-src.sh failed"
assert_eq "source missing: ticket parked fix" "$(ticket_get "$inv/frame/T-1.md" actionNeeded)" "fix"
reset; mk frame T-1; sset myrun "source: [{a: b}]"; go
assert_exit "source bad shape exit" "$rc" 1; assert_contains "source bad shape msg" "$(cat "$inv/frame/T-1.md")" "source must be a file or a list of files"
reset; mk frame T-1; dsettings "source: $tmp/missing-src.sh
"; go
assert_exit "default ignores source exit" "$rc" 0; assert_eq "default ignores source" "$(count "$CTL/claude-runs" ran)" 1
settings "bash $tmp/runner.sh"

# --- progress lines on stderr
# the last pass's stderr with the times and the seconds taken out; any other line stays as it is
said() { sed -E -e 's/^[0-9]{2}:[0-9]{2}:[0-9]{2} p: /p: /' -e 's/(finished|failed) after [0-9]+s/\1 after Ns/' "$tmp/rerr"; }
ran() { # <id> <stage> <how it ended> <failed count>: all a pass with that one ticket says
  printf 'p: looking for queued tickets\n\np: %s: picked up for %s\np: %s: %s running in %s\np: %s: %s %s\n\np: pass finished: 1 run, %s failed' \
    "$1" "$2" "$1" "$2" "$tmp/wt/$1" "$1" "$2" "$3" "$4"
}

reset; mk implement T-1; ctl out $'STATUS: GATE protocol=1\nx\n'; go
assert_eq "log gate" "$(said)" "$(ran T-1 implement 'finished after Ns, waiting on you (review)' 0)"
assert_eq "log gate: stdout" "$out" "TICKET $project/T-1 implement: gate"
assert_exit "log gate: exit" "$rc" 0
reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1 actionNeeded=answers\nx\n'; go
assert_eq "log gate: runner's action" "$(said)" "$(ran T-1 frame 'finished after Ns, waiting on you (answers)' 0)"
reset; mk analyze T-1; ctl out $'STATUS: DONE protocol=1\nx\n'; go
assert_eq "log done" "$(said)" "$(ran T-1 analyze 'finished after Ns, done' 0)"
# a DONE that becomes a gate names the action the ticket got
reset; mk shape T-1; ctl out $'STATUS: DONE protocol=1\nx\n'; go
assert_eq "log done as gate" "$(said)" "$(ran T-1 shape "finished after Ns, waiting on you ($(ticket_get "$inv/shape/T-1.md" actionNeeded))" 0)"

reset; mk frame T-1; ctl rc 3; go
assert_eq "log failed" "$(said)" "$(ran T-1 frame 'failed after Ns: runner exited with code 3' 1)"
assert_eq "log failed: stdout" "$out" "TICKET $project/T-1 frame: failed"
assert_exit "log failed: exit" "$rc" 1
reset; mk frame T-1; ctl out $'STATUS: FAILED protocol=1\nbad\n'; go
assert_eq "log failed, no reason" "$(said)" "$(ran T-1 frame 'failed after Ns' 1)"
# the backend turns a gate into failed: the line follows the final result
reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1\nx\n'; ctl hook 'rm "$TICKET_FILE"'; go
assert_contains "log failed by the backend" "$(said)" $'p: T-1: frame failed after Ns\n\np: pass finished: 1 run, 1 failed'
reset; mk analyze T-1; mk frame T-2; ctl rc 3; go
assert_contains "log: failures counted" "$(said)" "p: pass finished: 2 run, 2 failed"
assert_exit "log: two failures exit" "$rc" 1

# the agent's words cannot drive the terminal: ESC, BEL, CR, DEL and a UTF-8 CSI, also one that
# only forms once the bytes between its two halves are gone
reset; mk frame T-1
ctl out $'STATUS: \e]0;x\a\e[2J\rred\x7f \xc2\x9b31m \xc2\e\x9b \xc2\xc2\x80\x9b caf\xc3\xa9 \xe2\x80\x94 \\e[0m\n'; go
assert_eq "log: control characters removed" "$(said)" \
  "$(ran T-1 frame $'failed after Ns: unreadable STATUS line: STATUS: ]0;x[2Jred 31m   caf\xc3\xa9 \xe2\x80\x94 \\e[0m' 1)"
# a very long line is cut to one short line, never inside a character; the ticket keeps all of it
accents=$(yes é | head -n 100000 | tr -d '\n')
for pad in '' x; do  # one of the two puts the cut inside a two-byte character
  reset; mk frame T-1; ctl out "STATUS: $pad${accents}TAILEND"$'\n'; go
  line=$(grep ' failed after ' "$tmp/rerr")
  assert_eq "log long$pad: lines" "$(wc -l <"$tmp/rerr" | tr -d ' ')" 7
  assert_contains "log long$pad: start kept" "$line" "unreadable STATUS line: STATUS: ${pad}éé"
  [[ $line == *é... ]] || { echo "FAIL [log long$pad: cut and marked]"; fail=1; }
  n=$(printf '%s' "$line" | wc -c)
  [ "$n" -gt 480 ] && [ "$n" -le 520 ] || { echo "FAIL [log long$pad: length $n]"; fail=1; }
  printf '%s' "$line" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1 || { echo "FAIL [log long$pad: broken UTF-8]"; fail=1; }
  assert_contains "log long$pad: the ticket has it all" "$(sec "$inv/frame/T-1.md" last-run)" "${accents}TAILEND"
done
# no title and no body text, whatever happens to the ticket
reset; mk frame T-1; mk shape T-2; ctl out $'STATUS: GATE protocol=1\nagent words\n'; ctl rc.T-2 1; go
assert_not_contains "log: no title" "$rerr" "Title"
assert_not_contains "log: no body" "$rerr" "body words"
assert_not_contains "log: no output" "$rerr" "agent words"
assert_eq "log: every line is stamped or empty" "$(grep -cvE '^([0-9]{2}:[0-9]{2}:[0-9]{2} p: .*)?$' "$tmp/rerr")" 0
assert_eq "log: tickets in a row share an empty line" "$(grep -c '^$' "$tmp/rerr")" 3

# both streams in one place: an empty line before and after each ticket's group, one between two
reset; mk implement T-1; mk frame T-2; ctl out $'STATUS: GATE protocol=1\nx\n'
bash "$here/run.sh" "$project" >"$tmp/rerr" 2>&1
assert_eq "log: two tickets, one stream" "$(said)" "p: looking for queued tickets

p: T-1: picked up for implement
p: T-1: implement running in $tmp/wt/T-1
p: T-1: implement finished after Ns, waiting on you (review)
TICKET $project/T-1 implement: gate

p: T-2: picked up for frame
p: T-2: frame running in $tmp/wt/T-2
p: T-2: frame finished after Ns, waiting on you (approval)
TICKET $project/T-2 frame: gate

p: pass finished: 2 run, 0 failed"
# and stdout holds the TICKET lines only, byte for byte
reset; mk implement T-1; mk frame T-2; ctl out $'STATUS: GATE protocol=1\nx\n'
bash "$here/run.sh" "$project" >"$tmp/stdout" 2>/dev/null
printf 'TICKET %s/T-1 implement: gate\nTICKET %s/T-2 frame: gate\n' "$project" "$project" | cmp -s - "$tmp/stdout" ||
  { echo "FAIL [log: stdout bytes]: $(cat "$tmp/stdout")"; fail=1; }

reset; go
assert_eq "log: empty board" "$(said)" $'p: looking for queued tickets\np: nothing queued'
assert_eq "log: empty board stdout" "$out" ""
assert_exit "log: empty board exit" "$rc" 0
reset; mk frame T-1 frame answers; mk backlog T-2; go
assert_eq "log: nothing queued" "$(said)" $'p: looking for queued tickets\np: nothing queued'

reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1\nx\n'; settings "bash $tmp/runner.sh" "exit 1"; rm -rf "$tmp/wt"; go
assert_eq "log: no worktree" "$(said)" \
  $'p: looking for queued tickets\n\np: T-1: picked up for frame\np: T-1: frame failed after Ns: worktree: could not be prepared\n\np: pass finished: 1 run, 1 failed'
settings "bash $tmp/runner.sh"

# a closed or broken stderr never fails a pass
reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1\nx\n'
out=$(bash "$here/run.sh" "$project" 2>&-); rc=$?
assert_eq "log: closed stderr" "$rc|$out" "0|TICKET $project/T-1 frame: gate"
reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1\nx\n'
exec 3> >(:); wait $!
out=$(bash "$here/run.sh" "$project" 2>&3); rc=$?
exec 3>&-
assert_eq "log: broken stderr" "$rc|$out" "0|TICKET $project/T-1 frame: gate"

# the duration counts from pickup to finish
reset; mk frame T-1; ctl out $'STATUS: GATE protocol=1\nx\n'; ctl hook 'sleep 1'; go
[[ $rerr =~ "finished after "[1-9]s ]] || { echo "FAIL [log: duration]: $rerr"; fail=1; }
eval "$(sed -n '/^run_took()/,/^}/p' "$here/run.sh")"
for pair in 0:0s 12:12s 59:59s 60:1m00s 1764:29m24s 3599:59m59s 3600:1h00m 3725:1h02m; do
  assert_eq "duration ${pair%:*}" "$(run_took "${pair%:*}" 2>&1)" "${pair#*:}"
done

# a backend that skips a ticket, or gives a reason of more than one line (a copy of the scripts)
cp -R "$here/.." "$tmp/copy"
cat >"$tmp/copy/inventory/backends/local/backend.sh" <<'FAKE'
backend_refresh() { echo refreshing >&2; }
backend_begin() { [ "$1" != T-1 ] || { echo "fake: T-1 is not mine" >&2; return 1; }; }
backend_worktree() { BACKEND_WHY=$'first\e[31m line\nsecond line'; return 1; }
backend_finish() { echo "$3"; }
backend_interrupt() { :; }
FAKE
copied() { out=$(bash "$tmp/copy/inventory/run.sh" "$project" 2>"$tmp/rerr"); rc=$?; }
reset; mk frame T-1; copied
assert_eq "log: all skipped" "$(said)" \
  $'p: looking for queued tickets\nrefreshing\nfake: T-1 is not mine\np: T-1: skipped for frame\np: pass finished: 0 run, 0 failed'
assert_eq "log: all skipped, stdout and exit" "$rc|$out" "0|"
reset; mk frame T-1; mk frame T-2; copied
assert_contains "log: skip, then a one-line reason" "$(said)" \
  $'p: T-1: skipped for frame\n\np: T-2: picked up for frame\np: T-2: frame failed after Ns: first[31m line\n\np: pass finished: 1 run, 1 failed'

# --- setup errors
bash "$here/run.sh" nope >/dev/null 2>&1; assert_exit "unknown project" $? 1
bash "$here/run.sh" >/dev/null 2>&1; assert_exit "no args" $? 2

[ "$fail" -eq 0 ] && echo "PASS: all run cases" || { echo FAILED; exit 1; }
