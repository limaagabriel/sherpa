#!/usr/bin/env bash
# Usage: symlink as `gh`, first on PATH, with FAKE_GH_DIR set. Answers only what the tests need:
#   gh auth status --hostname <host>
#   gh fake move <owner>/<repo> <n> <project-url> <column> <login> [User|Bot]
#   gh fake close <owner>/<repo> <n>        not gh: what a person or an app does on GitHub. move puts
#                                           the issue's card on the project (added when it has none)
#                                           in <column> and appends the move to the timeline; close
#                                           closes the issue. Both run the project's workflows below.
#                                           Neither is in writes.log.
#   gh project ...                          always fails; in writes.log as "PROJECT <args>"
#   gh api [--hostname <host>] [--method <method>] [--paginate] [-f <key>=<value>]... <path>
#     [-F <key>=@<file>]                    the value is the file's content
#     GET user, repos/<o>/<r>, repos/<o>/<r>/collaborators/<user>/permission,
#     GET and POST repos/<o>/<r>/labels
#     GET repos/<o>/<r>/issues?state=open&labels=<label>
#     POST repos/<o>/<r>/issues/<n>/comments, body=; POST .../issues/<n>/labels, labels[]=;
#     DELETE .../issues/<n>/labels/<label>; PATCH .../issues/<n>, state=closed. They change the
#     issue's files below: a new label or a removed one appends its timeline event by `login`.
#   gh api [--hostname <host>] graphql -f query='query...' -f owner=<o> -f name=<r> -F number=<n>
#     [-f after=<cursor>]                   one issue with one page of its timeline. Card moves are
#                                           in it, and projectItems in the issue, only when the
#                                           query asks for them
#   gh api [--hostname <host>] graphql -f query='...owner:user|organization(...){projectV2(...'
#     -f owner=<o> -F number=<n> [-f after=<cursor>]
#                                           a project's Status field, or its cards: one page of 100,
#                                           none for first:0. Archived cards are counted and listed
#                                           only with archivedStates:[ARCHIVED,NOT_ARCHIVED]
#   gh api [--hostname <host>] graphql -f query='...workflows(...' -f owner=<o> -F number=<n>
#                                           a project's id, Status field, fields, views and
#                                           workflows, as `sherpa init` reads them
#   gh api [--hostname <host>] graphql -f query='...{id owner{id}}}' -f owner=<o> -f name=<r>
#   gh api [--hostname <host>] graphql -f query='mutation...' ...
#                                           only what `sherpa init` sends: createProjectV2,
#                                           updateProjectV2 (public:false), updateProjectV2Field
#                                           (the Status options) and createProjectV2View
# Input:  state under FAKE_GH_DIR:
#   hosts                                   the hosts gh is logged in to, one per line
#   login                                   the logged-in account
#   repos/<owner>/<repo>/                   the repository exists when the folder does
#   repos/<owner>/<repo>/has_issues         true|false (no file = true)
#   repos/<owner>/<repo>/owner_type         Organization (no file = a user)
#   repos/<owner>/<repo>/permission/<user>  admin|write|read|none (no file = read), or missing: 404,
#                                           not an account. A bot's <user> ends in [bot].
#   repos/<owner>/<repo>/permission_readable  exists: accounts without write access get a permission
#                                           answer too, not a 403
#   repos/<owner>/<repo>/labels             one label name per line
#   repos/<owner>/<repo>/issues/<n>/issue.json  the issue's GraphQL fields except timelineItems,
#                                           one JSON object
#   repos/<owner>/<repo>/issues/<n>/timeline    one GraphQL timeline node per line, oldest first
#   repos/<owner>/<repo>/issues/<n>/cards       one GraphQL projectItems node per line: the issue's
#                                           cards on GitHub projects (no file = none)
#   repos/<owner>/<repo>/issues/<n>/page_size   timeline nodes per page (default 100)
#   repos/<owner>/<repo>/issues/<n>/response.<offset>  printed as the answer for the page that
#                                           starts after <offset> nodes, instead of the built one
#   repos/<owner>/<repo>/issues/<n>/labels      the labels it carries now, one per line. The issue is
#                                           listed while issue.json says OPEN and one matches
#   projects/users|orgs/<owner>/<n>/        the project exists when the folder does
#   projects/.../item_closed                exists: the workflow "Item closed": closing an issue moves
#                                           its card to Done, by the Bot github-project-automation
#   projects/.../auto_close                 exists: the workflow "Auto-close issue": moving a card to
#                                           Done closes its issue (on GitHub by the mover, in an event
#                                           this fake does not keep, as no query asks for it)
#   projects/.../columns                    one Status column per line: <name>, or <name> TAB <id>
#                                           (no id = opt-<name in lower case, "-" for spaces>; no
#                                           file = no field)
#   projects/.../views                      one view per line: <layout> <visible field names with ,>
#   projects/.../title, repository          what createProjectV2 was given
#   projects/.../public                     exists: the project is public
#   projects/.../items                      one GraphQL items node per line, in board order
#   projects/.../page_size                  cards per page (default 100)
#   projects/.../response.<offset>          printed as the answer for the page of cards that starts
#                                           after <offset> cards, instead of the built one
#   no_project_scope                        exists: project queries fail as without read:project,
#                                           and project mutations as without project
#   no_project_write                        exists: only project mutations fail (read:project only)
#   new_public                              exists: createProjectV2 makes a public project
#   fail_mutation                           mutation names, one per line: each gets HTTP 502
#   repos/<owner>/<repo>/issues/<n>/pull_request  exists: the listed item is a pull request
#   fail                                    lines "<METHOD> <path glob> [how]": such a call gets
#                                           HTTP 502; how = silent: exits 1 printing nothing;
#                                           garbage: exits 0 with cut-off JSON; empty: exits 0
#                                           printing nothing
#   writes_left                             how many more writes succeed; the rest get HTTP 502
# Output: response JSON on stdout, shaped like GitHub's; a list without --paginate is one page of
#   per_page items (30 by default, at most 100). Every call that is not a GET or a GraphQL query is
#   appended to FAKE_GH_DIR/writes.log as "<METHOD> <path> <key>=<value> ..." before it can fail;
#   a GraphQL mutation is put on one line.
#   FAKE_GH_DIR/query holds the text of the last GraphQL query.
# Exit:   0; 1 for an error response (body on stdout, "gh: <message> (HTTP <status>)" on stderr, as
#   gh does), a host that is not logged in, or a call this fake does not know.
set -euo pipefail
state=${FAKE_GH_DIR:?fake-gh: FAKE_GH_DIR is not set}

