#!/usr/bin/env bash
# Usage: show-board.sh <project>   (`sherpa board` on a GitHub board)
# Prints the board as GitHub has it now. It only reads GitHub: no label, comment, claim or recovery,
# and no card is moved.
# Input:  <inventory_dir>/<project>/settings.yaml with backend.type github-issues or github-projects.
#   Needs gh (for a project with the read:project scope), git, yq.
# Output: build-board.sh's board on stdout, built from copies fetched into a temporary config folder
#   that is removed at the end. Of the project folder only settings.yaml is read, and nothing in it
#   is written. Issues that are left out are named on stderr. So is, on a project board, each open
#   issue whose card is in a stage column but does not count (`ignored`, trust.sh), with the column,
#   the reason and the way out; it is in no group.
# Exit:   0; 1 the settings or GitHub cannot be read (no board); 2 usage.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$here/fetch-tickets.sh"

[ $# -eq 1 ] || { echo "usage: show-board.sh <project>" >&2; exit 2; }
project=$1
_github_issues_fetch_project "$project"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/inventory/$project"
cp "$dir/settings.yaml" "$tmp/inventory/$project/"
export SHERPA_CONFIG_DIR=$tmp
github_issues_fetch_all "$project" 2>"$tmp/err" || {
  why=$(tail -n 1 "$tmp/err")
  echo "sherpa: GitHub cannot be read, so there is no board to show: ${why#github-issues: }" >&2
  exit 1
}
cat "$tmp/err" >&2
board=$(bash "$here/../../build-board.sh" "$project")
cat "$board"
