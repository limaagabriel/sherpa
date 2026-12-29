#!/usr/bin/env bash
# Usage: check-docs.sh
# Input:  README.md, AGENTS.md, packs/README.md and docs/*.md of the repo.
#         REPO_ROOT overrides the repo to check (for fixture tests only).
# Output: one line per broken relative link (missing file or #anchor) and per
#         docs/*.md page that README.md does not link to.
# Exit:   0 when there is nothing to report, 1 otherwise.
set -euo pipefail
export LC_ALL=C

cd "${REPO_ROOT:-$(dirname "${BASH_SOURCE[0]}")/../..}"

# prose <file>: print "<line number>:<line>" for every line outside code fences.
prose() {
  awk '
    match($0, /^[ \t]*(```+|~~~+)/) {
      mark = substr($0, RSTART, RLENGTH); gsub(/[ \t]/, "", mark)
      if (fence == "" && !(mark ~ /`/ && substr($0, RLENGTH + 1) ~ /`/)) { fence = mark; next }
      if (fence != "" && index(mark, fence) == 1 && $0 ~ /^[ \t]*[`~]+[ \t]*$/) { fence = ""; next }
    }
    fence == "" { print NR ":" $0 }
  ' "$1"
}

# anchors <file>: print the anchor of every heading, the way GitHub names them.
anchors() {
  prose "$1" | awk '
    { sub(/^[0-9]+:/, "") }
    /^ ? ? ?##?#?#?#?#?[ \t]/ {
      sub(/^ *#+[ \t]+/, ""); sub(/([ \t]+#+)?[ \t]*$/, ""); gsub(/\]\([^)]*\)/, "")
      slug = tolower($0); gsub(/[^a-z0-9 _-]/, "", slug); gsub(/ /, "-", slug)
      n = seen[slug]++
      print (n ? slug "-" n : slug)
    }'
}

# links <file>: print "<line number>:<target>" for every relative link.
links() {
  prose "$1" | awk '
    {
      line = $0; num = $0; sub(/:.*/, "", num); sub(/^[0-9]+:/, "", line)
      if (gsub(/`/, "`", line) % 2 == 0) gsub(/`[^`]*`/, "", line)
      while (match(line, /\]\([^)]+\)/)) {
        target = substr(line, RSTART + 2, RLENGTH - 3); sub(/[ \t].*/, "", target)
        if (target !~ /^([a-zA-Z][a-zA-Z0-9+.-]*:|\/\/)/) print num ":" target
        line = substr(line, RSTART + RLENGTH)
      }
    }'
}

found=0
report() { echo "$1"; found=1; }

shopt -s nullglob
pages=(docs/*.md)
linked=" "
for file in README.md AGENTS.md packs/README.md "${pages[@]}"; do
  [[ -f "$file" ]] || continue
  while IFS=: read -r num target; do
    path="${target%%#*}" anchor=""
    [[ "$target" != *#* ]] || anchor="${target#*#}"
    dest="$file"
    [[ -z "$path" ]] || dest="$(dirname "$file")/$path"
    dest="${dest#./}"
    [[ "$file" != README.md ]] || linked+="$dest "
    if [[ ! -e "$dest" ]]; then
      report "$file:$num: missing file: $target"
    elif [[ -n "$anchor" ]]; then
      known=""
      [[ ! -f "$dest" ]] || known="$(anchors "$dest")"
      grep -qxF -- "$anchor" <<<"$known" || report "$file:$num: bad anchor: $target"
    fi
  done < <(links "$file")
done

for page in "${pages[@]}"; do
  [[ "$linked" == *" $page "* ]] || report "$page: not linked from README.md"
done

exit "$found"
