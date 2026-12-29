#!/usr/bin/env bash
# Usage: source scripts/inventory/backends/github-issues/setup.sh
#   github_issues_setup_check <repository-url> <checkout>
#   github_issues_setup_labels <repository-url> [<label>...]
#   github_project_setup_create <repository-url> <title>
#   github_project_setup_private <repository-url> <github-project-id>
#   github_project_setup_columns <github-project-url> [new]
#   github_project_setup_view <github-project-url>
#   github_project_setup_board <github-project-url> [new]
# The GitHub side of `sherpa init`; github_project is the GitHub project, never sherpa's own board.
# Input:  <repository-url> as settings_backend gives it; <checkout> is the code checkout on this
#   machine; <github-project-url> is the project's page without a view; `new` says create has just
#   made that project. Needs gh, git and yq; the github_project_setup_* functions need the gh scope
#   `project` to write.
# Output: check writes nothing: it needs a gh login for the host, write or admin permission on the
#   repository, issues enabled, and an `origin` remote on <checkout>. labels creates the listed
#   labels (default GITHUB_ISSUES_LABELS; a github-projects board passes GITHUB_PROJECT_LABELS) that
#   the repository lacks and leaves existing labels as they are.
#   create makes a project under the repository's owner, linked to the repository, and prints
#   "<url> <id> <public>"; private makes such a project private. When the create call fails for
#   another reason than a missing permission, or its answer has no URL, create also says that a
#   project titled <title> may exist under the owner, to check there and pass it with
#   --backend-project.
#   columns does nothing when the Status field has a column for each of STAGES. Else it writes only
#   when the project has no card at all (archived, closed and draft ones count): the options become
#   exactly the six stage columns. Todo is renamed to Backlog (an existing Backlog wins) and every
#   column named like a stage keeps its id, so automations still point at it. It prints "set" when
#   it wrote, names every column it removed (with `new`, not GitHub's default "In Progress"), and
#   warns when a Todo or Done column was missing or removed.
#   view adds a board view showing Title and Labels and prints its URL.
#   board runs columns, then looks for a board view that shows Labels: none is added when this call
#   set the columns, else only a warning with the manual clicks. A view that cannot be added is a
#   warning too. It warns when the "Item closed" or "Auto-close issue" automation is off.
#   A failure prints one line on stderr; a missing permission gives GitHub's error and the
#   `gh auth refresh -s project` to run. Warnings go to stderr and do not fail the call.
# Exit:   0; 1 a check or a GitHub call failed, or the columns are wrong on a project that has cards
#   or whose cards cannot be counted. Sourced only; never run directly. Safe under set -euo pipefail.

source "$(dirname "${BASH_SOURCE[0]}")/read-project.sh"

GITHUB_ISSUES_LABELS=(sherpa:frame sherpa:shape sherpa:implement sherpa:analyze sherpa:waiting sherpa:running)
GITHUB_PROJECT_LABELS=(sherpa:waiting sherpa:running)  # the card's column is the stage

_github_issues_setup_api() { # <host> <gh api args...>: the response, or gh's error line and 1
  local host=$1 out err rc=0; shift
  err=$(mktemp) || return 1
  out=$(gh api --hostname "$host" "$@" 2>"$err") || { out=$(head -n 1 "$err"); rc=1; }
  rm -f "$err"
  printf '%s\n' "$out"
  return "$rc"
}

github_issues_setup_check() {
  local url=$1 checkout=$2 host slug out login permission
  host=${url#https://}; host=${host%%/*}; slug=${url#https://*/}
  command -v gh >/dev/null 2>&1 || { echo "github-issues: gh is not installed" >&2; return 1; }
  gh auth status --hostname "$host" >/dev/null 2>&1 ||
    { echo "github-issues: gh is not logged in to $host (run: gh auth login --hostname $host)" >&2; return 1; }
  out=$(_github_issues_setup_api "$host" "repos/$slug") ||
    { echo "github-issues: cannot read $slug: $out" >&2; return 1; }
  [ "$(yq -p=json '.has_issues' <<<"$out")" = true ] ||
    { echo "github-issues: issues are disabled on $slug" >&2; return 1; }
  out=$(_github_issues_setup_api "$host" user) ||
    { echo "github-issues: cannot read the gh account on $host: $out" >&2; return 1; }
  login=$(yq -p=json '.login' <<<"$out") || return 1
  # GitHub answers this only to accounts with write access, so a failed call means no access too.
  # Only an admin or write answer passes: a silent failure or an unreadable answer is refused.
  permission=
  if out=$(_github_issues_setup_api "$host" "repos/$slug/collaborators/$login/permission"); then
    permission=$(yq -p=json '.permission' <<<"$out") || permission=
    out="permission is ${permission:-unknown}"
  fi
  case $permission in
    admin | write) ;;
    *) echo "github-issues: no write access to $slug: ${out:-the permission call failed}" >&2; return 1 ;;
  esac
  git -C "$checkout" remote get-url origin >/dev/null 2>&1 ||
    { echo "github-issues: the code checkout has no 'origin' remote: $checkout" >&2; return 1; }
}

