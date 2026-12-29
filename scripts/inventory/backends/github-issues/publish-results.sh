#!/usr/bin/env bash
# Usage: source scripts/inventory/backends/github-issues/publish-results.sh
#   github_issues_publish <project> <n> <stage> <done|gate|failed> <action> <body-file> <why> <code-sha> <run>
#   github_issues_publish_finish <project> <n> <run>
# Posts one finished run on its issue, then moves the labels. Call both only while holding the claim.
# Input:  <inventory_dir>/<project>/settings.yaml as for fetch-tickets.sh. <stage> is
#   frame|shape|implement|analyze; <action> is one of ACTION_VALUES (a failed run is always `fix`);
#   <code-sha> is the run's last commit, "" or - for none; <run> is the claim sha. Needs gh, git, yq.
# Output: new comments, never edits, in the layout fetch-tickets.sh reads, each at most
#   GITHUB_ISSUES_PART_BYTES bytes. The text is <body-file> with LF line ends, split at line ends; a
#   longer line is cut between UTF-8 characters. The last comment ends by saying what to do next.
#   An empty <why> posts <body-file> as it is, also for a failure the agent reported. A non-empty
#   <why> is a failure the loop found: <body-file> is never read, and only the stage and the first
#   line of <why> are posted (without the line itself for an unreadable STATUS line).
#   Then: gate or failed adds sherpa:waiting and removes sherpa:running; done closes the issue and
#   removes the GITHUB_ISSUES_LABELS. Failures print one line on stderr.
#   What to do next names stage labels, or, on a GitHub project board (backend.project), the column
#   to move the card to. Answers and retries say to remove sherpa:waiting on both. No card is moved.
#   A project board adds what to do when the card was moved during the run: after a gate or a failure,
#   to move it out of its column and back in; after a done run, to close an issue that stays open.
#   publish_finish reads the run's result back from GitHub and does the label and close steps that
#   are left. It does not undo a maintainer: after a later stage label, or on an open issue with no
#   stage label, it only removes sherpa:running; an issue a writer reopened is parked, not closed;
#   it parks no closed issue, and after sherpa:waiting was set once it does not set it again. On a
#   project board the card stands for the stage label: a card a writer moved to Backlog or Done is
#   opted out, and an open issue whose card is `ignored` (trust.sh) is parked, never closed.
# Exit:   publish: 0 all written; 1 a bad argument, or a write failed and nothing after it was tried.
#   publish_finish: 0 finished; 1 a write failed; 2 the run's result is not fully posted, nothing
#   written; 3 the issue could not be read (or a bad argument), nothing written.
#   Sourced only; never run directly. Safe under set -euo pipefail.

_github_issues_publish_here=$(dirname "${BASH_SOURCE[0]}")
source "$_github_issues_publish_here/fetch-tickets.sh"
source "$_github_issues_publish_here/setup.sh"

GITHUB_ISSUES_PART_BYTES=60000 # GitHub refuses a comment over 65536 characters
# the last footer line of a done run: fetch never reads the footer, publish_finish does
_GITHUB_ISSUES_PUBLISH_CLOSE='<!-- sherpa:then close -->'

# Writes <out-prefix>1 to <out-prefix>k, each at most <max> bytes, and prints k.
_github_issues_publish_split() { # <text-file> <max> <out-prefix>
  local newline=0
  [ ! -s "$1" ] || [ -n "$(tail -c 1 "$1")" ] || newline=1
  # LC_ALL=C: length and substr count bytes. print, not printf: old mawk limits printf to 8192 bytes
  LC_ALL=C awk -v max="$2" -v out="$3" -v newline="$newline" '
    BEGIN { ORS = "" }
    function flush() { k++; print cur > (out k); close(out k); cur = "" }
    function add(s,   cut, b) {
      if (cur != "" && length(cur) + length(s) > max) flush()
      while (length(s) > max) {
        cut = max
        # a UTF-8 character has at most three continuation bytes
        for (b = 0; b < 3 && substr(s, cut + 1, 1) ~ /^[\200-\277]/; b++) cut--
        cur = substr(s, 1, cut); flush(); s = substr(s, cut + 1)
      }
      cur = cur s
    }
    NR > 1 { add(prev "\n") }
    { prev = $0 }
    END { add(prev (newline ? "\n" : "")); if (cur != "" || !k) flush(); print k "\n" }' "$1"
}

# Reads the caller's section, run, action and code.
_github_issues_publish_comment() { # <i> <k> <text-file> <footer>
  printf '<!-- sherpa:result stage=%s run=%s part=%s/%s action=%s code=%s -->\n%s (part %s of %s)\n' \
    "${section%%|*}" "$run" "$1" "$2" "$action" "$code" "${section#*|}" "$1" "$2"
  cat "$3" || return 1
  printf '\n<!-- /sherpa:result -->\n'
  [ -z "$4" ] || printf '%s\n' "$4"
}

