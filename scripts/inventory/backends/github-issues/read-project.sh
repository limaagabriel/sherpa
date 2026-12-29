#!/usr/bin/env bash
# Usage: source scripts/inventory/backends/github-issues/read-project.sh
#   github_project_columns <github-project-url>
#   github_project_card_count <github-project-url>
#   github_project_issues <github-project-url>
# Reads a GitHub project (github_project, never "project": that is sherpa's own board). Read only.
# Input:  <github-project-url> is the project's page without a view, as settings_backend gives it:
#   https://<host>/users|orgs/<owner>/projects/<number>. Needs gh with the read:project scope, and yq.
# Output: columns prints nothing; it checks that the project's Status field has a column for each of
#   STAGES (case ignored; other columns may exist). card_count prints the number of ALL cards: drafts,
#   pull requests, closed issues and archived cards too. issues checks the columns, then prints
#   "<owner/repo> <number>" for each open issue whose card is in Frame, Shape, Implement or Analyze.
#   Drafts, pull requests, closed issues, archived cards and cards in other columns or in none are
#   skipped. Nothing is printed unless the whole list was read.
# Exit:   0; 1 with one line on stderr: a bad URL, a missing scope, permission, project or column, a
#   failed or partial answer (errors, a null field, a missing page, a card count that does not match
#   the cards read), or a card in a stage column whose content gh may not see. A doubt is never
#   "no cards". Sourced only; never run directly. Safe under set -euo pipefail.

source "$(dirname "${BASH_SOURCE[0]}")/../../../lib/inventory.sh"

_github_project_fail() { echo "github-issues: $*" >&2; return 1; }

# Prints the answer for one query of the project's fields, checked to hold the project and no error.
_github_project_query() { # <github-project-url> <more variables> <selection> [<cursor>]
  local url=${1%/} re='^https://([A-Za-z0-9.-]+)/(users|orgs)/([A-Za-z0-9_-]+)/projects/([0-9]+)$'
  local host kind owner number query err out why hint rc=0
  [[ $url =~ $re ]] || { _github_project_fail "not a GitHub project URL"; return 1; }
  host=${BASH_REMATCH[1]} kind=user owner=${BASH_REMATCH[3]} number=${BASH_REMATCH[4]}
  [ "${BASH_REMATCH[2]}" = users ] || kind=organization
  printf -v query 'query($owner:String!,$number:Int!%s){owner:%s(login:$owner){projectV2(number:$number){%s}}}' \
    "$2" "$kind" "$3"
  local args=(api --hostname "$host" graphql -f "query=$query" -f "owner=$owner" -F "number=$number")
  [ -z "${4:-}" ] || args+=(-f "after=$4")
  err=$(mktemp) || return 1
  out=$(gh "${args[@]}" 2>"$err") || rc=$?
  why=$(head -n 1 "$err")
  rm -f "$err"
  if [ "$rc" -ne 0 ] && [[ $out$why == *INSUFFICIENT_SCOPES* || $out$why == *read:project* ]]; then
    hint="gh auth refresh -s read:project"
    [ "$host" = github.com ] || hint+=" -h $host"
    _github_project_fail "cannot read the project $url: gh lacks a scope; run: $hint"
    return 1
  fi
  [ "$rc" -eq 0 ] || { _github_project_fail "cannot read the project $url: $why"; return 1; }
  [ "$(yq -p=json -oy '[(.errors | tag), (.data.owner.projectV2 | tag)] | join("|")' <<<"$out" 2>/dev/null)" = \
    '!!null|!!map' ] || { _github_project_fail "incomplete answer for the project $url"; return 1; }
  printf '%s\n' "$out"
}

github_project_columns() { # <github-project-url>
  local out names stage missing=
  out=$(_github_project_query "$1" '' \
    'field(name:"Status"){__typename ...on ProjectV2SingleSelectField{options{name}}}') || return 1
  [ "$(yq -p=json -oy '.data.owner.projectV2.field.options | tag' <<<"$out")" = '!!seq' ] ||
    { _github_project_fail "the project $1 has no Status field with columns"; return 1; }
  names=$(yq -p=json -oy '.data.owner.projectV2.field.options[] | .name | downcase' <<<"$out") || return 1
  for stage in "${STAGES[@]}"; do
    grep -qxF -- "$stage" <<<"$names" || missing+="${missing:+, }${stage^}"
  done
  [ -z "$missing" ] || { _github_project_fail "the project $1 lacks the Status column(s): $missing"; return 1; }
}

