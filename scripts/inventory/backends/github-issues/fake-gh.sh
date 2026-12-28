#!/usr/bin/env bash
# Usage: symlink as `gh`, first on PATH, with FAKE_GH_DIR set. Answers only what the tests need:
#   gh auth status --hostname <host>
#   gh api [--hostname <host>] [--method <method>] [--paginate] [-f <key>=<value>]... <path>
#     GET user, repos/<o>/<r>, repos/<o>/<r>/collaborators/<user>/permission,
#     GET and POST repos/<o>/<r>/labels
#     GET repos/<o>/<r>/issues?state=open&labels=<label>
#   gh api [--hostname <host>] graphql -f query='query...' -f owner=<o> -f name=<r> -F number=<n>
#     [-f after=<cursor>]                   one issue with one page of its timeline
# Input:  state under FAKE_GH_DIR:
#   hosts                                   the hosts gh is logged in to, one per line
#   login                                   the logged-in account
#   repos/<owner>/<repo>/                   the repository exists when the folder does
#   repos/<owner>/<repo>/has_issues         true|false (no file = true)
#   repos/<owner>/<repo>/permission/<user>  admin|write|read|none (no file = read), or missing: 404,
#                                           not an account. A bot's <user> ends in [bot].
#   repos/<owner>/<repo>/permission_readable  exists: accounts without write access get a permission
#                                           answer too, not a 403
#   repos/<owner>/<repo>/labels             one label name per line
#   repos/<owner>/<repo>/issues/<n>/issue.json  the issue's GraphQL fields except timelineItems,
#                                           one JSON object
#   repos/<owner>/<repo>/issues/<n>/timeline    one GraphQL timeline node per line, oldest first
#   repos/<owner>/<repo>/issues/<n>/page_size   timeline nodes per page (default 100)
#   repos/<owner>/<repo>/issues/<n>/response.<offset>  printed as the answer for the page that
#                                           starts after <offset> nodes, instead of the built one
#   repos/<owner>/<repo>/issues/<n>/labels      the labels it carries now, one per line. The issue is
#                                           listed while issue.json says OPEN and one matches
#   repos/<owner>/<repo>/issues/<n>/pull_request  exists: the listed item is a pull request
#   fail                                    lines "<METHOD> <path glob> [how]": such a call gets
#                                           HTTP 502; how = silent: exits 1 printing nothing;
#                                           garbage: exits 0 with cut-off JSON; empty: exits 0
#                                           printing nothing
# Output: response JSON on stdout, shaped like GitHub's; a list without --paginate is one page of
#   per_page items (30 by default, at most 100). Every call that is not a GET or a GraphQL query is
#   appended to FAKE_GH_DIR/writes.log as "<METHOD> <path> <key>=<value> ..." before it can fail.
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

host=github.com method= path= fields=() paginate=0
cmd=${1:-}; [ $# -eq 0 ] || shift
case $cmd in
  auth)
    [ "${1:-} ${2:-}" = "status --hostname" ] && [ $# -eq 3 ] || die "unsupported: auth $*"
    logged_in "$3" || die "not logged in to $3"
    exit 0 ;;
  api) ;;
  *) die "unsupported command: $cmd" ;;
esac

while [ $# -gt 0 ]; do
  case $1 in
    --hostname) host=$2; shift 2 ;;
    --method | -X) method=$2; shift 2 ;;
    --paginate) paginate=1; shift ;;
    -f | -F | --raw-field | --field) fields+=("$2"); shift 2 ;;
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
[ "$method" = GET ] || [ "$query" -eq 1 ] || printf '%s\n' "$method $path ${fields[*]}" >>"$state/writes.log"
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
  [ "$query" -eq 1 ] || die "unsupported: graphql mutation"
  repo=$state/repos/$(field owner)/$(field name) n=$(field number) after=$(field after)
  offset=${after#c}; offset=${offset:-0}
  issue=$repo/issues/$n
  if [ ! -d "$issue" ]; then
    printf '{"data":{"repository":{"issue":null}},"errors":[{"type":"NOT_FOUND","message":"Could not resolve to an Issue with the number of %s."}]}' "$n"
    echo "gh: Could not resolve to an Issue with the number of $n." >&2
    exit 1
  fi
  [ ! -f "$issue/response.$offset" ] || { cat "$issue/response.$offset"; exit 0; }
  size=$(cat "$issue/page_size" 2>/dev/null || echo 100)
  total=$(wc -l <"$issue/timeline")
  more=false; [ "$total" -le $((offset + size)) ] || more=true
  head=$(cat "$issue/issue.json")
  printf '{"data":{"repository":{"issue":%s,"timelineItems":{"pageInfo":{"hasNextPage":%s,"endCursor":"c%s"},"nodes":[' \
    "${head%\}}" "$more" "$((offset + size))"
  sed -n "$((offset + 1)),$((offset + size))p" "$issue/timeline" | paste -sd, - | tr -d '\n'
  printf ']}}}}}'
  exit 0
fi

[[ $path =~ ^repos/([^/]+)/([^/]+)(/(.*))?$ ]] || die "unsupported path: $path"
owner=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]} rest=${BASH_REMATCH[4]}
repo=$state/repos/$owner/$name
[ -d "$repo" ] || http_error 404 "Not Found"

case "$method $rest" in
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
