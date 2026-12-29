#!/usr/bin/env bash
# Usage: source scripts/inventory/backends/github-issues/trust.sh
#   github_issues_issue_read <repository-url> <n> <json-file> [<github-project-url>]
#   github_issues_replay <repository-url> <json-file> <cache-dir> <out-dir> [all]
#   github_issues_way_out <ignored-reason> [<column>]
# Decides what counts on an issue: anyone can comment and Triage users can label, but only a writer
# (an account with write or admin permission, as of today) moves a ticket or vouches for text.
# A ticket is moved by stage labels, or, when read got a GitHub project URL, by the column of the
# issue's card on that project.
# Input:  <repository-url> as settings_backend gives it. <github-project-url> is the project's page
#   without a view, https://<host>/users|orgs/<owner>/projects/<number>; gh then needs the
#   read:project scope. read fetches one issue with every page of its timeline and writes
#   {"issue":{...},"timeline":[...]} as GitHub's GraphQL API names it. With a project URL it also
#   asks for the card moves and issue.projectItems, and adds "github_project":<url>.
#   replay takes that file. <cache-dir> keeps the permission answers: use a new one for each pass.
#   <out-dir> must not exist. way_out takes the reason of an `ignored` line and the card's column,
#   empty when the card has none or the caller does not know it. Needs gh and yq.
# Output: way_out prints what a writer does so that such a card counts again. read writes
#   <json-file>. replay creates <out-dir>:
#   state            one "<key> <value>" per line: `state` open|closed, one `stage`
#                    frame|shape|implement|analyze per set stage label, or the one the card is in
#                    (no line = not a ticket), `waiting` yes|no, `stage-seq` (the last time a stage
#                    label was added, or the move that set the stage) and, when waiting,
#                    `waiting-seq` (the time waiting was set). `was-waiting-seq` is that time when
#                    waiting has been cleared since. `reopened-seq` (the last time a writer reopened
#                    the issue), when one ever did. `ignored <reason>` (project only): the card does
#                    not count, although no writer withdrew it. A project issue with neither a
#                    `stage` nor an `ignored` line has its card withdrawn.
#   title            one line. body: the text. Both only for a ticket.
#   comments/<seq>   the text of one comment that counts; comments/<seq>.by holds "<login> <date>".
#                    Glob order is oldest first. Only for a ticket, unless `all` is given.
#   <seq> is six digits and counts only what counts (writer label changes, card moves and
#   reopenings, counted comments), so
#   comments/<seq> and the *-seq values can be compared to tell which came first.
#   All text has LF line ends plus one added final newline and is NOT escaped: pass it through
#   ticket_escape before it goes into a ticket file.
# Rules:  only writers' label and reopen events count; adding a stage label clears waiting. Title and
#   body are the newest version that a writer wrote, or that was current when a writer last added a
#   stage label or made the move that sets the stage (a change in the same second does not count as
#   current). A comment counts only when its author and its last editor are writers. That label or
#   move approves the raw text: it is used as written, INCLUDING parts GitHub's page does not show
#   (HTML comments, link definitions).
#   On a project, stage labels are ignored and sherpa:waiting works as above. Only the newest move
#   on this project decides; an older one is never used instead. It sets the stage, clears waiting
#   and approves the text only when all of this holds: a User with write access made it (a bot never
#   counts), to Frame, Shape, Implement or Analyze (case ignored); the card is still in that column
#   and is not archived; the card was not added after the move (a card taken off and added again
#   keeps no older move; the move's own second counts); and nobody reopened the issue after the move
#   or in its second. The card is withdrawn (no stage, no `ignored`) when it is in Backlog or Done
#   and a writer's move put it there, or no move is recorded. Every other case is `ignored`.
# Exit:   0; 1 the issue is unreadable, with one line on stderr: a failed or partial GitHub answer,
#   an edit or rename history that cannot prove the version, no version that qualifies, a card in
#   none of the columns Backlog, Frame, Shape, Implement, Analyze, Done, a card without a valid
#   createdAt, or a card that may be past the first 100 of the issue. Nothing is left in <out-dir>. Only a clear permission answer or a 404
#   is cached. Sourced only; never run directly. Safe under set -euo pipefail.