github_issues_setup_labels() {
  local url=$1 host slug out have label
  shift
  local wanted=("$@")
  [ $# -gt 0 ] || wanted=("${GITHUB_ISSUES_LABELS[@]}")
  host=${url#https://}; host=${host%%/*}; slug=${url#https://*/}
  out=$(_github_issues_setup_api "$host" --paginate "repos/$slug/labels?per_page=100") ||
    { echo "github-issues: cannot read the labels of $slug: $out" >&2; return 1; }
  # GitHub label names ignore case
  have=$(yq -p=json '.[].name' <<<"$out" | tr '[:upper:]' '[:lower:]') || return 1
  for label in "${wanted[@]}"; do
    ! grep -qxF -- "$label" <<<"$have" || continue
    out=$(_github_issues_setup_api "$host" --method POST "repos/$slug/labels" -f "name=$label" \
      -f color=5319e7 -f "description=Used by sherpa loop") ||
      { echo "github-issues: cannot create the label $label on $slug: $out" >&2; return 1; }
  done
}

# A caller that sets github_project_lost has it added to the line, unless a permission is missing.
_github_project_setup_api() { # <host> <what> <gh api graphql args...>: the answer, or one line and 1
  local host=$1 what=$2 out hint=${github_project_lost:-}; shift 2
  out=$(_github_issues_setup_api "$host" graphql "$@") || {
    case $out in
      *"required scopes"* | *INSUFFICIENT_SCOPES* | *FORBIDDEN* | *permission* | *"not accessible"*)
        hint="; run: gh auth refresh -s project"
        [ "$host" = github.com ] || hint+=" -h $host" ;;
    esac
    echo "github-issues: cannot $what: $out$hint" >&2
    return 1
  }
  printf '%s\n' "$out"
}

# the project's id, Status field, fields, views and automations, as GitHub's JSON
_github_project_setup_state() { # <github-project-url>
  local url=${1%/} re='^https://([A-Za-z0-9.-]+)/(users|orgs)/([A-Za-z0-9_-]+)/projects/([0-9]+)$'
  local host kind=user owner number query out
  [[ $url =~ $re ]] || { echo "github-issues: not a GitHub project URL" >&2; return 1; }
  host=${BASH_REMATCH[1]} owner=${BASH_REMATCH[3]} number=${BASH_REMATCH[4]}
  [ "${BASH_REMATCH[2]}" = users ] || kind=organization
  printf -v query 'query($owner:String!,$number:Int!){owner:%s(login:$owner){projectV2(number:$number){id
    field(name:"Status"){...on ProjectV2SingleSelectField{id options{id name}}}
    fields(first:50){nodes{...on ProjectV2FieldCommon{id name}}}
    views(first:50){nodes{layout configuration{visibleFields(first:50){nodes{...on ProjectV2FieldCommon{name}}}}}}
    workflows(first:50){nodes{name enabled}}}}}' "$kind"
  out=$(_github_project_setup_api "$host" "read the project $url" -f "query=$query" \
    -f "owner=$owner" -F "number=$number") || return 1
  [ "$(yq -p=json -oy '.data.owner.projectV2.id | tag' <<<"$out" 2>/dev/null)" = '!!str' ] ||
    { echo "github-issues: incomplete answer for the project $url" >&2; return 1; }
  printf '%s\n' "$out"
}