die() { echo "fake-gh: $*" >&2; exit 1; }
json() { local s=${1//\\/\\\\}; printf '"%s"' "${s//\"/\\\"}"; }
http_error() { # <status> <message> [<errors JSON>]
  printf '{"message":%s%s,"documentation_url":"https://docs.github.com/rest","status":"%s"}' \
    "$(json "$2")" "${3:+,\"errors\":$3}" "$1"
  echo "gh: $2 (HTTP $1)" >&2
  exit 1
}
logged_in() { grep -qxF -- "$1" "$state/hosts" 2>/dev/null; }
permission() { cat "$repo/permission/$1" 2>/dev/null || echo read; } # <user>
can_push() { case $(permission "$1") in admin | write) return 0 ;; *) return 1 ;; esac; }
label() { # <name>
  printf '{"id":1,"name":%s,"color":"ededed","default":false,"description":""}' "$(json "$1")"
}

project_dir() { # <project-url>
  [[ $1 =~ /(users|orgs)/([^/]+)/projects/([0-9]+)$ ]] || die "not a project URL: $1"
  echo "$state/projects/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}/${BASH_REMATCH[3]}"
}
# Both read the caller's slug, n and issue.
set_card() { # <project-url> <column>: the card and the project's list of cards
  local dir added=2026-01-01T10:00:00Z open=OPEN
  dir=$(project_dir "$1")
  [ ! -f "$issue/cards" ] || added=$(sed -n 's/.*"createdAt":"\([^"]*\)".*/\1/p' "$issue/cards")
  ! grep -q '"state":"CLOSED"' "$issue/issue.json" || open=CLOSED
  printf '{"createdAt":"%s","isArchived":false,"project":{"url":"%s"},"fieldValueByName":{"name":"%s"}}\n' \
    "$added" "$1" "$2" >"$issue/cards"
  grep -v "\"content\":{\"number\":$n,.*\"nameWithOwner\":\"$slug\"" "$dir/items" >"$dir/items.new" 2>/dev/null || true
  printf '{"type":"ISSUE","isArchived":false,"fieldValueByName":{"name":"%s"},"content":{"number":%s,"state":"%s","repository":{"nameWithOwner":"%s"}}}\n' \
    "$2" "$n" "$open" "$slug" >>"$dir/items.new"
  mv "$dir/items.new" "$dir/items"
}
move_card() { # <project-url> <column> <login> <actor type>
  set_card "$1" "$2"
  printf '{"__typename":"ProjectV2ItemStatusChangedEvent","createdAt":"%s","actor":{"__typename":"%s","login":"%s"},"status":"%s","project":{"url":"%s"}}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$4" "$3" "$2" "$1" >>"$issue/timeline"
}
close_now() { # closes an open issue, then "Item closed" on each project that has it on
  local url column
  grep -q '"state":"OPEN"' "$issue/issue.json" || return 0
  sed 's/"state":"OPEN"/"state":"CLOSED"/' "$issue/issue.json" >"$issue/issue.new"
  mv "$issue/issue.new" "$issue/issue.json"
  [ -f "$issue/cards" ] || return 0
  url=$(sed -n 's/.*"project":{"url":"\([^"]*\)".*/\1/p' "$issue/cards")
  column=$(sed -n 's/.*"fieldValueByName":{"name":"\([^"]*\)".*/\1/p' "$issue/cards")
  set_card "$url" "$column" # the list says CLOSED, whatever the workflow does
  [ ! -f "$(project_dir "$url")/item_closed" ] || [ "${column,,}" = done ] ||
    move_card "$url" Done github-project-automation Bot
}