_github_issues_trust_query() { # <github-project-url|"">: the card and its moves only with a URL
  local type= card= move=
  if [ -n "$1" ]; then
    type=,PROJECT_V2_ITEM_STATUS_CHANGED_EVENT
    card='
  projectItems(first:100,includeArchived:true){pageInfo{hasNextPage} nodes{createdAt isArchived project{url}
   fieldValueByName(name:"Status"){...on ProjectV2ItemFieldSingleSelectValue{name}}}}'
    move='
    ...on ProjectV2ItemStatusChangedEvent{createdAt actor{__typename login} status project{url}}'
  fi
  printf 'query($owner:String!,$name:String!,$number:Int!,$after:String){
 repository(owner:$owner,name:$name){issue(number:$number){
  number state title body createdAt lastEditedAt author{__typename login}
  userContentEdits(first:100){totalCount nodes{editedAt deletedAt diff editor{__typename login}}}%s
  timelineItems(first:100,after:$after,itemTypes:[LABELED_EVENT,UNLABELED_EVENT,RENAMED_TITLE_EVENT,REOPENED_EVENT,ISSUE_COMMENT%s]){
   pageInfo{hasNextPage endCursor}
   nodes{__typename
    ...on LabeledEvent{createdAt actor{__typename login} label{name}}
    ...on UnlabeledEvent{createdAt actor{__typename login} label{name}}
    ...on RenamedTitleEvent{createdAt actor{__typename login} previousTitle currentTitle}
    ...on ReopenedEvent{createdAt actor{__typename login}}%s
    ...on IssueComment{createdAt lastEditedAt includesCreatedEdit author{__typename login} editor{__typename login} body}}}}}}' \
    "$card" "$type" "$move"
}
_GITHUB_ISSUES_TRUST_QUERY=$(_github_issues_trust_query '') # a label board's

_github_issues_trust_fail() { echo "github-issues: issue unreadable: $*" >&2; return 1; }

github_issues_issue_read() {
  local tmp rc=0
  tmp=$(mktemp -d) || return 1
  _github_issues_trust_read "$1" "$2" "$3" "$tmp" "${4:-}" || rc=1
  rm -rf "$tmp"
  return "$rc"
}

