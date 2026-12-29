#!/usr/bin/env bash
# Usage: check-live-project.sh <owner/repo>
# Input:  a real GitHub repo you may push to; `gh` logged in with the `project` scope (add it with
#   `gh auth refresh -s project`). Run by hand, never in CI: it writes to GitHub, and a person must
#   drag a card in the browser. It makes a private project under the repo's owner, three issues and
#   one label in the repo, all named sherpa-live-<run>, and changes nothing else. On every exit,
#   INT and TERM included, it deletes the project and the label and closes the issues.
# Output: one "PASS: <fact>", "FAIL: <fact>" or "INFO: <text>" line per finding, the URL and card to
#   drag (it then polls for 15 minutes, never reading stdin), and the raw JSON of one move event.
#     F1 createProjectV2 works      F2 the six status columns are set, two option ids kept
#     F3 a board view shows Labels  F4 a person's drag is a ProjectV2ItemStatusChangedEvent
#     F5 the issue timeline keeps the order of moves, comments and labels
#     F6 an API move gives the same event as a drag
#     F7 closing an issue moves its card to Done      F8 moving a card to Done closes its issue
# Exit:   0 F4 and F5 passed, whatever the other facts gave; 1 F4 or F5 failed or did not run, or
#   something could not be removed (the line gives the URL to delete by hand); 2 usage.
set -u

[ $# -eq 1 ] && [[ $1 =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] ||
  { echo "usage: check-live-project.sh <owner/repo>" >&2; exit 2; }
slug=$1 owner=${1%/*} name=${1#*/}
tag=sherpa-live-$(date +%s)-$$
drag_seconds=900
tmp=$(mktemp -d) || exit 1
owner_path=users
project_tried='' project_id='' project_url='' label_tried=''
issues=()
f4=0 f5=0

pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; }
info() { echo "INFO: $*"; }
die() { fail "$*"; exit 1; }

# gql <gh api graphql args...>: the answer, or GitHub's error on one line and 1
gql() {
  local out
  if ! out=$(gh api graphql "$@" 2>"$tmp/error"); then
    tr '\n' ' ' <"$tmp/error"; echo
    return 1
  fi
  printf '%s\n' "$out"
}

delete_project() {
  local found id url
  [ -n "$project_tried" ] || return 0
  if [ -n "$project_id" ]; then
    found="$project_id $project_url"
  # a create cut off before its answer leaves no id: look the project up by its title
  elif ! found=$(gql -f query='query($owner:String!){repositoryOwner(login:$owner){
      ... on ProjectV2Owner{projectsV2(first:20,orderBy:{field:CREATED_AT,direction:DESC}){
      nodes{id url title}}}}}' -f owner="$owner" \
      -q ".data.repositoryOwner.projectsV2.nodes[] | select(.title == \"$tag\") | \"\(.id) \(.url)\""); then
    fail "cleanup: cannot list projects; delete any titled $tag by hand: https://github.com/$owner_path/$owner/projects"
    return 1
  fi
  [ -n "$found" ] || return 0
  read -r id url <<<"$found"
  gql -f query='mutation($id:ID!){deleteProjectV2(input:{projectId:$id}){projectV2{id}}}' \
    -f id="$id" >/dev/null ||
    { fail "cleanup: the project is still there; delete it by hand: $url"; return 1; }
  info "cleanup: deleted the project $url"
}