column_id() { # <a line of columns>: its id
  local name=${1%%$'\t'*}
  [[ $1 == *$'\t'* ]] && { echo "${1#*$'\t'}"; return; }
  name=${name,,}
  echo "opt-${name// /-}"
}
id_dir() { # <PVT|FLD>:<users|orgs>:<owner>:<n>: the project's folder
  local IFS=:
  # shellcheck disable=SC2086
  set -- $1
  echo "$state/projects/${2:-}/${3:-}/${4:-}"
}
graphql_error() { # <type> <message>
  printf '{"errors":[{"type":"%s","message":%s}]}' "$1" "$(json "$2")"
  echo "gh: $2" >&2
  exit 1
}
scope_error() { # <scope>
  graphql_error INSUFFICIENT_SCOPES "Your token has not been granted the required scopes to execute this query. The 'projectV2' field requires one of the following scopes: ['$1']."
}
mutation() { # <text>: what sherpa init sends
  local text=$1 name kind owner n dir id line columns='' option option_id option_re
  [[ $text =~ \{[[:space:]]*([A-Za-z0-9]+)\( ]] || die "unsupported: graphql mutation"
  name=${BASH_REMATCH[1]}
  case $name in
    createProjectV2 | updateProjectV2 | updateProjectV2Field | createProjectV2View) ;;
    *) die "unsupported: graphql mutation $name" ;;
  esac
  ! grep -qxF -- "$name" "$state/fail_mutation" 2>/dev/null || http_error 502 "Server Error"
  [ ! -f "$state/no_project_scope" ] && [ ! -f "$state/no_project_write" ] || scope_error project
  case $name in
    createProjectV2)
      id=$(field owner) kind=users
      [[ $id != O:* ]] || kind=orgs
      owner=${id#?:} n=1
      [[ $(field repo) == R:* ]] || die "unsupported: createProjectV2 without a repository"
      while [ -e "$state/projects/$kind/$owner/$n" ]; do n=$((n + 1)); done
      dir=$state/projects/$kind/$owner/$n
      mkdir -p "$dir"
      printf 'Todo\topt-todo\nIn Progress\topt-in-progress\nDone\topt-done\n' >"$dir/columns"
      echo "TABLE_LAYOUT Title" >"$dir/views"
      : >"$dir/item_closed"; : >"$dir/auto_close"; : >"$dir/items"
      field title >"$dir/title"
      id=$(field repo); echo "${id#R:}" >"$dir/repository"
      local public=false
      [ ! -f "$state/new_public" ] || { public=true; : >"$dir/public"; }
      printf '{"data":{"createProjectV2":{"projectV2":{"id":"PVT:%s:%s:%s","url":"https://%s/%s/%s/projects/%s","public":%s}}}}' \
        "$kind" "$owner" "$n" "$host" "$kind" "$owner" "$n" "$public" ;;
    updateProjectV2)
      [[ $text == *'public:false'* ]] || die "unsupported: updateProjectV2"
      dir=$(id_dir "$(field id)")
      [ -d "$dir" ] || graphql_error NOT_FOUND "Could not resolve to a ProjectV2."
      rm -f "$dir/public"
      printf '{"data":{"updateProjectV2":{"clientMutationId":null}}}' ;;
    updateProjectV2Field)
      dir=$(id_dir "$(field field)")
      [ -f "$dir/columns" ] || graphql_error NOT_FOUND "Could not resolve to a field."
      local ids=''
      while IFS= read -r line; do ids+="$(column_id "$line")"$'\n'; done <"$dir/columns"
      option_re='\{(id:"[^"]*",)?name:"[^"]*",color:[A-Z]+,description:""\}'
      while IFS= read -r option; do
        line=${option#*name:\"}; line=${line%%\"*}
        if [[ $option == '{id:'* ]]; then
          option_id=${option#\{id:\"}; option_id=${option_id%%\"*}
          grep -qxF -- "$option_id" <<<"$ids" || graphql_error UNPROCESSABLE "No such option: $option_id"
        else
          option_id=${line,,}; option_id=new-${option_id// /-}
        fi
        columns+="$line"$'\t'"$option_id"$'\n'
      done < <(grep -oE "$option_re" <<<"$text")
      [ -n "$columns" ] || die "unsupported: updateProjectV2Field without options"
      printf '%s' "$columns" >"$dir/columns"
      printf '{"data":{"updateProjectV2Field":{"clientMutationId":null}}}' ;;
    createProjectV2View)
      dir=$(id_dir "$(field github_project)")
      [ -d "$dir" ] || graphql_error NOT_FOUND "Could not resolve to a ProjectV2."
      [ "$(field title) $(field labels)" = "F_title F_labels" ] &&
        [[ $text == *'layout:BOARD_LAYOUT'*'visibleFieldIds:[$title,$labels]'* ]] ||
        die "unsupported: createProjectV2View"
      n=$(($(wc -l <"$dir/views" 2>/dev/null || echo 0) + 1))
      echo "BOARD_LAYOUT Title,Labels" >>"$dir/views"
      printf '{"data":{"createProjectV2View":{"projectV2View":{"number":%s,"layout":"BOARD_LAYOUT",' "$n"
      printf '"configuration":{"visibleFields":{"nodes":[{"name":"Title"},{"name":"Labels"}]}}}}}}' ;;
  esac
  exit 0
}
project_state() { # <project folder> <kind> <owner> <n>: what sherpa init reads
  local dir=$1 key="$2:$3:$4" sep l layout names name field=null workflow
  if [ -f "$dir/columns" ]; then
    sep= field="{\"id\":\"FLD:$key\",\"options\":["
    while IFS= read -r l; do
      field+="$sep{\"id\":$(json "$(column_id "$l")"),\"name\":$(json "${l%%$'\t'*}")}"; sep=,
    done <"$dir/columns"
    field+=']}'
  fi
  printf '{"data":{"owner":{"projectV2":{"id":"PVT:%s","field":%s,' "$key" "$field"
  printf '"fields":{"nodes":[{"id":"F_title","name":"Title"},{"id":"F_status","name":"Status"},'
  printf '{"id":"F_labels","name":"Labels"}]},"views":{"nodes":['
  sep=
  if [ -f "$dir/views" ]; then
    while read -r layout names; do
      printf '%s{"layout":"%s","configuration":{"visibleFields":{"nodes":[' "$sep" "$layout"
      sep=
      while IFS= read -r name; do
        printf '%s{"name":%s}' "$sep" "$(json "$name")"; sep=,
      done < <(tr ',' '\n' <<<"$names")
      printf ']}}}'; sep=,
    done <"$dir/views"
  fi
  printf ']},"workflows":{"nodes":['
  sep=
  for workflow in "item_closed Item closed" "auto_close Auto-close issue"; do
    l=false; [ ! -f "$dir/${workflow%% *}" ] || l=true
    printf '%s{"name":"%s","enabled":%s}' "$sep" "${workflow#* }" "$l"; sep=,
  done
  printf ']}}}}}'
}

host=github.com method= path= fields=() paginate=0
cmd=${1:-}; [ $# -eq 0 ] || shift
case $cmd in
  auth)
    [ "${1:-} ${2:-}" = "status --hostname" ] && [ $# -eq 3 ] || die "unsupported: auth $*"
    logged_in "$3" || die "not logged in to $3"
    exit 0 ;;
  fake)
    slug=${2:-} n=${3:-} issue=$state/repos/${2:-}/issues/${3:-}
    [ -d "$issue" ] || die "no issue: $*"
    case "${1:-} $#" in
      "move 6" | "move 7")
        move_card "$4" "$5" "$6" "${7:-User}"
        [ "${5,,}" != done ] || [ ! -f "$(project_dir "$4")/auto_close" ] || close_now ;;
      "close 3") close_now ;;
      *) die "unsupported: fake $*" ;;
    esac
    exit 0 ;;
  project)
    printf 'PROJECT %s\n' "$*" >>"$state/writes.log"
    die "unsupported command: project" ;;
  api) ;;
  *) die "unsupported command: $cmd" ;;