_github_issues_trust_read() { # <repository-url> <n> <json-file> <temp-dir> <github-project-url|"">
  local url=$1 n=$2 out=$3 tmp=$4 github_project_url=${5%/} host slug after= check args pages=0 line sep= query
  host=${url#https://}; host=${host%%/*}; slug=${url#https://*/}
  [[ $n =~ ^[0-9]+$ ]] || { _github_issues_trust_fail "not an issue number"; return 1; }
  [[ -z $github_project_url ||
    $github_project_url =~ ^https://[A-Za-z0-9.:-]+/(users|orgs)/[A-Za-z0-9_-]+/projects/[0-9]+$ ]] ||
    { _github_issues_trust_fail "not a GitHub project URL"; return 1; }
  query=$_GITHUB_ISSUES_TRUST_QUERY
  [ -z "$github_project_url" ] || query=$(_github_issues_trust_query "$github_project_url") || return 1
  : >"$tmp/nodes" || return 1
  while :; do
    pages=$((pages + 1))
    [ "$pages" -le 50 ] || { _github_issues_trust_fail "#$n has too long a timeline"; return 1; }
    args=(api --hostname "$host" graphql -f "query=$query"
      -f "owner=${slug%/*}" -f "name=${slug#*/}" -F "number=$n")
    [ -z "$after" ] || args+=(-f "after=$after")
    gh "${args[@]}" >"$tmp/page" 2>"$tmp/err" ||
      { _github_issues_trust_fail "cannot read #$n: $(head -n 1 "$tmp/err")"; return 1; }
    check=$(yq -p=json -oy '[(.errors | tag), (.data.repository.issue.number // "-"),
      (.data.repository.issue.timelineItems.nodes | tag),
      (.data.repository.issue.timelineItems.pageInfo.hasNextPage | tag),
      .data.repository.issue.timelineItems.pageInfo.hasNextPage,
      (.data.repository.issue.timelineItems.pageInfo.endCursor // "-")] | join("|")' "$tmp/page" 2>/dev/null) ||
      { _github_issues_trust_fail "cannot parse the answer for #$n"; return 1; }
    [[ $check =~ ^'!!null|'$n'|!!seq|!!bool|'(true|false)'|'([^|[:space:]]+)$ ]] ||
      { _github_issues_trust_fail "incomplete answer for #$n"; return 1; }
    [ -z "$github_project_url" ] ||
      [ "$(yq -p=json -oy '.data.repository.issue.projectItems.nodes | tag' "$tmp/page")" = '!!seq' ] ||
      { _github_issues_trust_fail "incomplete answer for #$n"; return 1; }
    yq -p=json -o=json -I=0 '.data.repository.issue.timelineItems.nodes[]' "$tmp/page" >>"$tmp/nodes" || return 1
    [ "${BASH_REMATCH[1]}" = true ] || break
    [ "${BASH_REMATCH[2]}" != - ] && [ "${BASH_REMATCH[2]}" != "$after" ] ||
      { _github_issues_trust_fail "no next page for #$n"; return 1; }
    after=${BASH_REMATCH[2]}
  done
  {
    printf '{'
    [ -z "$github_project_url" ] || printf '"github_project":"%s",' "$github_project_url"
    printf '"issue":'
    yq -p=json -o=json -I=0 '.data.repository.issue | del(.timelineItems)' "$tmp/page" || return 1
    printf ',"timeline":['
    while IFS= read -r line; do printf '%s%s' "$sep" "$line"; sep=,; done <"$tmp/nodes"
    printf ']}\n'
  } >"$out" || return 1
}

# 0 writer, 1 not a writer, 2 cannot tell (a reason is printed)
_github_issues_trust_writer() { # <repository-url> <cache-dir> <actor type> <login>
  local url=$1 cache=$2 type=$3 login=$4 host slug name file out err rc=0 answer
  case $type in
    User) name=$login ;;
    Bot) name="$login[bot]" ;; # GraphQL drops the suffix; without it a user of that name answers
    *) return 1 ;;             # no account (deleted) or one that cannot hold a permission
  esac
  [[ $login =~ ^[A-Za-z0-9_-]+$ ]] || { _github_issues_trust_fail "unexpected account name"; return 2; }
  host=${url#https://}; host=${host%%/*}; slug=${url#https://*/}
  file="$cache/$host%${slug%/*}%${slug#*/}%${name,,}"
  if [ -f "$file" ]; then
    [ "$(cat "$file")" = yes ]; return
  fi
  out=$(mktemp) && err=$(mktemp) || return 2
  gh api --hostname "$host" "repos/$slug/collaborators/${name/\[bot\]/%5Bbot%5D}/permission" \
    >"$out" 2>"$err" || rc=$?
  answer=
  if [ "$rc" -eq 0 ]; then
    case $(yq -p=json -oy '.permission' "$out" 2>/dev/null || echo unparsable) in
      admin | write) answer=yes ;;
      read | none) answer=no ;;
    esac
  elif grep -qF '(HTTP 404)' "$err"; then answer=no
  fi
  [ -n "$answer" ] || _github_issues_trust_fail "cannot read the permission of $name: $(head -n 1 "$err")" || true
  rm -f "$out" "$err"
  [ -n "$answer" ] || return 2
  mkdir -p "$cache" && printf '%s\n' "$answer" >"$file" || return 2
  [ "$answer" = yes ]
}

# Writes the string at <yq path> with LF line ends.
_github_issues_trust_text() { # <json-file> <yq path> <out-file>
  [ "$(yq -p=json -oy "$2 | tag" "$1")" = '!!str' ] ||
    { _github_issues_trust_fail "a text is missing"; return 1; }
  yq -p=json -oy "$2"' | sub("\r\n"; "\n") | sub("\r"; "\n")' "$1" >"$3"
}

# A board function decides the stage, waiting, stage_seq and the text approval (vouch). The walk in
# replay calls the one of its board with every label, reopening and card move, then once with `end`.
# Both read and set the walk's own variables.
_github_issues_trust_label_board() { # <event kind|end>: stage labels and sherpa:waiting
  local rc=0 stage
  case $1 in LabeledEvent | UnlabeledEvent) ;; *) return 0 ;; esac
  case $label in sherpa:frame | sherpa:shape | sherpa:implement | sherpa:analyze | sherpa:waiting) ;; *) return 0 ;; esac
  _github_issues_trust_writer "$url" "$cache" "$who" "$login" || rc=$?
  [ "$rc" -ne 1 ] || return 0
  [ "$rc" -eq 0 ] || return 1
  seq=$((seq + 1)); stage=${label#sherpa:}
  if [ "$stage" = waiting ]; then
    if [ "$1" = LabeledEvent ]; then waiting=yes waiting_seq=$seq; else waiting=no; fi
  elif [ "$1" = UnlabeledEvent ]; then unset "on[$stage]"
  else
    _github_issues_trust_is_time "$at" || { _github_issues_trust_fail "#$number has a bad date"; return 1; }
    on[$stage]=1; waiting=no vouch=$at stage_seq=$seq
  fi
}