close_issues() {
  local found id number rc=0
  [ ${#issues[@]} -gt 0 ] || [ -n "$project_id" ] || return 0
  # the title finds an issue whose create was cut off before its answer
  found=$(gql -f query='query($owner:String!,$name:String!){repository(owner:$owner,name:$name){
      issues(first:30,states:OPEN,orderBy:{field:CREATED_AT,direction:DESC}){nodes{id number title}}}}' \
    -f owner="$owner" -f name="$name" \
    -q ".data.repository.issues.nodes[] | select(.title | startswith(\"$tag \")) | \"\(.id) \(.number)\"") ||
    { fail "cleanup: cannot list issues; close any titled $tag by hand: https://github.com/$slug/issues"
      found=$(printf '%s\n' ${issues[@]+"${issues[@]}"}); rc=1; }
  while read -r id number; do
    [ -n "$id" ] || continue
    gql -f query='mutation($id:ID!){closeIssue(input:{issueId:$id}){issue{id}}}' -f id="$id" >/dev/null ||
      { fail "cleanup: close by hand: https://github.com/$slug/issues/$number"; rc=1; }
  done <<<"$found"
  return "$rc"
}

delete_label() {
  [ -n "$label_tried" ] || return 0
  gh api --method DELETE "repos/$slug/labels/$tag" >/dev/null 2>"$tmp/error" ||
    grep -q 'HTTP 404' "$tmp/error" ||
    { fail "cleanup: delete the label $tag by hand: https://github.com/$slug/labels"; return 1; }
}

cleanup() {
  local rc=$?
  trap '' INT TERM HUP PIPE
  # the project goes first, so that closing the issues sets off none of its automations
  delete_project || rc=1
  close_issues || rc=1
  delete_label || rc=1
  rm -rf "$tmp"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 141' PIPE
trap 'exit 143' TERM

# await <seconds> <command...>: runs the command every 3 s until it succeeds
await() {
  local end=$((SECONDS + $1))
  shift
  until "$@"; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 3
  done
}

# id_of <name> <"id name" lines>
id_of() { awk -v want="$1" '{ id = $1; sub(/^[^ ]+ /, ""); if ($0 == want) print id }' <<<"$2"; }

TIMELINE='query($id:ID!){node(id:$id){... on Issue{timelineItems(last:100,itemTypes:[
  ADDED_TO_PROJECT_V2_EVENT,PROJECT_V2_ITEM_STATUS_CHANGED_EVENT,ISSUE_COMMENT,LABELED_EVENT,
  CLOSED_EVENT,REOPENED_EVENT]){nodes{__typename
  ... on ProjectV2ItemStatusChangedEvent{id createdAt previousStatus status wasAutomated actor{__typename login} project{url}}
  ... on AddedToProjectV2Event{id createdAt wasAutomated actor{__typename login} project{url}}
  ... on IssueComment{id createdAt author{__typename login} body}
  ... on LabeledEvent{id createdAt actor{__typename login} label{name}}
  ... on ClosedEvent{id createdAt actor{__typename login}}
  ... on ReopenedEvent{id createdAt actor{__typename login}}}}}}}'
# one line per event, in timeline order:
# id|type|createdAt|actor type|actor login|wasAutomated|previous status|status|project url|label|body
ROWS='.data.node.timelineItems.nodes[] | [.id, .__typename, .createdAt,
  (.actor.__typename // .author.__typename // "-"), (.actor.login // .author.login // "-"),
  (.wasAutomated | tostring), (.previousStatus // ""), (.status // ""), (.project.url // ""),
  (.label.name // ""), ((.body // "") | split("\n") | .[0] // "")] | join("|")'

rows() { gql -f query="$TIMELINE" -f id="$1" -q "$ROWS"; }
raw_event() { gql -f query="$TIMELINE" -f id="$1" -q ".data.node.timelineItems.nodes[] | select(.id == \"$2\")"; }
event_ids() { local out; out=$(rows "$1") || { echo "$out"; return 1; }; cut -d'|' -f1 <<<"$out" | tr '\n' ' '; }

# find_move <issue id> <status> [ids to skip]: sets row to the first move to <status> not skipped
row=''
find_move() {
  local out
  out=$(rows "$1") || return 1
  row=$(awk -F'|' -v want="$2" -v skip="${3:-}" '
    BEGIN { n = split(skip, ids, " "); for (i = 1; i <= n; i++) old[ids[i]] = 1 }
    $2 == "ProjectV2ItemStatusChangedEvent" && $8 == want && !($1 in old) { print; exit }' <<<"$out")
  [ -n "$row" ]
}

# print_events <label> <issue id>
print_events() {
  local out type at actor login auto previous status label
  out=$(rows "$2") || { info "$1: cannot read the timeline: $out"; return; }
  [ -n "$out" ] || { info "$1: nothing in the timeline"; return; }
  while IFS='|' read -r _ type at actor login auto previous status _ label _; do
    info "$1: $at $type actor=$actor/$login wasAutomated=$auto status='$previous'->'$status' label='$label'"
  done <<<"$out"
}

# new_issue <title suffix>: makes an issue and its card; sets issue_id and item_id; 1 if it cannot
new_issue() {
  local out number
  out=$(gql -f query='mutation($repo:ID!,$title:String!){createIssue(input:{repositoryId:$repo,title:$title,
      body:"Made by check-live-project.sh. Safe to close."}){issue{id number}}}' \
    -f repo="$repo_id" -f title="$tag $1" -q '.data.createIssue.issue | "\(.id) \(.number)"') ||
    { info "cannot create an issue: $out"; return 1; }
  issues+=("$out")
  read -r issue_id number <<<"$out"
  out=$(gql -f query='mutation($project:ID!,$issue:ID!){addProjectV2ItemById(input:{projectId:$project,
      contentId:$issue}){item{id}}}' -f project="$project_id" -f issue="$issue_id" \
    -q '.data.addProjectV2ItemById.item.id') || { info "cannot add issue $number to the project: $out"; return 1; }
  item_id=$out
}

