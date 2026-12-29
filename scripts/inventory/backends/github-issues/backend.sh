#!/usr/bin/env bash
# Usage: source scripts/inventory/backends/github-issues/backend.sh   (backend_load does it)
# The GitHub board: the issues are the storage, the ticket files are copies. The contract of the five
# functions is in ../../backend.sh. Both kinds of GitHub board run this: a label board, where stage
# labels set the stage, and a GitHub project board (../github-projects), where the card's column does.
# Input:  scripts/lib/inventory.sh sourced; BACKEND_PROJECT, BACKEND_DIR, BACKEND_REPOSITORY and
#   BACKEND_GITHUB_PROJECT_URL (empty on a label board). Needs gh (on a project with the read:project
#   scope), git, yq, awk, ps.
# Output: refresh settles this machine's dead runs, then fetches every copy; begin claims the issue;
#   worktree and finish move the ticket branch through the code's `origin`; finish posts the result.
#   <project dir>/claims/<id> holds "<claim sha> <process group> <stage>" while the claim may be
#   ours; <project dir>/<id>.last-run.txt keeps the last output.
# Exit:   refresh: 0, or 1 when the issues cannot be read (a run that cannot be settled keeps its
#   claim and record, is named on stderr and does not fail it). begin: 0 run it, 1 skip. worktree:
#   0, or non-zero with BACKEND_WHY. finish, interrupt: 0.
#
# Order of writes ([local], the rest go to GitHub or origin):
#   begin      [record] claim, -waiting, +running
#   finish     [last-run.txt] push branch, comments 1..k, then close and -labels (done) or +waiting
#              -running, drop claim, [forget record]
#   interrupt  (finish not started) push branch, -running, drop claim, [forget record]
#   recovery   result posted: the label steps left. Else: push branch; -waiting, notice, +waiting
#              -running. Then drop claim, [forget record]
#              The issue no longer waits for the stage (paused, or moved on): push branch, -running;
#              no notice and no park. Closed or opted out: -running alone, no push.
# On a GitHub project board no card's Status is ever written. A card a writer moved to Backlog or
# Done during a run is opted out, as above. A card that is `ignored` (trust.sh: a bot's or a
# non-writer's move, archived, no Status and so on) on an open issue must not lose the run: finish and
# recovery treat the issue as still in the run's stage, so the result (or the notice) is posted and
# sherpa:waiting added, also for a done run, which then does not close the issue. A closed issue stays
# closed or opted out, whatever its card says. begin skips an ignored card: it starts no run.
# A push can take as long as the pre-push hook does, so finish and recovery check the claim before
# it and again after it, and write nothing on the issue once it is lost or cannot be read.
# A crash between two writes, and the rule that finishes it on a later pass. Recovery acts on a
# claim that is still ours, once no process of the run's group is left:
#   record | claim           claim not ours: forget the record, the issue is still queued
#   claim .. comment k       (-waiting, +running, push, parts 1..k-1) the issue still waits for the
#                            stage: notice and park; else push, -running
#   comment k .. -running    publish_finish(claim sha)
#   -running | drop claim    publish_finish again, which changes nothing; drop
#   drop claim | record      claim not ours: forget the record
#   inside recovery          push and -waiting repeat; after the notice, publish_finish(notice run)
#                            finds it, so there is one notice; after the park as above

declare -g _github_issues_here
_github_issues_here=$(dirname "${BASH_SOURCE[0]}")
source "$_github_issues_here/publish-results.sh"
source "$_github_issues_here/sync-branch.sh"

# interrupt runs inside whatever function the signal found, and sees its locals: so no function may
# declare one of these names
declare -g _github_issues_held_head= _github_issues_held_fail= _github_issues_held_running= \
  _github_issues_held_finishing= _github_issues_result= _github_issues_repo=