# Reads the caller's github_project_url.
_github_issues_publish_footer() { # <done|gate|failed> <action> <stage> <branch>
  local next= accept="close the issue" again='comment and remove the `sherpa:waiting` label'
  local back='replace the stage label with `sherpa:shape`'
  if [ "$1" = done ]; then
    printf 'This was the last stage: sherpa closes the issue.\n'
    # a card that does not count at recovery parks the issue instead
    [ -z "${github_project_url:-}" ] || printf 'If it stays open, close it.\n'
    printf '%s' "$_GITHUB_ISSUES_PUBLISH_CLOSE" # publish_finish reads it as the last line
    return 0
  fi
  case $3 in frame) next=shape ;; shape) next=implement ;; implement) next=analyze ;; esac
  if [ -n "${github_project_url:-}" ]; then
    back='move the card to Shape' accept="move the card to Done, or close the issue"
    [ -z "$next" ] || accept="move the card to ${next^}"
  elif [ -n "$next" ]; then accept="remove the \`sherpa:$3\` label, then add \`sherpa:$next\`"; fi
  # after implement or analyze, a rerun of the same stage would not change the code
  case $3 in implement | analyze) again="comment, then $back" ;; esac
  case $2 in
    answers) printf 'Next: answer in a comment, then remove the `sherpa:waiting` label.' ;;
    fix)
      printf 'Next: fix the cause, then remove the `sherpa:waiting` label to run this stage again.'
      [ "$3" != implement ] || printf ' If part of the work is done, %s instead.' "$back" ;;
    *)
      [ "$2" != review ] || printf 'The code to review is on branch `%s`.\n' "$4"
      printf 'Next: to accept, %s. To ask for changes, %s.' "$accept" "$again" ;;
  esac
  # after such a move the card may not count, or be in that column already: the moves above do nothing
  [ -z "${github_project_url:-}" ] ||
    printf '\nIf the card was moved during this run and nothing starts, move it out of its column and back in.'
}

# Reads the caller's host, slug, n and tmp.
_github_issues_publish_write() { # <what> <method> <path under the repository> [gh field args...]
  gh api --hostname "$host" --method "$2" "repos/$slug/$3" "${@:4}" >/dev/null 2>"$tmp/gh-err" ||
    { echo "github-issues: #$n: cannot $1: $(head -n 1 "$tmp/gh-err")" >&2; return 1; }
}

_github_issues_publish_unlabel() { # <label>: a label that is not there counts as removed
  _github_issues_publish_write "remove the label $1" DELETE "issues/$n/labels/$1" 2>"$tmp/why" ||
    grep -q 'HTTP 404' "$tmp/gh-err" || { cat "$tmp/why" >&2; return 1; }
}

_github_issues_publish_close() {
  local label
  _github_issues_publish_write "close the issue" PATCH "issues/$n" -f state=closed -f state_reason=completed ||
    return 1
  for label in "${GITHUB_ISSUES_LABELS[@]}"; do _github_issues_publish_unlabel "$label" || return 1; done
}

_github_issues_publish_park() { # <yes|no: add sherpa:waiting>
  [ "$1" = no ] ||
    _github_issues_publish_write "add the label sherpa:waiting" POST "issues/$n/labels" \
      -f 'labels[]=sherpa:waiting' || return 1
  _github_issues_publish_unlabel sherpa:running
}