# move <item id> <column>: writes Status through the API
move() {
  local out
  out=$(gql -f query='mutation($project:ID!,$item:ID!,$field:ID!,$option:String!){
      updateProjectV2ItemFieldValue(input:{projectId:$project,itemId:$item,fieldId:$field,
      value:{singleSelectOptionId:$option}}){projectV2Item{id}}}' \
    -f project="$project_id" -f item="$1" -f field="$field_id" -f option="$(id_of "$2" "$columns")") ||
    { info "cannot move a card to $2 through the API: $out"; return 1; }
}

comment() { # <issue id>
  local out
  out=$(gql -f query='mutation($id:ID!,$body:String!){addComment(input:{subjectId:$id,body:$body}){clientMutationId}}' \
    -f id="$1" -f body="$tag comment") || { info "cannot comment: $out"; return 1; }
}

add_label() { # <issue id>
  local out
  out=$(gql -f query='mutation($id:ID!,$label:ID!){addLabelsToLabelable(input:{labelableId:$id,labelIds:[$label]}){clientMutationId}}' \
    -f id="$1" -f label="$label_id") || { info "cannot add the label: $out"; return 1; }
}

out=$(gql -f query='query($owner:String!,$name:String!){viewer{login}
    repository(owner:$owner,name:$name){id owner{id __typename}}}' -f owner="$owner" -f name="$name" \
  -q '.data | "\(.repository.id) \(.repository.owner.id) \(.repository.owner.__typename) \(.viewer.login)"') ||
  die "cannot read $slug: $out"
read -r repo_id owner_id owner_type viewer <<<"$out"
[ "$owner_type" != Organization ] || owner_path=orgs
info "run $tag on $slug, gh account $viewer"

# F1
project_tried=1
if ! out=$(gql -f query='mutation($owner:ID!,$title:String!,$repo:ID!){createProjectV2(input:{ownerId:$owner,
      title:$title,repositoryId:$repo}){projectV2{id url public}}}' \
    -f owner="$owner_id" -f title="$tag" -f repo="$repo_id" \
    -q '.data.createProjectV2.projectV2 | "\(.id) \(.url) \(.public)"'); then
  die "F1 createProjectV2: $out (a missing scope is added with: gh auth refresh -s project)"
fi
read -r project_id project_url public <<<"$out"
pass "F1 createProjectV2 made $project_url"
if [ "$public" = true ]; then
  out=$(gql -f query='mutation($id:ID!){updateProjectV2(input:{projectId:$id,public:false}){clientMutationId}}' \
    -f id="$project_id") || die "the new project is public and cannot be made private: $out"
  info "the new project was public; made it private"
fi

# F2
read_status_field() {
  local out
  out=$(gql -f query='query($id:ID!){node(id:$id){... on ProjectV2{field(name:"Status"){
      ... on ProjectV2SingleSelectField{id options{id name}}}}}}' -f id="$project_id" \
    -q '.data.node.field | .id, (.options[] | "\(.id) \(.name)")') || die "cannot read the Status field: $out"
  field_id=${out%%$'\n'*}
  columns=${out#*$'\n'}
}
option() { # <name> <color> [id to keep]
  printf '{%sname:"%s",color:%s,description:""}' "${3:+id:\"$3\",}" "$1" "$2"
}
read_status_field
todo_id=$(id_of Todo "$columns") done_id=$(id_of Done "$columns")
info "new project's columns: $(tr '\n' ',' <<<"$columns")"
options="$(option Backlog GRAY "$todo_id"),$(option Frame BLUE),$(option Shape PURPLE)"
options="$options,$(option Implement YELLOW),$(option Analyze ORANGE),$(option Done GREEN "$done_id")"
error=$(gql -f query="mutation(\$field:ID!){updateProjectV2Field(input:{fieldId:\$field,
    singleSelectOptions:[$options]}){clientMutationId}}" -f field="$field_id") && error=''