github_project_setup_create() { # <repository-url> <title>: prints "<url> <id> <public>"
  local repository=$1 title=$2 host slug out ids repo_id owner_id made lost
  host=${repository#https://}; host=${host%%/*}; slug=${repository#https://*/}
  out=$(_github_project_setup_api "$host" "read $slug" \
    -f 'query=query($owner:String!,$name:String!){repository(owner:$owner,name:$name){id owner{id}}}' \
    -f "owner=${slug%/*}" -f "name=${slug#*/}") || return 1
  ids=$(yq -p=json -oy '[.data.repository.id // "", .data.repository.owner.id // ""] | join(" ")' <<<"$out") ||
    return 1
  read -r repo_id owner_id <<<"$ids"
  [ -n "$owner_id" ] || { echo "github-issues: cannot read the ids of $slug" >&2; return 1; }
  # GitHub may make the project and lose the answer: a second run must not make another one
  lost="; a project titled \"$title\" may exist under ${slug%/*}: check there first, and pass it with --backend-project <url>"
  out=$(github_project_lost=$lost _github_project_setup_api "$host" "create a project for $slug" \
    -f 'query=mutation($owner:ID!,$title:String!,$repo:ID!){createProjectV2(input:{ownerId:$owner,title:$title,repositoryId:$repo}){projectV2{id url public}}}' \
    -f "owner=$owner_id" -f "title=$title" -f "repo=$repo_id") || return 1
  made=$(yq -p=json -oy '.data.createProjectV2.projectV2 | [.url, .id, .public] | join(" ")' <<<"$out") || made=
  [[ $made =~ ^https://[^\ ]+\ [^\ ]+\ (true|false)$ ]] ||
    { echo "github-issues: no URL for the new project$lost" >&2; return 1; }
  echo "$made"
}

github_project_setup_private() { # <repository-url> <github-project-id>
  local host=${1#https://}; host=${host%%/*}
  _github_project_setup_api "$host" "make the new project private (do it in its settings)" \
    -f 'query=mutation($id:ID!){updateProjectV2(input:{projectId:$id,public:false}){clientMutationId}}' \
    -f "id=$2" >/dev/null
}

# the id of the column <name> in "<id> <name>" lines, or nothing
_github_project_column_id() { # <name> <lines>
  awk -v want="$1" '{ id = $1; sub(/^[^ ]+ /, ""); if ($0 == want) { print id; exit } }' <<<"$2"
}

github_project_setup_columns() { # <github-project-url> [new]: prints "set" when it wrote
  local url=$1 new=${2:-} host state why count field_id have stage name color id options= kept missing=0
  local names option removed= renamed=
  host=${url#https://}; host=${host%%/*}
  # read first: a missing permission is reported with the scope that setup needs
  state=$(_github_project_setup_state "$url") || return 1
  why=$(github_project_columns "$url" 2>&1) && return 0
  count=$(github_project_card_count "$url" 2>&1) || { echo "$count" >&2; return 1; }
  [ "$count" = 0 ] || {
    echo "$why; it has $count card(s), so init changes no column: add them by hand, or use an empty project" >&2
    return 1
  }
  field_id=$(yq -p=json -oy '.data.owner.projectV2.field.id // ""' <<<"$state") || return 1
  [ -n "$field_id" ] || { echo "$why" >&2; return 1; }
  # "<id> <name>" per column; have is the same in lower case
  names=$(yq -p=json -oy '.data.owner.projectV2.field.options[] | .id + " " + .name' <<<"$state") || return 1
  have=$(awk '{ id = $1; sub(/^[^ ]+ /, ""); print id " " tolower($0) }' <<<"$names") || return 1
  for stage in "${STAGES[@]}"; do
    case $stage in
      backlog) color=GRAY ;; frame) color=BLUE ;; shape) color=PURPLE ;;
      implement) color=YELLOW ;; analyze) color=ORANGE ;; *) color=GREEN ;;
    esac
    id=$(_github_project_column_id "$stage" "$have")
    [ -n "$id" ] || missing=1
    if [ -z "$id" ] && [ "$stage" = backlog ]; then
      id=$(_github_project_column_id todo "$have")
      [ -z "$id" ] || renamed=todo
    fi
    [[ $id =~ ^[A-Za-z0-9_=:-]*$ ]] || { echo "github-issues: unexpected column id on $url" >&2; return 1; }
    name=${stage^}
    options+="${options:+,}{${id:+id:\"$id\",}name:\"$name\",color:$color,description:\"\"}"
  done
  # no column is missing, so the check failed for another reason: write nothing
  [ "$missing" = 1 ] || { echo "$why" >&2; return 1; }
  # Todo is lost when the project has none, or has a Backlog beside it
  kept=1
  [ -n "$(_github_project_column_id todo "$have")" ] && [ -z "$(_github_project_column_id backlog "$have")" ] &&
    [ -n "$(_github_project_column_id done "$have")" ] || kept=0
  _github_project_setup_api "$host" "set the columns of $url" \
    -f "query=mutation(\$field:ID!){updateProjectV2Field(input:{fieldId:\$field,singleSelectOptions:[$options]}){clientMutationId}}" \
    -f "field=$field_id" >/dev/null || return 1
  while read -r id option; do
    name=$(tr '[:upper:]' '[:lower:]' <<<"$option")
    [ -n "$name" ] && ! printf '%s\n' "${STAGES[@]}" "$renamed" | grep -qxF -- "$name" || continue
    [ "$new" != new ] || [ "$name" != "in progress" ] || continue
    removed+="${removed:+, }${option//[[:cntrl:]]/}"
  done <<<"$names"
  [ -z "$removed" ] || echo "github-issues: warning: removed the column(s) $removed from $url" >&2
  [ "$kept" = 1 ] ||
    echo "github-issues: warning: a Todo or Done column was missing or removed; point GitHub's automations at the new columns: $url/workflows" >&2
  echo set
}