_github_issues_label() { # <n> <add|remove> <label>: 1 with a line on stderr when GitHub refused
  local n=$1 host=${BACKEND_REPOSITORY#https://} slug=${BACKEND_REPOSITORY#https://*/} tmp rc=0
  host=${host%%/*}
  tmp=$(mktemp -d) || return 1
  if [ "$2" = add ]; then
    _github_issues_publish_write "add the label $3" POST "issues/$n/labels" -f "labels[]=$3" || rc=1
  else _github_issues_publish_unlabel "$3" || rc=1; fi
  rm -rf "$tmp"
  return "$rc"
}

_github_issues_release() { # <id>: drops our claim, then forgets it; a failed drop keeps the record
  local record=$BACKEND_DIR/claims/$1 sha rest
  read -r sha rest <"$record" &&
    github_issues_claim_drop "$BACKEND_REPOSITORY" "${1##*-}" "$sha" && rm -f "$record"
}

_github_issues_repository() { # <id>: sets _github_issues_repo to the code checkout
  local conf=$BACKEND_DIR/settings.yaml
  # as ensure-worktree.sh finds it
  _github_issues_repo=$(source_cmd "$conf" "$1" true &&
    resolve_location "$conf" repository "$1" "$HOME" && printf '%s\n' "$LOCATION") &&
    [ -d "$_github_issues_repo" ] ||
    { GITHUB_ISSUES_BRANCH_ERR="The code checkout could not be found, so nothing was pushed."; return 1; }
}

# pushes what an unfinished run committed; 1 with the reason in GITHUB_ISSUES_BRANCH_ERR
_github_issues_push_left() { # <id>
  _github_issues_repository "$1" || return 1
  # a run that ended before its worktree was made has no branch here
  _github_issues_branch_git "$_github_issues_repo" rev-parse -q --verify "refs/heads/$1" >/dev/null ||
    return 0
  github_issues_branch_out "$_github_issues_repo" "$1"
}

# 0 while <process group> has a process besides this one, its parents and its children. A wrapper
# that runs one pass after another can give them all one group.
_github_issues_run_alive() { # <process group>
  local table
  table=$(ps -A -o pid= -o ppid= -o pgid=) || return 0 # cannot tell, so leave the claim
  awk -v group="$1" -v me="$$" '
    { parent[$1] = $2; pgrp[$1] = $3 }
    END {
      for (p = me; p in parent && !(p in own); p = parent[p]) own[p] = 1
      for (p in pgrp) {
        if (pgrp[p] != group || p in own) continue
        for (q = p; q in parent && q != me && q != parent[q]; q = parent[q]);
        if (q != me) exit 0
      }
      exit 1
    }' <<<"$table"
}

# 0 while the claim of <id> is still ours; 1 it was released, and its record is forgotten; 2 it
# cannot be read
_github_issues_still_ours() { # <id>
  local record=$BACKEND_DIR/claims/$1 rc=0
  github_issues_claim_holds "$BACKEND_REPOSITORY" "${1##*-}" "$record" || rc=$?
  [ "$rc" != 1 ] || rm -f "$record"
  return "$rc"
}

# A notice about a claim is posted under a run made from the claim's, so a second try finds it
_github_issues_notice_run() { tr 0123456789abcdef 123456789abcdef0 <<<"$1"; } # <claim sha>

# Settles a run of ours that never finished; 1 when it has to be tried again, with the caller's
# reason set.
_github_issues_recover() { # <record>
  local record=$1 id=${1##*/} dir url prefix github_project_url n sha pgid stage notice run file why lost= rc=0
  _github_issues_fetch_project "$BACKEND_PROJECT"
  # a record from the issues repo the settings named before is left alone
  [[ $id == "$prefix"* ]] || return 0
  n=${id#"$prefix"}
  reason="its claim cannot be read"
  _github_issues_still_ours "$id" || { [ $? = 1 ]; return; }
  read -r sha pgid stage <"$record"
  ! _github_issues_run_alive "$pgid" ||
    { echo "github-issues: the run of $id may still have processes in group $pgid, so its claim stays" >&2; return 0; }

  notice=$(_github_issues_notice_run "$sha")
  for run in "$sha" "$notice"; do
    reason="the result on the issue cannot be read or finished"
    rc=0; github_issues_publish_finish "$BACKEND_PROJECT" "$n" "$run" || rc=$?
    [ "$rc" != 0 ] ||
      { reason="its claim cannot be dropped"; _github_issues_release "$id"; return; }
    [ "$rc" = 2 ] || return 1
  done

  reason="the issue cannot be read"
  github_issues_fetch_one "$BACKEND_PROJECT" "$n" "$stage" || return 1
  # while the issue is a ticket the commits go out: its next stage may run on another machine
  if ticket_find "$BACKEND_PROJECT" "$id" >/dev/null; then
    _github_issues_push_left "$id" || lost=${GITHUB_ISSUES_BRANCH_ERR%.}
    reason="its claim cannot be read"
    _github_issues_still_ours "$id" || { [ $? = 1 ]; return; }
  fi
  file=$dir/$stage/$id.md
  if [ -f "$file" ] && [ -z "$(ticket_get "$file" actionNeeded)" ]; then
    why="the loop stopped during this run${lost:+. $lost}"
    reason="the notice cannot be posted"
    # a sherpa:waiting left from before the run would keep the park from counting
    _github_issues_label "$n" remove sherpa:waiting &&
      github_issues_publish "$BACKEND_PROJECT" "$n" "$stage" failed fix /dev/null "$why" "" "$notice" ||
      return 1
  else
    # nothing is posted here, so a push that failed would lose the code without a word
    [ -z "$lost" ] || { reason=$lost; return 1; }
    reason="sherpa:running cannot be removed"
    _github_issues_label "$n" remove sherpa:running || return 1
  fi
  reason="its claim cannot be dropped"
  _github_issues_release "$id"
}

backend_refresh() {
  local record reason=
  for record in "$BACKEND_DIR"/claims/*; do
    # one run that cannot be settled does not stop the others: its claim keeps its issue from running
    [ ! -f "$record" ] || _github_issues_recover "$record" ||
      echo "github-issues: the run of ${record##*/} is not settled yet: $reason" >&2
  done
  github_issues_fetch_all "$BACKEND_PROJECT" && return 0
  # run.sh rebuilds the board only when the pass goes on, and an old one must not stay
  bash "$_github_issues_here/../../build-board.sh" "$BACKEND_PROJECT" >/dev/null
  return 1
}

backend_begin() {  # <id> <stage>
  local id=$1 stage=$2 dir url prefix github_project_url n
  _github_issues_held_head= _github_issues_held_fail=
  _github_issues_held_running= _github_issues_held_finishing=
  _github_issues_fetch_project "$BACKEND_PROJECT"
  # an own ticket, or a copy from the issues repo the settings named before
  [[ $id == "$prefix"* ]] ||
    { echo "github-issues: skipped, not a ticket of $url: $id" >&2; return 1; }
  n=${id#"$prefix"}
  mkdir -p "$dir/claims" || return 1
  github_issues_claim_take "$url" "$n" "$stage" "$dir/claims/$id" || return 1
  # the list may be old: ask again, now that no other machine can change the answer
  github_issues_is_queued "$BACKEND_PROJECT" "$n" "$stage" ||
    { _github_issues_release "$id"; return 1; }
  if _github_issues_label "$n" remove sherpa:waiting; then
    _github_issues_held_running=1
    _github_issues_label "$n" add sherpa:running
  else _github_issues_held_fail="the sherpa:waiting label could not be removed"; fi
  return 0
}

backend_worktree() {  # <id> <worktree>
  local code
  [ -z "$_github_issues_held_fail" ] || { BACKEND_WHY=$_github_issues_held_fail; return 1; }
  code=$(ticket_get "$(ticket_find "$BACKEND_PROJECT" "$1")" code)
  github_issues_branch_in "$2" "$1" "$code" ||
    { BACKEND_WHY=${GITHUB_ISSUES_BRANCH_ERR%.}; return 1; }
  # set only when the run may start: finish pushes the branch only then
  _github_issues_held_head=$(_github_issues_branch_git "$2" rev-parse HEAD)
}

# Pushes the run's commits and sets the caller's code to the commit origin's ticket branch holds,
# or "". 1 with the reason in GITHUB_ISSUES_BRANCH_ERR.
_github_issues_sync_out() { # <id> <worktree>
  local head
  _github_issues_repository "$1" && github_issues_branch_on "$2" "$1" &&
    github_issues_branch_out "$_github_issues_repo" "$1" &&
    head=$(_github_issues_branch_git "$2" rev-parse HEAD) &&
    _github_issues_branch_read "$2" "$1" || return 1
  # a recorded commit that origin lacks would stop every machine, so ask origin
  if [ -n "$_github_issues_branch_remote" ] &&
    _github_issues_branch_has "$2" "$head" "$_github_issues_branch_remote"; then
    code=$head
  elif [ "$head" != "$_github_issues_held_head" ]; then
    GITHUB_ISSUES_BRANCH_ERR="The run's commits did not reach the ticket's branch on origin. Check the branch in the worktree and push it by hand, then run the stage again."
    return 1
  fi
}

_github_issues_keep() { # <id> <body-file> <reason>
  echo "run: $BACKEND_PROJECT/$1: $3; output kept in $(ticket_save_lost "$BACKEND_PROJECT" "$1" "$2")"
}

# finish asks before the push and again after it: 1 keeps the output, and nothing is to be posted
_github_issues_may_post() { # <id> <body-file>
  _github_issues_still_ours "$1" && return 0
  _github_issues_keep "$1" "$2" "the claim on issue #${1##*-} is lost or cannot be read, so nothing was posted"
  github_issues_fetch_one "$BACKEND_PROJECT" "${1##*-}"
  return 1
}

# backend_finish, with set -e on. Sets _github_issues_result.
_github_issues_finish() { # <id> <stage> <kind> <action> <body> <why> <worktree>
  local id=$1 stage=$2 kind=$3 action=$4 body=$5 why=$6 wt=$7 record=$BACKEND_DIR/claims/$1
  local n=${1##*-} sha rest code= res ignored= unread="issue #${1##*-} cannot be read, so nothing was posted"
  _github_issues_held_finishing=1
  # publish would cut the whole reason down to these words, and drop what is added to it below
  [[ $why != "unreadable STATUS line:"* ]] || why="unreadable STATUS line"
  # whatever happens next, the output stays on this machine
  cp "$body" "$BACKEND_DIR/$id.last-run.txt" || true

  _github_issues_may_post "$id" "$body" || return 0
  read -r sha rest <"$record"

  if [ -n "$_github_issues_held_head" ] && ! _github_issues_sync_out "$id" "$wt"; then
    kind=failed why=${why:+$why. }${GITHUB_ISSUES_BRANCH_ERR%.}
  fi
  _github_issues_may_post "$id" "$body" || return 0
  # ticket_cap's last line: a cut output must never become a result that a later stage reads
  if [ -z "$why" ] &&
    [[ $(tail -n 1 "$body") =~ ^\[truncated:\ output\ was\ over\ [0-9]+\ bytes\]$ ]]; then
    kind=failed why="the output was too long and was cut"
  fi

  github_issues_fetch_one "$BACKEND_PROJECT" "$n" ||
    { _github_issues_keep "$id" "$body" "$unread"; return 0; }
  # no copy on a project board: an ignored card gets one in the run's stage, on request
  if [ -n "$BACKEND_GITHUB_PROJECT_URL" ] && ! ticket_find "$BACKEND_PROJECT" "$id" >/dev/null; then
    ignored=yes
    github_issues_fetch_one "$BACKEND_PROJECT" "$n" "$stage" ||
      { _github_issues_keep "$id" "$body" "$unread"; return 0; }
  fi
  if ! ticket_find "$BACKEND_PROJECT" "$id" >/dev/null; then
    _github_issues_keep "$id" "$body" "issue #$n was closed or opted out during the run, so nothing was posted"
    _github_issues_label "$n" remove sherpa:running && _github_issues_release "$id" || true
    return 0
  fi
  # with sherpa:waiting still on the issue, the park after publishing would not count
  [ -z "$_github_issues_held_fail" ] || _github_issues_label "$n" remove sherpa:waiting ||
    { _github_issues_keep "$id" "$body" "$_github_issues_held_fail, so nothing was posted"; return 0; }

  # closing is not for a run whose card does not count: a person has to look first
  [ -z "$ignored" ] || [ "$kind" != done ] || kind=gate
  res=$(ticket_apply_result "$BACKEND_PROJECT" "$id" "$stage" "$kind" "$action" "$body") &&
    github_issues_publish "$BACKEND_PROJECT" "$n" "$stage" "$res" "$action" "$body" "$why" "$code" "$sha" ||
    { _github_issues_keep "$id" "$body" "the result could not be written; a later pass settles issue #$n"; return 0; }
  _github_issues_result=$res
  _github_issues_release "$id" || true
  github_issues_fetch_one "$BACKEND_PROJECT" "$n" || true
}

backend_finish() {  # <id> <stage> <kind> <action> <body> <why> <worktree>
  _github_issues_result=failed
  _github_issues_finish "$@" >&2
  echo "$_github_issues_result"
}

backend_interrupt() {  # <id> <stage>
  local id=$1 record=$BACKEND_DIR/claims/$1 sha pgid rest i
  # a finish that started is never undone: the claim stays, and the next refresh settles it
  [ -z "$_github_issues_held_finishing" ] || return 0
  github_issues_claim_holds "$BACKEND_REPOSITORY" "${id##*-}" "$record" || return 0
  read -r sha pgid rest <"$record" || return 0
  # the signal reached the agent's helpers too: give them a moment to end
  for ((i = 0; i < 50; i++)); do
    _github_issues_run_alive "$pgid" || break
    sleep 0.1
  done
  ! _github_issues_run_alive "$pgid" ||
    { echo "github-issues: the run of $id may still have processes in group $pgid, so its claim stays" >&2; return 0; }
  _github_issues_push_left "$id" || echo "github-issues: $id: $GITHUB_ISSUES_BRANCH_ERR" >&2
  _github_issues_still_ours "$id" || return 0
  [ -z "$_github_issues_held_running" ] ||
    _github_issues_label "${id##*-}" remove sherpa:running || true
  _github_issues_release "$id" || true
}