# move_* is the newest move of this project so far; move_seq only when a writer made it
_github_issues_trust_github_project_board() { # <event kind|end>: the card's column; sherpa:waiting
  local rc=0
  case $1 in
    LabeledEvent | UnlabeledEvent)
      [ "$label" != sherpa:waiting ] || _github_issues_trust_label_board "$1" || return 1 ;;
    ReopenedEvent)
      reopen_at=$at
      [ -z "$move_at" ] || cancelled=yes ;;
    ProjectV2ItemStatusChangedEvent)
      [ "$event_github_project" = "${github_project_url,,}" ] || return 0
      _github_issues_trust_is_time "$at" || { _github_issues_trust_fail "#$number has a bad date"; return 1; }
      move_at=$at move_to=$status move_seq= cancelled=
      [ "$at" != "$reopen_at" ] || cancelled=yes # one second: the order is not proven
      # an automation moves cards as a bot, whatever that bot may do
      [ "$who" = User ] || return 0
      _github_issues_trust_writer "$url" "$cache" "$who" "$login" || rc=$?
      [ "$rc" -ne 1 ] || return 0
      [ "$rc" -eq 0 ] || return 1
      seq=$((seq + 1)); move_seq=$seq ;;
    end) _github_issues_trust_card ;;
  esac
}

github_issues_way_out() {
  local column=${2:-} first= anew="move its card into a stage column"
  case $1 in
    'the issue has no card on the project') echo "add the issue to the project and $anew"; return ;;
    'the card is in no column') echo "$anew"; return ;;
    'the card is archived') first="restore the card, then " ;;
  esac
  case ${column,,} in
    '') echo "$first$anew (out and back in if it is already in one)" ;;
    # back into one of these would opt the issue out
    backlog | done) echo "${first}move the card out of $column into a stage column" ;;
    *) echo "${first}move the card out of $column and back in" ;;
  esac
}