github_project_setup_view() { # <github-project-url>: adds the board view, prints its URL
  local url=${1%/} host state ids github_project_id title_id labels_id out made
  host=${url#https://}; host=${host%%/*}
  state=$(_github_project_setup_state "$url") || return 1
  ids=$(yq -p=json -oy '.data.owner.projectV2 | [.id,
      (.fields.nodes[] | select(.name == "Title") | .id) // "-",
      (.fields.nodes[] | select(.name == "Labels") | .id) // "-"] | join(" ")' <<<"$state") || return 1
  read -r github_project_id title_id labels_id <<<"$ids"
  [ "$title_id" != - ] && [ "$labels_id" != - ] ||
    { echo "github-issues: the project $url has no Title or Labels field" >&2; return 1; }
  out=$(_github_project_setup_api "$host" "add a board view to $url" \
    -f 'query=mutation($github_project:ID!,$title:ID!,$labels:ID!){createProjectV2View(input:{projectId:$github_project,name:"sherpa",layout:BOARD_LAYOUT,configuration:{visibleFieldIds:[$title,$labels]}}){projectV2View{number layout configuration{visibleFields(first:20){nodes{... on ProjectV2FieldCommon{name}}}}}}}' \
    -f "github_project=$github_project_id" -f "title=$title_id" -f "labels=$labels_id") || return 1
  made=$(yq -p=json -oy '.data.createProjectV2View.projectV2View |
      select(.layout == "BOARD_LAYOUT" and ([.configuration.visibleFields.nodes[].name] | any_c(. == "Labels"))) |
      .number' <<<"$out") || made=
  [ -n "$made" ] || { echo "github-issues: the new view of $url does not show a board with Labels" >&2; return 1; }
  echo "$url/views/$made"
}

github_project_setup_board() { # <github-project-url> [new]
  local url=${1%/} wrote state shown why automation then_not on
  wrote=$(github_project_setup_columns "$url" "${2:-}") || return 1
  state=$(_github_project_setup_state "$url") || return 1
  shown=$(yq -p=json -oy '.data.owner.projectV2.views.nodes[] | select(.layout == "BOARD_LAYOUT") |
      .configuration.visibleFields.nodes[] | select(.name == "Labels") | .name' <<<"$state") || return 1
  if [ -z "$shown" ]; then
    why=
    if [ "$wrote" != set ] || ! why=$(github_project_setup_view "$url" 2>&1); then
      echo "github-issues: warning: ${why:+$why; }no board view shows Labels; open $url, choose New view, set its layout to Board, turn on Labels under Fields, and save the view" >&2
    fi
  fi
  for automation in "Item closed" "Auto-close issue"; do
    on=$(A=$automation yq -p=json -oy '.data.owner.projectV2.workflows.nodes[] |
        select(.name == strenv(A) and .enabled == true) | .name' <<<"$state") || return 1
    [ -z "$on" ] || continue
    then_not="closing an issue will not move its card to Done"
    [ "$automation" = "Item closed" ] || then_not="moving a card to Done will not close its issue"
    echo "github-issues: warning: the automation \"$automation\" is off, so $then_not; turn it on at $url/workflows" >&2
  done
}