read_status_field
names=$(cut -d' ' -f2- <<<"$columns" | tr '\n' ' ')
if [ -z "$error" ] && [ "$names" = "Backlog Frame Shape Implement Analyze Done " ] &&
  [ -n "$todo_id" ] && [ "$(id_of Backlog "$columns")" = "$todo_id" ] &&
  [ -n "$done_id" ] && [ "$(id_of Done "$columns")" = "$done_id" ]; then
  pass "F2 the six columns are set; Todo ($todo_id) is now Backlog and Done ($done_id) is kept"
else
  fail "F2 wanted six columns keeping Todo=${todo_id:-none} and Done=${done_id:-none}; ${error:+error: $error; }now: $(tr '\n' ',' <<<"$columns")"
fi

# F3
out=$(gql -f query='query($id:ID!){node(id:$id){... on ProjectV2{fields(first:50){nodes{
    ... on ProjectV2FieldCommon{id name}}}}}}' -f id="$project_id" \
  -q '.data.node.fields.nodes[] | "\(.id) \(.name)"') || die "cannot read the project's fields: $out"
title_field=$(id_of Title "$out") labels_field=$(id_of Labels "$out")
view_url=''
if out=$(gql -f query='mutation($project:ID!,$title:ID!,$labels:ID!){createProjectV2View(input:{projectId:$project,
      name:"sherpa",layout:BOARD_LAYOUT,configuration:{visibleFieldIds:[$title,$labels]}}){projectV2View{number
      layout configuration{visibleFields(first:20){nodes{... on ProjectV2FieldCommon{name}}}}}}}' \
    -f project="$project_id" -f title="$title_field" -f labels="$labels_field" \
    -q '.data.createProjectV2View.projectV2View | "\(.number) \(.layout) \([.configuration.visibleFields.nodes[].name] | join(","))"'); then
  read -r number layout visible <<<"$out"
  view_url=$project_url/views/$number
  if [ "$layout" = BOARD_LAYOUT ] && [[ ,$visible, == *,Labels,* ]]; then
    pass "F3 createProjectV2View made a board view showing $visible"
  else
    fail "F3 the view is $layout and shows $visible"
  fi
else
  fail "F3 createProjectV2View: $out"
  # a board without the Labels setting still lets the drag be tried
  out=$(gql -f query='mutation($project:ID!){createProjectV2View(input:{projectId:$project,name:"sherpa",
      layout:BOARD_LAYOUT}){projectV2View{number}}}' -f project="$project_id" \
    -q '.data.createProjectV2View.projectV2View.number') && view_url=$project_url/views/$out
fi

for column in Backlog Frame Shape Implement Analyze Done; do
  [ -n "$(id_of "$column" "$columns")" ] || die "no $column column, so F4 to F8 cannot run"
done

out=$(gql -f query='query($id:ID!){node(id:$id){... on ProjectV2{workflows(first:30){nodes{name enabled}}}}}' \
  -f id="$project_id" -q '.data.node.workflows.nodes[] | "\(.name): enabled=\(.enabled)"') ||
  out="cannot read them: $out"
while read -r line; do info "automation ${line:-none}"; done <<<"$out"

label_tried=1
label_id=$(gh api --method POST "repos/$slug/labels" -f name="$tag" -f color=5319e7 -q .node_id 2>"$tmp/error") ||
  die "cannot create the label $tag: $(tr '\n' ' ' <"$tmp/error")"

# The script never writes Frame on any card, so a move to Frame can only be the person's drag.
new_issue "DRAG ME" || die "no card to drag, so F4 to F8 cannot run"
drag_issue=$issue_id drag_item=$item_id
sleep 10 # automations act with a delay
print_events "after adding an issue to the project" "$drag_issue"

# F5, and the API move that F6 reports
move "$drag_item" Backlog || die "the API cannot write Status, so F4 to F8 cannot run"
await 60 find_move "$drag_issue" Backlog || info "no event for the first move to Backlog within 60 s"
base=$(event_ids "$drag_issue") || die "cannot read the timeline: $base"
move "$drag_item" Shape; sleep 2
comment "$drag_issue"; sleep 2
add_label "$drag_issue"; sleep 2
move "$drag_item" Implement

