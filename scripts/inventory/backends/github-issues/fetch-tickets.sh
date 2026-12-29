#!/usr/bin/env bash
# Usage: source scripts/inventory/backends/github-issues/fetch-tickets.sh
#   github_issues_fetch_all <project>
#   github_issues_fetch_one <project> <n> [<keep-stage>]
#   github_issues_is_queued <project> <n> <stage>
# Writes GitHub issues as ordinary ticket files, so ticket_state, the board and the agents read them
# like local ones. The issue stays the source: each fetch replaces the copy.
# Input:  <inventory_dir>/<project>/settings.yaml with backend.type github-issues or github-projects.
#   Needs gh, git and yq. On a label board (github-issues) open issues are listed by the stage labels
#   they carry NOW, while the stage comes from writers' label events (trust.sh). So a Triage user can
#   hide an issue by stripping its stage label, but can never advance one. On a GitHub project board
#   (github-projects) they are listed by the column their card is in now (read-project.sh; gh needs
#   the read:project scope), and the stage comes from a writer's move of the card. Only cards of
#   backend.repository are kept (case ignored): the board is still single-repository. One line on
#   stderr counts the open issues skipped for that, if any.
# Output: <project dir>/<stage>/sherpa-<owner>-<repo>-<n>.md (lowercase), one per set stage label
#   (on a project: for the card's column), so two labels give two copies, which ticket_state calls
#   bad. An issue whose card does not count (`ignored` in trust.sh) gets no copy and is named on
#   stderr with its column and the way out. <keep-stage> (frame|shape|implement|analyze) is for a run
#   that is being finished or settled: an ignored card of an open issue then gets a stub in that
#   stage, and no line: "# Issue #<n>" and, while it waits, parked and actionNeeded. It holds none of
#   the issue's text, which no move vouches for. It changes nothing for a closed or withdrawn one.
#   A copy holds:
#     front matter  code: "<commit>", the last one a result records; parked: <stage> and
#                   actionNeeded only while the issue waits: the newest result's action when that
#                   result came after the last stage label and before the waiting, else decision
#     "# <title>", the body, one marker section per result (last-run only when the newest result is
#     a failure), then "## Answers": every other counting comment, oldest first, each under
#     "<author>, <date>". Body, results and comments go through ticket_escape.
#   <project dir>/claimed lists the IDs a machine holds; ticket_state calls them running.
# Result comments (publish-results.sh writes them; only counting comments are read) are exactly:
#   <!-- sherpa:result stage=<marker> run=<claim sha> part=<i>/<k> action=<action> code=<sha|-> -->
#   ## <Heading> (part <i> of <k>)
#   <text of this part><LF>
#   <!-- /sherpa:result -->
#   <anything, never read here; no line of it may be exactly the closing marker>
#   <marker> is frame|plan|implementation|analysis, or last-run for a failed run; <Heading> is
#   section_of's for it. <action> is one of ACTION_VALUES. code=- means no commit. <k> is at most
#   999. The text is everything after the heading line up to the LF before the LAST closing marker
#   line, so it may hold that line itself. The writer adds exactly one LF after it, also when the
#   text already ends in one. Parts are joined with nothing between, so a cut may fall anywhere.
#   CR LF and a lone CR read as LF, so a writer sends LF only. A part without this heading or a
#   closing marker is missing. The newest complete run per section wins. A comment with any other
#   first line is an answer.
# Exit:   fetch_all: 0; 1 the issue list (on a project: any part of its cards or columns) or the
#   claims could not be read, or a copy could not be written, and then no copy is left. An unreadable issue, or one whose newest run of an EARLIER
#   stage misses a part, is left out with a message on stderr. fetch_one: 0, with no copy when the
#   issue is closed or opted out; 1 it could not be read, and its copy is removed. It lists the ID
#   in `claimed` while anyone holds it, the caller too. is_queued: 0 the issue still waits for a run
#   of <stage>; 1 not, or it cannot be read. It rewrites the copy from GitHub and takes the ID out
#   of `claimed`, so call it only while holding the claim. Sourced only; never run directly. Safe
#   under set -euo pipefail.