# Holds the card as it is now against the newest move: sets the stage, or `ignored`, or neither.
_github_issues_trust_card() {
  local cards archived column added
  cards=$(U=${github_project_url,,} yq -p=json -oy '.issue.projectItems.nodes[] |
      select(((.project.url // "") | downcase) == strenv(U)) | [(.isArchived | tostring),
      ((.fieldValueByName.name // "") | downcase | sub("[^a-z]"; "?")),
      ((.createdAt // "-") | sub("[^0-9TZ:-]"; "?"))] | join("|")' "$json" 2>/dev/null) ||
    { _github_issues_trust_fail "cannot parse the cards of #$number"; return 1; }
  if [ -z "$cards" ]; then
    [ "$(yq -p=json -oy '.issue.projectItems.pageInfo.hasNextPage' "$json")" = false ] ||
      { _github_issues_trust_fail "#$number is on too many projects to find its card"; return 1; }
    ignored="the issue has no card on the project"; return 0
  fi
  [[ $cards != *$'\n'* ]] || { _github_issues_trust_fail "#$number has two cards on the project"; return 1; }
  IFS='|' read -r archived column added <<<"$cards"
  _github_issues_trust_is_time "$added" || { _github_issues_trust_fail "#$number: the card has a bad date"; return 1; }
  case $column in
    '' | backlog | done | frame | shape | implement | analyze) ;;
    *) _github_issues_trust_fail "#$number: the card is in an unknown column"; return 1 ;;
  esac

  if [ "$archived" != false ]; then ignored="the card is archived"
  elif [ -z "$column" ]; then ignored="the card is in no column"
  elif [ -z "$move_at" ]; then
    case $column in backlog | done) ;; *) ignored="no move of the card is recorded" ;; esac
  elif [[ $added > $move_at ]]; then ignored="the card was added after its last move"
  elif [ "$move_to" != "$column" ]; then ignored="the card's column is not the one of its last move"
  elif [ -z "$move_seq" ]; then ignored="the last move of the card was not made by a writer"
  else
    case $column in
      backlog | done) ;;
      *)
        if [ -n "$cancelled" ]; then ignored="the issue was reopened after the last move of the card"
        else
          on[$column]=1 vouch=$move_at stage_seq=$move_seq
          [ -z "$waiting_seq" ] || [ "$waiting_seq" -gt "$move_seq" ] || waiting=no
        fi ;;
    esac
  fi
}

github_issues_replay() {
  local tmp rc=0
  mkdir "$4" 2>/dev/null || { _github_issues_trust_fail "cannot create $4"; return 1; }
  tmp=$(mktemp -d) || { rmdir "$4"; return 1; }
  _github_issues_trust_replay "$1" "$2" "$3" "$4" "$tmp" "${5:-}" || rc=1
  rm -rf "$tmp"
  [ "$rc" -eq 0 ] || rm -rf "$4"
  return "$rc"
}

_github_issues_trust_is_time() { [[ $1 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; }

_github_issues_trust_replay() { # <repository-url> <json-file> <cache-dir> <out-dir> <temp-dir> <all|"">
  local url=$1 json=$2 cache=$3 out=$4 tmp=$5 all=$6
  local head number state created edited atype alogin total etag ttag
  head=$(yq -p=json -oy '[
      ((.issue.number // "-") | tostring | sub("[^0-9]"; "?")),
      ((.issue.state // "-") | sub("[^A-Z]"; "?")),
      ((.issue.createdAt // "-") | sub("[^0-9TZ:-]"; "?")),
      ((.issue.lastEditedAt // "-") | sub("[^0-9TZ:-]"; "?")),
      ((.issue.author.__typename // "-") | sub("[^A-Za-z-]"; "?")),
      ((.issue.author.login // "-") | sub("[^A-Za-z0-9_-]"; "?")),
      ((.issue.userContentEdits.totalCount // "-") | tostring | sub("[^0-9]"; "?")),
      (.issue.userContentEdits.nodes | tag), (.timeline | tag)] | join("|")' "$json" 2>/dev/null) ||
    { _github_issues_trust_fail "cannot parse the issue"; return 1; }
  IFS='|' read -r number state created edited atype alogin total etag ttag <<<"$head"
  [[ $number =~ ^[0-9]+$ && $total =~ ^[0-9]+$ && $etag = '!!seq' && $ttag = '!!seq' ]] &&
    _github_issues_trust_is_time "$created" || { _github_issues_trust_fail "the issue is incomplete"; return 1; }
  case $state in OPEN | CLOSED) ;; *) _github_issues_trust_fail "#$number has an unknown state"; return 1 ;; esac
  local board=label github_project_url
  github_project_url=$(yq -p=json -oy '.github_project // ""' "$json") || return 1
  if [ -n "$github_project_url" ]; then
    board=github_project
    [ "$(yq -p=json -oy '.issue.projectItems.nodes | tag' "$json")" = '!!seq' ] ||
      { _github_issues_trust_fail "the issue is incomplete"; return 1; }
  fi

  yq -p=json -oy '.timeline[] | [
      ((.__typename // "-") | sub("[^A-Za-z0-9]"; "?")),
      ((.createdAt // "-") | sub("[^0-9TZ:-]"; "?")),
      ((.actor.__typename // .author.__typename // "-") | sub("[^A-Za-z-]"; "?")),
      ((.actor.login // .author.login // "-") | sub("[^A-Za-z0-9_-]"; "?")),
      ((.label.name // "-") | downcase | sub("[^a-z0-9:_-]"; "?")),
      ((.lastEditedAt // "-") | sub("[^0-9TZ:-]"; "?")),
      ((.editor.__typename // "-") | sub("[^A-Za-z-]"; "?")),
      ((.editor.login // "-") | sub("[^A-Za-z0-9_-]"; "?")),
      (.includesCreatedEdit // false),
      ((.status // "-") | downcase | sub("[^a-z-]"; "?")),
      ((.project.url // "-") | downcase | sub("[^a-z0-9:/._-]"; "?"))] | join("|")' "$json" >"$tmp/timeline" 2>/dev/null ||
    { _github_issues_trust_fail "cannot parse the timeline of #$number"; return 1; }

  # walk the timeline in its own order: events inside one second must not be re-sorted
  local i=-1 seq=0 kind at who login label cedited etype elogin cinc status event_github_project rc stage
  local -A on=()
  local waiting=no waiting_seq= stage_seq= reopened_seq= vouch= renames=() rat=() rtype=() rlogin=() comments=() cseq=()
  local move_at= move_to= move_seq= cancelled= reopen_at= ignored=
  while IFS='|' read -r -u 3 kind at who login label cedited etype elogin cinc status event_github_project; do
    [ -n "$kind" ] || continue
    i=$((i + 1))
    case $kind in
      LabeledEvent | UnlabeledEvent | ProjectV2ItemStatusChangedEvent)
        "_github_issues_trust_${board}_board" "$kind" || return 1 ;;
      ReopenedEvent)
        "_github_issues_trust_${board}_board" "$kind" || return 1
        rc=0; _github_issues_trust_writer "$url" "$cache" "$who" "$login" || rc=$?
        [ "$rc" -ne 1 ] || continue
        [ "$rc" -eq 0 ] || return 1
        seq=$((seq + 1)); reopened_seq=$seq ;;
      RenamedTitleEvent)
        _github_issues_trust_is_time "$at" || { _github_issues_trust_fail "#$number has a bad date"; return 1; }
        renames+=("$i"); rat+=("$at"); rtype+=("$who"); rlogin+=("$login") ;;
      IssueComment)
        rc=0; _github_issues_trust_writer "$url" "$cache" "$who" "$login" || rc=$?
        [ "$rc" -ne 1 ] || continue
        [ "$rc" -eq 0 ] || return 1
        if [ "$cedited" != - ] || [ "$etype" != - ] || [ "$elogin" != - ] || [ "$cinc" != false ]; then
          rc=0; _github_issues_trust_writer "$url" "$cache" "$etype" "$elogin" || rc=$?
          [ "$rc" -ne 1 ] || continue
          [ "$rc" -eq 0 ] || return 1
        fi
        _github_issues_trust_is_time "$at" || { _github_issues_trust_fail "#$number has a bad date"; return 1; }
        [ "$who" != Bot ] || login="$login[bot]"
        seq=$((seq + 1)); comments+=("$i $login $at"); cseq+=("$seq") ;;
      *) _github_issues_trust_fail "#$number has an unknown timeline entry"; return 1 ;;
    esac
  done 3<"$tmp/timeline"
  "_github_issues_trust_${board}_board" end || return 1
  # not ${#on[@]}: older bash calls an empty associative array unbound
  local staged=${on[frame]:-}${on[shape]:-}${on[implement]:-}${on[analyze]:-}

  {
    echo "number $number"
    echo "state ${state,,}"
    for stage in frame shape implement analyze; do [ -z "${on[$stage]:-}" ] || echo "stage $stage"; done
    echo "waiting $waiting"
    [ -z "$staged" ] || printf 'stage-seq %06d\n' "$stage_seq"
    if [ "$waiting" = yes ]; then printf 'waiting-seq %06d\n' "$waiting_seq"
    elif [ -n "$waiting_seq" ]; then printf 'was-waiting-seq %06d\n' "$waiting_seq"; fi
    [ -z "$reopened_seq" ] || printf 'reopened-seq %06d\n' "$reopened_seq"
    [ -z "$ignored" ] || echo "ignored $ignored"
  } >"$out/state" || return 1
  [ -n "$staged" ] || [ "$all" = all ] || return 0

  mkdir "$out/comments" || return 1
  local k c file
  for ((k = 0; k < ${#comments[@]}; k++)); do
    read -r c login at <<<"${comments[k]}"
    printf -v file '%s/comments/%06d' "$out" "${cseq[k]}"
    _github_issues_trust_text "$json" ".timeline[$c].body" "$file" || return 1
    printf '%s %s\n' "$login" "$at" >"$file.by" || return 1
  done
  [ -n "$staged" ] || return 0

  # title: version k is what rename k set; version 0 is the author's original
  local k n=${#renames[@]} chosen=-1 current=0 text before
  if [ "$n" -gt 0 ]; then
    text=$(yq -p=json -oy ".timeline[${renames[n - 1]}].currentTitle" "$json") || return 1
    [ "$text" = "$(yq -p=json -oy .issue.title "$json")" ] ||
      { _github_issues_trust_fail "#$number: the title is not the last rename"; return 1; }
  fi
  for ((k = n; k >= 0; k--)); do
    if [ "$k" -gt 0 ]; then at=${rat[k - 1]} who=${rtype[k - 1]} login=${rlogin[k - 1]}
    else at=$created who=$atype login=$alogin; fi
    rc=0; _github_issues_trust_writer "$url" "$cache" "$who" "$login" || rc=$?
    [ "$rc" -ne 2 ] || return 1
    if [ "$current" -eq 0 ] && [[ $at < $vouch ]]; then current=1; [ "$rc" -ne 1 ] || chosen=$k; fi
    [ "$rc" -ne 0 ] || chosen=$k
    [ "$chosen" -lt 0 ] || break
    [ "$k" -gt 0 ] || break
    # the version below must be the one this rename replaced, else a rename is missing
    before=$(yq -p=json -oy ".timeline[${renames[k - 1]}].previousTitle" "$json") || return 1
    if [ "$k" -gt 1 ]; then
      text=$(yq -p=json -oy ".timeline[${renames[k - 2]}].currentTitle" "$json") || return 1
      [ "$before" = "$text" ] || { _github_issues_trust_fail "#$number: the rename history has a gap"; return 1; }
    fi
  done
  [ "$chosen" -ge 0 ] || { _github_issues_trust_fail "#$number: no version of the title is vouched for"; return 1; }
  if [ "$chosen" -gt 0 ]; then text=".timeline[${renames[chosen - 1]}].currentTitle"
  elif [ "$n" -gt 0 ]; then text=".timeline[${renames[0]}].previousTitle"
  else text=.issue.title; fi
  _github_issues_trust_text "$json" "$text" "$tmp/title" || return 1
  text=$(cat "$tmp/title")
  printf '%s\n' "${text//$'\n'/ }" >"$out/title" || return 1

  # body: userContentEdits is newest first, each entry holding the whole text of one version
  local len pick= ewhen edel dtag newer=
  len=$(yq -p=json -oy '.issue.userContentEdits.nodes | length' "$json") || return 1
  if [ "$total" -eq 0 ] && [ "$len" -eq 0 ]; then
    [ "$edited" = - ] || { _github_issues_trust_fail "#$number: the edit history is missing"; return 1; }
    rc=0; _github_issues_trust_writer "$url" "$cache" "$atype" "$alogin" || rc=$?
    [ "$rc" -ne 2 ] || return 1
    { [ "$rc" -eq 0 ] || [[ $created < $vouch ]]; } && pick=.issue.body
  else
    [ "$len" -gt 0 ] && [ "$total" -ge "$len" ] ||
      { _github_issues_trust_fail "#$number: the edit history is missing"; return 1; }
    yq -p=json -oy '.issue.body' "$json" >"$tmp/now" &&
      yq -p=json -oy '.issue.userContentEdits.nodes[0].diff' "$json" >"$tmp/newest" || return 1
    [ "$(yq -p=json -oy '.issue.userContentEdits.nodes[0].diff | tag' "$json")" = '!!str' ] &&
      cmp -s "$tmp/now" "$tmp/newest" ||
      { _github_issues_trust_fail "#$number: the edit history does not end in the current body"; return 1; }
    yq -p=json -oy '.issue.userContentEdits.nodes[] | [
        ((.editedAt // "-") | sub("[^0-9TZ:-]"; "?")),
        ((.editor.__typename // "-") | sub("[^A-Za-z-]"; "?")),
        ((.editor.login // "-") | sub("[^A-Za-z0-9_-]"; "?")),
        ((.deletedAt // "-") | sub("[^0-9TZ:-]"; "?")), (.diff | tag)] | join("|")' "$json" >"$tmp/edits" || return 1
    k=-1 current=0
    while IFS='|' read -r -u 3 ewhen who login edel dtag; do
      k=$((k + 1))
      _github_issues_trust_is_time "$ewhen" && ! [[ -n $newer && $ewhen > $newer ]] ||
        { _github_issues_trust_fail "#$number: the edit history is out of order"; return 1; }
      newer=$ewhen
      [ -z "$pick" ] || continue # the older entries are still checked for order
      rc=0; _github_issues_trust_writer "$url" "$cache" "$who" "$login" || rc=$?
      [ "$rc" -ne 2 ] || return 1
      if [ "$current" -eq 0 ] && [[ $ewhen < $vouch ]]; then current=1; else [ "$rc" -eq 0 ] || continue; fi
      [ "$edel" = - ] && [ "$dtag" = '!!str' ] ||
        { _github_issues_trust_fail "#$number: the version of the body that counts was deleted"; return 1; }
      pick=".issue.userContentEdits.nodes[$k].diff"
    done 3<"$tmp/edits"
  fi
  [ -n "$pick" ] || { _github_issues_trust_fail "#$number: no version of the body is vouched for"; return 1; }
  _github_issues_trust_text "$json" "$pick" "$out/body" || return 1
}