# sets order and times from the F5 events that are new since $base
f5_events() {
  local out id type at status label body what
  out=$(rows "$drag_issue") || return 1
  order='' times=()
  while IFS='|' read -r id type at _ _ _ _ status _ label body; do
    [[ " $base " != *" $id "* ]] || continue
    what=''
    case $type in
      ProjectV2ItemStatusChangedEvent) what=move:$status ;;
      IssueComment) [ "$body" != "$tag comment" ] || what=comment ;;
      LabeledEvent) [ "$label" != "$tag" ] || what=label ;;
    esac
    [ -z "$what" ] || { order="$order$what "; times+=("$at"); }
  done <<<"$out"
  [ ${#times[@]} -ge 4 ]
}
order='' times=()
await 90 f5_events
sent="move:Shape comment label move:Implement "
increasing=1
for ((i = 1; i < ${#times[@]}; i++)); do
  [[ ${times[i - 1]} < ${times[i]} ]] || increasing=0
done
if [ "$order" = "$sent" ] && [ "$increasing" = 1 ]; then
  f5=1
  pass "F5 the timeline keeps the order: $order(${times[*]})"
else
  fail "F5 sent '$sent', the timeline has '$order' at ${times[*]:-no times}"
fi
api_row=''
find_move "$drag_issue" Shape "$base" && api_row=$row

# card_status <item id>
card_status() {
  gql -f query='query($id:ID!){node(id:$id){... on ProjectV2Item{fieldValueByName(name:"Status"){
      ... on ProjectV2ItemFieldSingleSelectValue{name}}}}}' -f id="$1" -q '.data.node.fieldValueByName.name'
}

# The one-second INFO, F7 and F8 must not decide the run: the two functions below report a failure
# and return, never exit, so that F4 still runs.
check_close() {
  local out id type at closed_issue closed_item actor login auto
  new_issue "close me" || { fail "F7 not run: no issue for it"; return; }
  closed_issue=$issue_id closed_item=$item_id
  move "$closed_item" Backlog
  sleep 5

  # INFO: one request, so likely one second; the order sent is the reverse of F5's
  if base=$(event_ids "$closed_issue"); then
    out=$(gql -f query='mutation($project:ID!,$item:ID!,$field:ID!,$option:String!,$id:ID!,$label:ID!,$body:String!){
        first:addLabelsToLabelable(input:{labelableId:$id,labelIds:[$label]}){clientMutationId}
        second:addComment(input:{subjectId:$id,body:$body}){clientMutationId}
        third:updateProjectV2ItemFieldValue(input:{projectId:$project,itemId:$item,fieldId:$field,
          value:{singleSelectOptionId:$option}}){clientMutationId}}' \
      -f project="$project_id" -f item="$closed_item" -f field="$field_id" \
      -f option="$(id_of Analyze "$columns")" -f id="$closed_issue" -f label="$label_id" \
      -f body="$tag comment") || info "one-request writes failed: $out"
    await 30 find_move "$closed_issue" Analyze "$base" || info "no event for the move to Analyze within 30 s"
    if out=$(rows "$closed_issue"); then
      while IFS='|' read -r id type at _; do
        [[ " $base " == *" $id "* ]] || info "one request, sent label, comment, move; timeline: $at $type"
      done <<<"$out"
    fi
  else
    info "one-second order not tried: cannot read the timeline: $base"
  fi

  # F7
  base=$(event_ids "$closed_issue") || { fail "F7 not run: cannot read the timeline: $base"; return; }
  out=$(gql -f query='mutation($id:ID!){closeIssue(input:{issueId:$id}){clientMutationId}}' -f id="$closed_issue") ||
    { fail "F7 cannot close the issue: $out"; return; }
  if await 60 find_move "$closed_issue" Done "$base"; then
    IFS='|' read -r _ _ _ actor login auto _ <<<"$row"
    pass "F7 closing the issue moved the card to Done: actor=$actor/$login wasAutomated=$auto"
  else
    fail "F7 no move to Done in the timeline within 60 s of closing; the card says: $(card_status "$closed_item")"
  fi
}