_github_issues_fetch_here=$(dirname "${BASH_SOURCE[0]}")
source "$_github_issues_fetch_here/../../../lib/inventory.sh"
source "$_github_issues_fetch_here/claim.sh"
source "$_github_issues_fetch_here/trust.sh"
source "$_github_issues_fetch_here/read-project.sh"

# <project>: sets the caller's dir, url, prefix (the ID without <n>) and github_project_url (the URL of
# the board's GitHub project, empty on a label board)
_github_issues_fetch_project() {
  dir=$(inventory_dir)/$1
  valid_id "$1" && [ -d "$dir" ] || { echo "github-issues: unknown project: $1" >&2; return 1; }
  settings_backend "$dir/settings.yaml" || { echo "github-issues: $BACKEND_ERR" >&2; return 1; }
  case $BACKEND_TYPE in
    github-issues | github-projects) ;;
    *) echo "github-issues: not a GitHub board: $1" >&2; return 1 ;;
  esac
  url=$BACKEND_REPOSITORY github_project_url=$BACKEND_GITHUB_PROJECT_URL
  prefix=${url#https://*/}; prefix=sherpa-${prefix%/*}-${prefix#*/}-; prefix=${prefix,,}
}

# <repository-url>: the open issues that carry a stage label, or, when the caller's github_project_url
# is set, whose card is in a stage column of that project
_github_issues_fetch_numbers() {
  local url=$1 host slug stage out found=
  host=${url#https://}; host=${host%%/*}; slug=${url#https://*/}
  if [ -n "$github_project_url" ]; then
    out=$(github_project_issues "$github_project_url") || return 1
    # GitHub answers with the new name of a renamed repository, so say what was left out
    found=$(awk -v slug="${slug,,}" 'NF && tolower($1) != slug { n++ } END { print n + 0 }' <<<"$out")
    [ "$found" -eq 0 ] || echo "github-issues: skipped $found card(s) of repositories other than $slug;" \
      "if it was renamed or transferred, update backend.repository in settings.yaml" >&2
    awk -v slug="${slug,,}" 'tolower($1) == slug { print $2 }' <<<"$out" | sort -n -u
    return
  fi
  for stage in "${LAYERS[@]}"; do
    # REST lists pull requests too
    out=$(gh api --hostname "$host" --paginate "repos/$slug/issues?state=open&labels=sherpa:$stage&per_page=100") &&
      [ "$(yq -p=json -oy 'tag' <<<"$out" 2>/dev/null)" = '!!seq' ] &&
      out=$(yq -p=json -oy '.[] | select(has("pull_request") | not) | .number' <<<"$out") ||
      { echo "github-issues: cannot list the issues of $slug" >&2; return 1; }
    found+=$out$'\n'
  done
  awk '/^[1-9][0-9]*$/' <<<"$found" | sort -n -u
}

_github_issues_fetch_part() { # <comment-file> <out-file>: the text of one result part; 1 when unclosed
  local end size
  end=$(grep -anxF -- '<!-- /sherpa:result -->' "$1" | tail -n 1) || return 1
  end=${end%%:*}
  [ "$end" -ge 4 ] || return 1
  sed -n "3,$((end - 1))p" "$1" >"$2.lines" || return 1
  size=$(wc -c <"$2.lines") && head -c "$((size - 1))" "$2.lines" >"$2" # drop the writer's LF
}

# Sorts the counting comments of <replay-out-dir> into result parts and answers. A run is
# "<section> <claim sha>". Fills the caller's runs and answers arrays and, keyed by run, its last,
# total, action, code and broken maps; part is keyed "<run> <i>" and names <comment-file>.text.
_github_issues_fetch_results() { # <replay-out-dir>
  local re='^<!-- sherpa:result stage=(frame|plan|implementation|analysis|last-run) run=([0-9a-f]{40}([0-9a-f]{24})?)'
  re+=' part=([1-9][0-9]{0,2})/([1-9][0-9]{0,2}) action=(answers|approval|review|decision|fix)'
  re+=' code=([0-9a-f]{40}([0-9a-f]{24})?|-) -->$'
  local file line s run i k seq sec
  for file in "$1/comments/"*[0-9]; do
    [ -f "$file" ] || continue
    line=; IFS= read -r line <"$file" || true
    [[ $line =~ $re ]] || { answers+=("$file"); continue; }
    s=${BASH_REMATCH[1]} run="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}" i=${BASH_REMATCH[4]} k=${BASH_REMATCH[5]}
    [ -n "${last[$run]:-}" ] || runs+=("$run")
    action[$run]=${BASH_REMATCH[6]} code[$run]=${BASH_REMATCH[7]}
    seq=${file##*/}; last[$run]=$((10#$seq))
    [ "${total[$run]:-$k}" = "$k" ] && [ "$i" -le "$k" ] || broken[$run]=1
    total[$run]=$k
    sec=$(section_of "$s")
    [ "$(sed -n 2p "$file")" = "${sec#*|} (part $i of $k)" ] &&
      _github_issues_fetch_part "$file" "$file.text" && part[$run $i]=$file.text
  done
  return 0
}

_github_issues_fetch_whole() { # <run>: 0 when the run has every part; reads the maps above
  local i
  [ -z "${broken[$1]:-}" ] || return 1
  for ((i = 1; i <= ${total[$1]}; i++)); do [ -n "${part[$1 $i]:-}" ] || return 1; done
}

# Prints the copy of one issue after its front matter. Reads the caller's out, sections, complete,
# total, part and top.
_github_issues_fetch_text() {
  local s run i sec file
  printf '# %s\n\n' "$(cat "$out/title")"
  ticket_escape "$out/body" || return 1
  for s in "${sections[@]}"; do
    run=${complete[$s]:-}
    [ -n "$run" ] || continue
    [ "$s" != last-run ] || [ "$run" = "$top" ] || continue
    file=$out/section-$s
    for ((i = 1; i <= ${total[$run]}; i++)); do cat "${part[$run $i]}" || return 1; done >"$file"
    [ -z "$(tail -c 1 "$file")" ] || echo >>"$file"
    sec=$(section_of "$s")
    printf '\n%s\n<!-- sherpa:%s -->\n' "${sec#*|}" "$s"
    ticket_escape "$file" || return 1
    printf '<!-- /sherpa:%s -->\n' "$s"
  done
  [ ${#answers[@]} -eq 0 ] || printf '\n## Answers\n'
  for file in ${answers[@]+"${answers[@]}"}; do
    read -r s i <"$file.by" || return 1
    printf '\n%s, %s\n\n' "$s" "$i"
    ticket_escape "$file" || return 1
  done
}

# Writes <work-dir>/new/<stage>/<id>.md for each set stage of one issue; nothing when it is closed or
# not a ticket. <work-dir> serves one pass: it keeps the permission answers. Reads the caller's
# github_project_url.
_github_issues_fetch_build() { # <repository-url> <n> <work-dir> <id> [<keep-stage>]
  local url=$1 n=$2 work=$3 id=$4 out=$3/issue-$2
  local key value state= waiting=no stage_seq=0 waiting_seq=0 stages=() ignored=
  github_issues_issue_read "$url" "$n" "$work/$n.json" "$github_project_url" &&
    github_issues_replay "$url" "$work/$n.json" "$work/cache" "$out" || return 1
  while read -r key value; do
    case $key in
      state) state=$value ;;
      stage) stages+=("$value") ;;
      waiting) waiting=$value ;;
      stage-seq) stage_seq=$((10#$value)) ;;
      waiting-seq) waiting_seq=$((10#$value)) ;;
      ignored) ignored=$value ;;
    esac
  done <"$out/state"
  if [ "$state" = open ] && [ -n "$ignored" ]; then
    if [ -n "${5:-}" ]; then _github_issues_fetch_stub "$5"; return; fi
    _github_issues_fetch_ignored "$n" "$work/$n.json" "$ignored"
  fi
  [ "$state" = open ] && [ ${#stages[@]} -gt 0 ] || return 0

  local file line s run i k seq sec runs=() answers=()
  # a run is "<section> <claim sha>"
  local -A last=() total=() action=() code=() part=() broken=()
  _github_issues_fetch_results "$out"

  # per section: the newest run, and the newest one with every part
  local -A newest=() complete=()
  local sha= sha_seq=0 top= top_seq=0
  for run in ${runs[@]+"${runs[@]}"}; do
    s=${run% *} seq=${last[$run]}
    k=${newest[$s]:-}
    if [ -z "$k" ] || [ "${last[$k]}" -lt "$seq" ]; then newest[$s]=$run; fi
    _github_issues_fetch_whole "$run" || continue
    k=${complete[$s]:-}
    if [ -z "$k" ] || [ "${last[$k]}" -lt "$seq" ]; then complete[$s]=$run; fi
    if [ "$seq" -gt "$top_seq" ]; then top=$run top_seq=$seq; fi
    if [ "${code[$run]}" != - ] && [ "$seq" -gt "$sha_seq" ]; then sha=${code[$run]} sha_seq=$seq; fi
  done

  # sections and LAYERS are in the same order; stages[0] is the earliest set stage
  local sections=(frame plan implementation analysis last-run) j=0
  for s in "${LAYERS[@]}"; do
    [ "$s" != "${stages[0]}" ] || break
    k=${sections[j]} j=$((j + 1))
    if [ -n "${newest[$k]:-}" ] && [ "${newest[$k]}" != "${complete[$k]:-}" ]; then
      sec=$(section_of "$k")
      echo "github-issues: issue unreadable: #$n: the newest ${sec#*'## '} result misses a part" >&2
      return 1
    fi
  done

  local act=decision stage
  if [ -n "$top" ] && [ "$top_seq" -gt "$stage_seq" ] && [ "$waiting_seq" -gt "$top_seq" ]; then
    act=${action[$top]}
  fi
  _github_issues_fetch_text >"$out/text" || return 1
  for stage in "${stages[@]}"; do
    mkdir -p "$work/new/$stage" || return 1
    {
      if [ "$waiting" = yes ] || [ -n "$sha" ]; then
        echo ---
        [ "$waiting" != yes ] || printf 'parked: %s\nactionNeeded: %s\n' "$stage" "$act"
        [ -z "$sha" ] || printf 'code: "%s"\n' "$sha"
        echo ---
      fi
      cat "$out/text"
    } >"$work/new/$stage/$id.md" || return 1
  done
}

# Reads the caller's n, id, work and waiting.
_github_issues_fetch_stub() { # <stage>
  mkdir -p "$work/new/$1" || return 1
  { [ "$waiting" != yes ] || printf -- '---\nparked: %s\nactionNeeded: decision\n---\n' "$1"
    printf '# Issue #%s\n' "$n"
  } >"$work/new/$1/$id.md"
}

# The column of the issue's card on the project, or nothing when it has none or it cannot be read.
# Reads the caller's github_project_url.
_github_issues_fetch_column() { # <issue json>
  U=${github_project_url,,} yq -p=json -oy '.issue.projectItems.nodes[] |
      select(((.project.url // "") | downcase) == strenv(U)) | .fieldValueByName.name // ""' "$1" 2>/dev/null ||
    true
}

# Names an issue whose card does not count. Reads the caller's github_project_url.
_github_issues_fetch_ignored() { # <n> <issue json> <reason>
  local column
  column=$(_github_issues_fetch_column "$2")
  echo "github-issues: issue #$1 is ignored${column:+ in the column $column}: $3;" \
    "$(github_issues_way_out "$3" "$column")" >&2
}

_github_issues_fetch_remove() { # <project dir> <ID>: its copies in every folder
  local s
  for s in "${STAGES[@]}"; do rm -f "$1/$s/$2.md" || return 1; done
}

# this board's copies only: a person's own ticket may start with "sherpa-" too
_github_issues_fetch_remove_all() { # <project dir> <ID prefix>
  local s file n
  for s in "${STAGES[@]}"; do
    for file in "$1/$s/$2"*.md; do
      n=${file##*/}; n=${n#"$2"}
      [[ ${n%.md} =~ ^[0-9]+$ ]] || continue
      rm -f "$file" || return 1
    done
  done
}

_github_issues_fetch_install() { # <new dir> <project dir>
  local s file
  for s in "${LAYERS[@]}"; do
    for file in "$1/$s"/*.md; do
      [ -f "$file" ] || continue
      mkdir -p "$2/$s" && mv -f "$file" "$2/$s/" || return 1
    done
  done
}

github_issues_fetch_all() {
  ( _github_issues_fetch_project "$1" || exit 1
    tmp=$(mktemp -d "$dir/.fetch.XXXXXX") || exit 1
    trap 'rm -rf "$tmp"' EXIT
    if numbers=$(_github_issues_fetch_numbers "$url") && claims=$(github_issues_claim_list "$url"); then
      for n in $numbers; do
        _github_issues_fetch_build "$url" "$n" "$tmp" "$prefix$n" || {
          rm -f "$tmp/new"/*/"$prefix$n.md" # a part-written copy must not be installed
          echo "github-issues: issue #$n left out" >&2
        }
      done
      # claimed goes in before the copies, so a held issue never reads as queued
      awk -v p="$prefix" 'NF { print p $1 }' <<<"$claims" >"$tmp/claimed" &&
        _github_issues_fetch_remove_all "$dir" "$prefix" && mv -f "$tmp/claimed" "$dir/claimed" &&
        _github_issues_fetch_install "$tmp/new" "$dir" && exit 0
    fi
    _github_issues_fetch_remove_all "$dir" "$prefix"
    exit 1 )
}

github_issues_fetch_one() {
  ( n=$2
    _github_issues_fetch_project "$1" || exit 1
    [[ $n =~ ^[1-9][0-9]*$ ]] || { echo "github-issues: not an issue number: $n" >&2; exit 1; }
    id=$prefix$n
    tmp=$(mktemp -d "$dir/.fetch.XXXXXX") || exit 1
    trap 'rm -rf "$tmp"' EXIT
    if claims=$(github_issues_claim_list "$url") &&
      _github_issues_fetch_build "$url" "$n" "$tmp" "$id" "${3:-}"; then
      { grep -vxF -- "$id" "$dir/claimed" 2>/dev/null || true
        ! grep -q "^$n " <<<"$claims" || echo "$id"; } >"$tmp/claimed"
      mv -f "$tmp/claimed" "$dir/claimed" && _github_issues_fetch_remove "$dir" "$id" &&
        _github_issues_fetch_install "$tmp/new" "$dir" && exit 0
    fi
    _github_issues_fetch_remove "$dir" "$id"
    exit 1 )
}

github_issues_is_queued() {
  github_issues_fetch_one "$1" "$2" || return 1
  ( _github_issues_fetch_project "$1" || exit 1
    id=$prefix$2 file=$dir/$3/$prefix$2.md copies=0
    # the caller's own claim must not read as another machine's
    { grep -vxF -- "$id" "$dir/claimed" || true; } >"$dir/claimed.new" &&
      mv -f "$dir/claimed.new" "$dir/claimed" || exit 1
    for s in "${STAGES[@]}"; do [ ! -f "$dir/$s/$id.md" ] || copies=$((copies + 1)); done
    [ -f "$file" ] && [ "$copies" -eq 1 ] && action=$(ticket_get "$file" actionNeeded) && [ -z "$action" ] )
}