github_project_card_count() { # <github-project-url>
  local out count
  # without archivedStates GitHub leaves archived cards out
  out=$(_github_project_query "$1" '' 'items(first:0,archivedStates:[ARCHIVED,NOT_ARCHIVED]){totalCount}') ||
    return 1
  count=$(yq -p=json -oy '.data.owner.projectV2.items.totalCount | select(tag == "!!int")' <<<"$out") || return 1
  [[ $count =~ ^[0-9]+$ ]] || { _github_project_fail "cannot count the cards of the project $1"; return 1; }
  echo "$count"
}

github_project_issues() { # <github-project-url>
  local url=$1 out check lines selection after= pages=0 seen=0 total= found=
  local type archived value column content state number repo
  github_project_columns "$url" || return 1
  selection='items(first:100,after:$after,archivedStates:[NOT_ARCHIVED]){totalCount pageInfo{hasNextPage endCursor}
 nodes{type isArchived fieldValueByName(name:"Status"){...on ProjectV2ItemFieldSingleSelectValue{name}}
 content{...on Issue{number state repository{nameWithOwner}}}}}'
  while :; do
    pages=$((pages + 1))
    [ "$pages" -le 500 ] || { _github_project_fail "the project $url has too many cards"; return 1; }
    out=$(_github_project_query "$url" ',$after:String' "$selection" "$after") || return 1
    check=$(yq -p=json -oy '.data.owner.projectV2.items | [(.totalCount | tag), .totalCount,
        (.nodes | tag), (.pageInfo.hasNextPage | tag), .pageInfo.hasNextPage,
        (.pageInfo.endCursor // "-")] | join("|")' <<<"$out" 2>/dev/null) &&
      [[ $check =~ ^'!!int|'([0-9]+)'|!!seq|!!bool|'(true|false)'|'([^|[:space:]]+)$ ]] ||
      { _github_project_fail "incomplete answer for the project $url"; return 1; }
    local count=${BASH_REMATCH[1]} more=${BASH_REMATCH[2]} cursor=${BASH_REMATCH[3]}
    [ "${total:=$count}" = "$count" ] ||
      { _github_project_fail "the project $url changed while it was read"; return 1; }
    # one line per card, "-" or "?" for what is not there; no field holds the separator
    lines=$(yq -p=json -oy '.data.owner.projectV2.items.nodes[] | [
        (.type // "-"), (.isArchived | tostring), (.fieldValueByName | tag),
        ((.fieldValueByName.name // "") | downcase | sub("[^a-z]"; "?")),
        (.content | tag), (.content.state // "-"), (.content.number // "-"),
        ((.content.repository.nameWithOwner // "-") | sub("[^A-Za-z0-9_./-]"; "?"))
      ] | join(";")' <<<"$out") ||
      { _github_project_fail "cannot parse the cards of the project $url"; return 1; }
    while IFS=';' read -r type archived value column content state number repo; do
      [ -n "$type" ] || continue
      seen=$((seen + 1))
      [[ $type =~ ^(ISSUE|PULL_REQUEST|DRAFT_ISSUE|REDACTED)$ && $archived =~ ^(true|false)$ &&
        ($value == '!!null' || ($value == '!!map' && -n $column)) ]] ||
        { _github_project_fail "a card of the project $url came back incomplete"; return 1; }
      [ "$archived" = false ] && [[ " ${LAYERS[*]} " == *" ${column:-none} "* ]] || continue
      case $type in
        DRAFT_ISSUE | PULL_REQUEST) continue ;;
        REDACTED)
          _github_project_fail "gh cannot see a card in the column ${column^} of the project $url;" \
            "move it out of the stage columns, or give gh access to its repository"
          return 1 ;;
      esac
      [[ $content == '!!map' && $state =~ ^(OPEN|CLOSED)$ && $number =~ ^[1-9][0-9]*$ &&
        $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] ||
        { _github_project_fail "an issue in the column ${column^} of the project $url came back incomplete"; return 1; }
      [ "$state" = CLOSED ] || found+="$repo $number"$'\n'
    done <<<"$lines"
    [ "$more" = true ] || break
    [ "$cursor" != - ] && [ "$cursor" != "$after" ] ||
      { _github_project_fail "no next page for the project $url"; return 1; }
    after=$cursor
  done
  [ "$seen" -eq "$total" ] ||
    { _github_project_fail "read $seen of the $total cards of the project $url"; return 1; }
  printf '%s' "$found"
}