github_issues_publish() {
  ( n=$2 stage=$3 kind=$4 action=$5 body=$6 why=$7 code=${8:--} run=$9
    _github_issues_fetch_project "$1" || exit 1
    [[ $n =~ ^[1-9][0-9]*$ && $stage =~ ^(frame|shape|implement|analyze)$ && $kind =~ ^(done|gate|failed)$ &&
      $action =~ ^(answers|approval|review|decision|fix)$ && $code =~ ^(-|[0-9a-f]{40}([0-9a-f]{24})?)$ &&
      $run =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || { echo "github-issues: cannot publish: bad argument" >&2; exit 1; }
    host=${url#https://}; host=${host%%/*}; slug=${url#https://*/}
    tmp=$(mktemp -d) || exit 1
    trap 'rm -rf "$tmp"' EXIT
    if [ -n "$why" ]; then
      kind=failed why=${why%%$'\n'*}
      # the line is the agent's own text and may hold anything
      [[ $why != "unreadable STATUS line:"* ]] || why="unreadable STATUS line"
      printf 'sherpa could not finish the %s stage: %s; the full log stays on the machine that ran it.\n' \
        "$stage" "$why" >"$tmp/text" || exit 1
    else
      # fetch reads CR LF and a lone CR as LF, so only LF is posted. awk, since BSD sed knows no \r
      LC_ALL=C awk 'BEGIN { ORS = "" } { sub(/\r$/, "") } NR > 1 { print "\n" } { print }' "$body" >"$tmp/lf" &&
        { [ ! -s "$body" ] || [ -n "$(tail -c 1 "$body")" ] || echo >>"$tmp/lf"; } &&
        tr '\r' '\n' <"$tmp/lf" >"$tmp/text" || exit 1
    fi
    section=$(section_of "$stage")
    [ "$kind" != failed ] || { section=$(section_of last-run); action=fix; }
    footer=$(_github_issues_publish_footer "$kind" "$action" "$stage" "$prefix$n")

    # the limit holds for the whole comment; 999 is the longest part number fetch reads
    overhead=$(_github_issues_publish_comment 999 999 /dev/null "$footer" | wc -c)
    k=$(_github_issues_publish_split "$tmp/text" $((GITHUB_ISSUES_PART_BYTES - overhead)) "$tmp/part") || exit 1
    [ "$k" -le 999 ] || { echo "github-issues: #$n: the result is too long to post" >&2; exit 1; }
    for ((i = 1; i <= k; i++)); do
      end=
      [ "$i" -ne "$k" ] || end=$footer
      _github_issues_publish_comment "$i" "$k" "$tmp/part$i" "$end" >"$tmp/comment" &&
        _github_issues_publish_write "post part $i of $k" POST "issues/$n/comments" -F "body=@$tmp/comment" ||
        exit 1
    done
    if [ "$kind" = done ]; then _github_issues_publish_close || exit 1
    else _github_issues_publish_park yes || exit 1; fi
    exit 0 )
}

github_issues_publish_finish() {
  ( n=$2 sha=$3
    _github_issues_fetch_project "$1" || exit 3
    [[ $sha =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || # the issue read checks <n>
      { echo "github-issues: cannot finish: bad argument" >&2; exit 3; }
    host=${url#https://}; host=${host%%/*}; slug=${url#https://*/}
    tmp=$(mktemp -d) || exit 3
    trap 'rm -rf "$tmp"' EXIT
    github_issues_issue_read "$url" "$n" "$tmp/issue.json" "$github_project_url" &&
      github_issues_replay "$url" "$tmp/issue.json" "$tmp/cache" "$tmp/out" all || exit 3

    local runs=() answers=() found= r
    local -A last=() total=() action=() code=() part=() broken=()
    _github_issues_fetch_results "$tmp/out"
    for r in ${runs[@]+"${runs[@]}"}; do
      if [ "${r#* }" = "$sha" ] && _github_issues_fetch_whole "$r"; then found=$r; fi
    done
    [ -n "$found" ] || exit 2

    stage_seq=0 waiting_seq=0 reopened_seq=0 state= staged=no ignored=
    while read -r key value; do
      case $key in
        state) state=$value ;;
        stage) staged=yes ;;
        stage-seq) stage_seq=$((10#$value)) ;;
        waiting-seq | was-waiting-seq) waiting_seq=$((10#$value)) ;;
        reopened-seq) reopened_seq=$((10#$value)) ;;
        ignored) ignored=$value ;;
      esac
    done <"$tmp/out/state"
    file=${part[$found ${total[$found]}]%.text}
    close=no park=yes
    [ "$(awk 'NF { line = $0 } END { print line }' "$file")" != "$_GITHUB_ISSUES_PUBLISH_CLOSE" ] || close=yes
    # closing an issue makes GitHub move its card to Done as a bot: `ignored` says nothing then
    [ "$state" = open ] || ignored=
    # a closed done run has its stage labels removed; anything else without one was opted out
    if [ "$stage_seq" -gt "${last[$found]}" ]; then close=no park=no
    elif [ "$staged" = no ] && [ "$state" = open ] && [ -z "$ignored" ]; then close=no park=no
    else
      # reopened since the result: parked, not closed, or the stage would run again. An ignored card
      # parks too: the run is not lost, and a person looks before anything goes on
      [ "$reopened_seq" -lt "${last[$found]}" ] && [ -z "$ignored" ] || close=no
      [ "$state" != closed ] && [ "$waiting_seq" -lt "${last[$found]}" ] || park=no
    fi
    if [ "$close" = yes ]; then _github_issues_publish_close || exit 1
    else _github_issues_publish_park "$park" || exit 1; fi
    exit 0 )
}