esac

while [ $# -gt 0 ]; do
  case $1 in
    --hostname) host=$2; shift 2 ;;
    --method | -X) method=$2; shift 2 ;;
    --paginate) paginate=1; shift ;;
    -f | --raw-field) fields+=("$2"); shift 2 ;;
    -F | --field)
      if [[ $2 == *=@* ]]; then
        content=$(cat "${2#*=@}" && printf x) || die "cannot read ${2#*=@}"
        fields+=("${2%%=@*}=${content%x}")
      else fields+=("$2"); fi
      shift 2 ;;
    -*) die "unsupported flag: $1" ;;
    *) [ -z "$path" ] || die "two paths: $path $1"; path=$1; shift ;;
  esac
done
per_page=30 page_re='[?&]per_page=([0-9]+)'
[[ $path =~ $page_re ]] && per_page=${BASH_REMATCH[1]}
[ "$per_page" -le 100 ] || per_page=100
labels='' labels_re='[?&]labels=([^&]+)'
[[ $path =~ $labels_re ]] && labels=${BASH_REMATCH[1]}
path=${path#/}; path=${path%%\?*}
[ -n "$method" ] || { [ ${#fields[@]} -eq 0 ] && method=GET || method=POST; }
logged_in "$host" || die "not logged in to $host"
field() { # <key>: the value of -f/-F <key>=, empty when absent
  local f
  for f in "${fields[@]}"; do [[ $f != "$1="* ]] || { printf '%s' "${f#*=}"; return 0; }; done
}
query=0
[[ $path != graphql ]] || [[ $(field query) != query[\(\{\ ]* ]] || query=1
if [ "$method" != GET ] && [ "$query" -ne 1 ]; then
  logged="$method $path ${fields[*]}"
  [[ $path != graphql ]] || logged=${logged//$'\n'/ }
  printf '%s\n' "$logged" >>"$state/writes.log"
  if [ -f "$state/writes_left" ]; then
    left=$(cat "$state/writes_left")
    [ "$left" -gt 0 ] || http_error 502 "Server Error"
    echo $((left - 1)) >"$state/writes_left"
  fi
fi
if [ -f "$state/fail" ]; then
  while read -r m glob how; do
    # shellcheck disable=SC2053  # the glob is meant to match as a pattern
    [[ $method == "$m" && $path == $glob ]] || continue
    case $how in
      silent) exit 1 ;;
      garbage) printf '{"data":{"repository":{"issue":{"number":1,'; exit 0 ;;
      empty) exit 0 ;;
    esac
    http_error 502 "Server Error"
  done <"$state/fail"
fi

login=$(cat "$state/login")
if [ "$method $path" = "GET user" ]; then
  printf '{"login":%s,"id":1,"type":"User"}' "$(json "$login")"
  exit 0
fi

if [ "$path" = graphql ]; then
  asked=$(field query)
  [ "$query" -eq 1 ] || mutation "$asked"
  if [[ $asked == *'{id owner{id}}}'* ]]; then
    repo=$state/repos/$(field owner)/$(field name) kind=U
    [ -d "$repo" ] || graphql_error NOT_FOUND "Could not resolve to a Repository."
    ! grep -qx Organization "$repo/owner_type" 2>/dev/null || kind=O
    printf '{"data":{"repository":{"id":"R:%s/%s","owner":{"id":"%s:%s"}}}}' \
      "$(field owner)" "$(field name)" "$kind" "$(field owner)"
    exit 0
  fi
  if [[ $asked == *'projectV2('* ]]; then
    printf '%s\n' "$asked" >"$state/query"
    kind=users; [[ $asked != *'owner:organization('* ]] || kind=orgs
    github_project=$state/projects/$kind/$(field owner)/$(field number)
    if [ -f "$state/no_project_scope" ]; then
      why="Your token has not been granted the required scopes to execute this query. The 'projectV2' field requires one of the following scopes: ['read:project']."
      printf '{"errors":[{"type":"INSUFFICIENT_SCOPES","message":%s}]}' "$(json "$why")"
      echo "gh: $why" >&2
      exit 1
    fi
    if [ ! -d "$github_project" ]; then
      why="Could not resolve to a ProjectV2 with the number $(field number)."
      printf '{"data":{"owner":{"projectV2":null}},"errors":[{"type":"NOT_FOUND","message":%s}]}' "$(json "$why")"
      echo "gh: $why" >&2
      exit 1
    fi
    if [[ $asked == *'workflows('* ]]; then
      project_state "$github_project" "$kind" "$(field owner)" "$(field number)"
      exit 0
    fi
    if [[ $asked == *'field(name:"Status")'* ]]; then
      answer=null
      if [ -f "$github_project/columns" ]; then
        sep= answer='{"__typename":"ProjectV2SingleSelectField","options":['
        while IFS= read -r l; do answer+="$sep{\"name\":$(json "${l%%$'\t'*}")}"; sep=,; done <"$github_project/columns"
        answer+=']}'
      fi
      printf '{"data":{"owner":{"projectV2":{"field":%s}}}}' "$answer"
      exit 0
    fi
    after=$(field after); offset=${after#c}; offset=${offset:-0}
    [ ! -f "$github_project/response.$offset" ] || { cat "$github_project/response.$offset"; exit 0; }
    nodes=$(cat "$github_project/items" 2>/dev/null || true)
    [[ $asked == *'archivedStates:[ARCHIVED,NOT_ARCHIVED]'* ]] ||
      nodes=$(grep -v '"isArchived":true' <<<"$nodes" || true)
    size=$(cat "$github_project/page_size" 2>/dev/null || echo 100)
    [[ $asked != *'items(first:0,'* ]] || size=0
    total=0
    [ -z "$nodes" ] || total=$(wc -l <<<"$nodes")
    more=false; [ "$total" -le $((offset + size)) ] || more=true
    printf '{"data":{"owner":{"projectV2":{"items":{"totalCount":%s,"pageInfo":{"hasNextPage":%s,"endCursor":"c%s"},"nodes":[' \
      "$total" "$more" "$((offset + size))"
    [ "$size" -eq 0 ] || sed -n "$((offset + 1)),$((offset + size))p" <<<"$nodes" | paste -sd, - | tr -d '\n'
    printf ']}}}}}'
    exit 0
  fi
  repo=$state/repos/$(field owner)/$(field name) n=$(field number) after=$(field after)
  offset=${after#c}; offset=${offset:-0}
  issue=$repo/issues/$n
  if [ ! -d "$issue" ]; then
    printf '{"data":{"repository":{"issue":null}},"errors":[{"type":"NOT_FOUND","message":"Could not resolve to an Issue with the number of %s."}]}' "$n"
    echo "gh: Could not resolve to an Issue with the number of $n." >&2
    exit 1
  fi
  [ ! -f "$issue/response.$offset" ] || { cat "$issue/response.$offset"; exit 0; }
  printf '%s\n' "$asked" >"$state/query"
  nodes=$(cat "$issue/timeline")
  [[ $asked == *PROJECT_V2_ITEM_STATUS_CHANGED_EVENT* ]] ||
    nodes=$(grep -v '"__typename":"ProjectV2ItemStatusChangedEvent"' <<<"$nodes" || true)
  size=$(cat "$issue/page_size" 2>/dev/null || echo 100)
  total=0
  [ -z "$nodes" ] || total=$(wc -l <<<"$nodes")
  more=false; [ "$total" -le $((offset + size)) ] || more=true
  head=$(cat "$issue/issue.json")
  head=${head%\}}
  if [[ $asked == *projectItems* ]]; then
    cards=0
    [ ! -f "$issue/cards" ] || cards=$(wc -l <"$issue/cards")
    next=false; [ "$cards" -le 100 ] || next=true
    head+=",\"projectItems\":{\"pageInfo\":{\"hasNextPage\":$next},\"nodes\":["
    [ ! -f "$issue/cards" ] || head+=$(head -n 100 "$issue/cards" | paste -sd, -)
    head+=']}'
  fi
  printf '{"data":{"repository":{"issue":%s,"timelineItems":{"pageInfo":{"hasNextPage":%s,"endCursor":"c%s"},"nodes":[' \
    "$head" "$more" "$((offset + size))"
  sed -n "$((offset + 1)),$((offset + size))p" <<<"$nodes" | paste -sd, - | tr -d '\n'
  printf ']}}}}}'
  exit 0
fi

[[ $path =~ ^repos/([^/]+)/([^/]+)(/(.*))?$ ]] || die "unsupported path: $path"
owner=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]} rest=${BASH_REMATCH[4]}
repo=$state/repos/$owner/$name
[ -d "$repo" ] || http_error 404 "Not Found"

event() { # <type> <more JSON fields>: appended to the timeline of $issue
  printf '{"__typename":"%s","createdAt":"%s",%s}\n' "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$2" >>"$issue/timeline"
}
actor() { printf '{"__typename":"User","login":%s}' "$(json "$login")"; }
if [[ $rest =~ ^issues/([0-9]+)(/|$) ]]; then
  issue=$repo/issues/${BASH_REMATCH[1]}
  [ -d "$issue" ] || http_error 404 "Not Found"
fi

case "$method $rest" in
  "POST issues/"*/comments)
    body=$(V=$(field body; printf x) yq -n -o=json -I=0 'strenv(V) | sub("x$"; "")')
    event IssueComment "\"lastEditedAt\":null,\"includesCreatedEdit\":false,\"editor\":null,\"author\":$(actor),\"body\":$body"
    printf '{"id":1}' ;;
  "POST issues/"*/labels)
    for f in "${fields[@]}"; do
      [[ $f == 'labels[]='* ]] || http_error 422 "Validation Failed"
      new=${f#*=}
      # a label the issue has already makes no event
      ! grep -qixF -- "$new" "$issue/labels" 2>/dev/null || continue
      printf '%s\n' "$new" >>"$issue/labels"
      event LabeledEvent "\"actor\":$(actor),\"label\":{\"name\":$(json "$new")}"
    done
    printf '[]' ;;
  "DELETE issues/"*/labels/*)
    old=${rest##*/}
    grep -qixF -- "$old" "$issue/labels" 2>/dev/null || http_error 404 "Label does not exist"
    grep -vixF -- "$old" "$issue/labels" >"$issue/labels.new" || true
    mv "$issue/labels.new" "$issue/labels"
    event UnlabeledEvent "\"actor\":$(actor),\"label\":{\"name\":$(json "$old")}"
    printf '[]' ;;
  "PATCH issues/"*)
    [ "$(field state)" = closed ] || http_error 422 "Validation Failed"
    n=${issue##*/} slug=$owner/$name
    close_now
    printf '{"state":"closed"}' ;;
  "GET ")
    admin=false push=false
    [ "$(permission "$login")" != admin ] || admin=true
    ! can_push "$login" || push=true
    printf '{"id":1,"name":%s,"full_name":%s,"private":false,"has_issues":%s,' \
      "$(json "$name")" "$(json "$owner/$name")" "$(cat "$repo/has_issues" 2>/dev/null || echo true)"
    printf '"permissions":{"admin":%s,"maintain":false,"push":%s,"triage":%s,"pull":true}}' \
      "$admin" "$push" "$push" ;;
  "GET collaborators/"*/permission)
    can_push "$login" || [ -f "$repo/permission_readable" ] ||
      http_error 403 "Must have push access to view collaborator permission."
    user=${rest#collaborators/}; user=${user%/permission}
    user=${user//%5B/[}; user=${user//%5D/]}
    p=$(permission "$user")
    [ "$p" != missing ] || http_error 404 "$user is not a user"
    printf '{"permission":"%s","role_name":"%s","user":{"login":%s,"type":"User"}}' "$p" "$p" "$(json "$user")" ;;
  "GET labels")
    sep= n=0
    printf '['
    if [ -f "$repo/labels" ]; then
      while IFS= read -r l; do
        [ "$paginate" -eq 1 ] || [ "$n" -lt "$per_page" ] || break
        printf '%s' "$sep"; label "$l"; sep=, n=$((n + 1))
      done <"$repo/labels"
    fi
    printf ']' ;;
  "GET issues")
    sep= n=0
    printf '['
    for d in "$repo"/issues/*; do
      grep -qixF -- "$labels" "$d/labels" 2>/dev/null && grep -q '"state":"OPEN"' "$d/issue.json" || continue
      [ "$paginate" -eq 1 ] || [ "$n" -lt "$per_page" ] || break
      pr=
      [ ! -e "$d/pull_request" ] || pr=',"pull_request":{}'
      printf '%s{"number":%s,"state":"open","labels":[%s]%s}' "$sep" "${d##*/}" "$(label "$labels")" "$pr"
      sep=, n=$((n + 1))
    done
    printf ']' ;;
  "POST labels")
    can_push "$login" || http_error 403 "Resource not accessible by integration"
    new=
    for f in "${fields[@]}"; do [[ $f != name=* ]] || new=${f#name=}; done
    [ -n "$new" ] || http_error 422 "Validation Failed"
    ! grep -qixF -- "$new" "$repo/labels" 2>/dev/null ||
      http_error 422 "Validation Failed" '[{"resource":"Label","code":"already_exists","field":"name"}]'
    printf '%s\n' "$new" >>"$repo/labels"
    label "$new" ;;
  *) die "unsupported: $method $path" ;;
esac