# issue_closed <issue id>: sets row to the closing event once the issue is closed
issue_closed() {
  local out
  out=$(rows "$1") || return 1
  row=$(grep -F '|ClosedEvent|' <<<"$out")
  [ -n "$row" ]
}

# F8
check_done_move() {
  local done_issue done_item actor login
  new_issue "move me to Done" || { fail "F8 not run: no issue for it"; return; }
  done_issue=$issue_id done_item=$item_id
  move "$done_item" Backlog
  sleep 5
  if move "$done_item" Done && await 60 issue_closed "$done_issue"; then
    IFS='|' read -r _ _ _ actor login _ <<<"$row"
    pass "F8 moving the card to Done closed the issue: actor=$actor/$login"
  else
    fail "F8 the issue was not closed within 60 s of moving its card to Done"
  fi
}

check_close
check_done_move

# F4
move "$drag_item" Backlog
sleep 10
base=$(event_ids "$drag_issue") || die "cannot read the timeline: $base"
echo
echo "ACTION NEEDED, within $((drag_seconds / 60)) minutes, by a person in a browser:"
if [ -n "$view_url" ]; then
  echo "  1. open $view_url"
else
  echo "  1. open $project_url and set the view's layout to Board"
fi
echo "  2. drag the card \"$tag DRAG ME\" from the Backlog column to the Frame column"
echo
end=$((SECONDS + drag_seconds)) told=$SECONDS reported=" $base"
drag_row='' read_error='' error_told=''
while :; do
  if find_move "$drag_issue" Frame "$base"; then
    drag_row=$row
    break
  fi
  if out=$(rows "$drag_issue"); then
    read_error=''
    while IFS='|' read -r id type _ _ _ _ previous status _; do
      [[ $type == ProjectV2ItemStatusChangedEvent && "$reported " != *" $id "* ]] || continue
      reported="$reported $id"
      [ "$status" = Frame ] || info "saw a move '$previous' -> '$status'; still waiting for one to Frame"
    done <<<"$out"
  else
    read_error=$out
    [ -n "$error_told" ] || info "cannot read the timeline, still trying: $out"
    error_told=1
  fi
  [ "$SECONDS" -lt "$end" ] || break
  if [ $((SECONDS - told)) -ge 60 ]; then
    told=$SECONDS
    echo "waiting for the drag, $(((end - SECONDS) / 60 + 1)) minutes left"
  fi
  sleep 5
done

shown='' shown_by=''
if [ -n "$drag_row" ]; then
  IFS='|' read -r shown _ _ actor login auto previous status url _ <<<"$drag_row"
  shown_by="a person's drag"
  if [ "$actor" = User ] && [ "$auto" = false ] && [ "$url" = "$project_url" ]; then
    f4=1
    pass "F4 the drag is a ProjectV2ItemStatusChangedEvent: actor=$actor/$login '$previous'->'$status' wasAutomated=$auto project=$url"
  else
    fail "F4 the drag's event has actor=$actor/$login wasAutomated=$auto project=$url, wanted a User, wasAutomated=false and $project_url"
  fi
else
  fail "F4 no move to Frame appeared within $((drag_seconds / 60)) minutes${read_error:+; the last read of the timeline failed: $read_error}"
fi

if [ -n "$api_row" ]; then
  IFS='|' read -r id _ _ actor login auto previous status url _ <<<"$api_row"
  [ -n "$shown" ] || shown=$id shown_by="an API write"
  want=false against="a User, this project and wasAutomated=false"
  if [ -n "$drag_row" ]; then
    IFS='|' read -r _ _ _ _ _ want _ <<<"$drag_row"
    against="the drag's (wasAutomated=$want)"
  fi
  if [ "$actor" = User ] && [ "$url" = "$project_url" ] && [ "$auto" = "$want" ]; then
    pass "F6 an API write gives the same event as $against: actor=$actor/$login '$previous'->'$status'"
  else
    fail "F6 an API write gives actor=$actor/$login wasAutomated=$auto project=$url, compared with $against"
  fi
else
  fail "F6 an API write gave no ProjectV2ItemStatusChangedEvent"
fi

if [ -n "$shown" ]; then
  info "raw JSON of the move event made by $shown_by:"
  raw_event "$drag_issue" "$shown"
fi

[ "$f4" = 1 ] && [ "$f5" = 1 ]
