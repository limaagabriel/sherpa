#!/usr/bin/env bash
# Usage: ensure-board.sh [<project>] [--repository <path>] [--backend <type>] [--backend-repository <url>]
# Input:  run in a repo (any git repository). `repository` is the main
#   worktree of --repository (else $PWD). <project>, the board's ID, defaults to that folder's name.
#   --backend is local (default) or github-issues; --backend-repository is the https URL of the
#   GitHub repository holding the issues, required for github-issues and refused for local.
#   github-projects is refused, as a flag and in an existing settings.yaml: init cannot set it up yet.
# Output: creates <inventory_dir>/<project>/ and its six stage folders if missing, writes
#   settings.yaml ONLY when absent (name, backend, repository, worktree.pattern, tools), builds
#   board.md, prints the project dir. An existing board keeps its settings: a flag that differs from
#   them is refused. A github-issues board is first checked (see backends/github-issues/setup.sh),
#   then gets the labels it lacks. A refused or failed setup writes nothing in <inventory_dir>.
# Exit:   0 ready; 1 with a reason on stderr (not a git repo, bad or unusable project name, bad
#   flags or settings, a failed GitHub check or call); 2 usage. Needs yq and git, and gh for
#   github-issues.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$here/../lib/inventory.sh"

usage() { echo "usage: ensure-board.sh [<project>] [--repository <path>] [--backend <type>] [--backend-repository <url>]" >&2; exit 2; }
die() { echo "ensure-board: $*" >&2; exit 1; }
no_github_projects="sherpa init cannot set up a github-projects board yet"
project= repository_arg= have_project=0 type_arg= url_arg= have_type=0 have_url=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repository) [ $# -ge 2 ] || usage; repository_arg=$2; shift 2 ;;
    --backend) [ $# -ge 2 ] || usage; type_arg=$2 have_type=1; shift 2 ;;
    --backend-repository) [ $# -ge 2 ] || usage; url_arg=$2 have_url=1; shift 2 ;;
    -*) usage ;;
    *) [ "$have_project" -eq 0 ] || usage; project=$1 have_project=1; shift ;;
  esac
done

# a value is not echoed back: a URL may hold a token
if [ "$have_type" -eq 1 ]; then
  case $type_arg in
    local | github-issues) ;;
    github-projects) die "$no_github_projects" ;;
    *) die "unknown --backend (use local or github-issues)" ;;
  esac
fi
if [ "$have_url" -eq 1 ]; then
  settings_repository_url "$url_arg" || die "--backend-repository: $BACKEND_ERR"
  url_arg=$BACKEND_REPOSITORY
fi

base=${repository_arg:-$PWD}
# a URL given here by mistake is not echoed either
[[ $base != *://* ]] || die "--repository takes a path; the issues URL goes in --backend-repository"
[ -d "$base" ] || die "not a directory: $base"
repository=$(git -C "$base" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p' | sed -n 1p) ||
  repository=
[ -n "$repository" ] || die "not a git repo: $base (run in a repo or pass --repository)"
[ "$have_project" -eq 1 ] || project=$(basename "$repository")
shown=": '$project'"; [[ $project != *@* ]] || shown=  # a misplaced URL may hold a token
valid_id "$project" || die "invalid project name$shown (letters, digits, . _ - only); pass a name: sherpa init <project>"

dir="$(inventory_dir)/$project"
# Nothing is written under $dir until the whole setup has passed: a new settings.yaml is built in
# $new first.
new=
trap 'rm -f "$new"' EXIT
q() { local s=\'; printf "'%s'" "${1//$s/$s$s}"; }
if [ ! -e "$dir/settings.yaml" ] && [ ! -L "$dir/settings.yaml" ]; then
  type=${type_arg:-local}
  if [ "$type" = local ]; then
    [ "$have_url" -eq 0 ] || die "--backend-repository goes with --backend github-issues only"
    backend=$(cat <<'EOF2'
  # backend.repository (github-issues only): the https URL of the repository holding the issues.
  # repository: https://github.com/owner/repo
EOF2
)
  else
    [ "$have_url" -eq 1 ] || die "--backend github-issues needs --backend-repository <url>"
    backend="  # backend.repository: the GitHub repository whose issues are the tickets."$'\n'
    backend+="  repository: $(q "$url_arg")"
  fi
  wt="$(dirname "$repository")/$project-worktrees/\$TICKET_ID"
  tpl=$(cat <<'EOF2'
# name is only a display label (board heading, loop start line); the folder name stays the ID.
name: @NAME@
# worktree.create, runner and any command: run arbitrary shell: keep this file yours.
# source: ~/.local/share/my-tool.sh   # sourced before every command below (one file or a list)
# backend: where the tickets live, local (the folders beside this file) or github-issues.
backend:
  type: @TYPE@
@BACKEND@
# repository (top level): the local checkout of the code, on this machine.
# repository and worktree.pattern each take exactly one of path or command; a command prints
# one absolute path (it gets TICKET_ID; repository's runs in $HOME, the pattern's in the repository).
repository:
  path: @REPOSITORY@
  # command: echo "$HOME/src/my-repo"
worktree:
  pattern:
    path: @WT@
    # command: lp worktree path "$TICKET_ID"
  # create: lp worktree add "$TICKET_ID"
  # default: git worktree add -b "$TICKET_ID" "$TICKET_WORKTREE"
# extra commands the headless agent may run, added to the default --allowedTools
# (never allow git push), e.g.
#   - Bash(./gradlew test:*)
tools: []
# runner: replaces the whole default command (tools is then ignored); runs via bash -c in the
# ticket's worktree with TICKET_STAGE and TICKET_FILE set, and must print the STATUS line
EOF2
)
  tpl=${tpl//@NAME@/"$(q "$project")"}
  tpl=${tpl//@REPOSITORY@/"$(q "$repository")"}; tpl=${tpl//@WT@/"$(q "$wt")"}
  tpl=${tpl//@TYPE@/"$type"}; tpl=${tpl//@BACKEND@/"$backend"}
  new=$(mktemp)
  printf '%s\n' "$tpl" >"$new"
  conf=$new
else
  conf=$dir/settings.yaml
fi

settings_backend "$conf" || die "$BACKEND_ERR"
[ "$BACKEND_TYPE" != github-projects ] || die "$no_github_projects"
[ "$have_type" -eq 0 ] || [ "$type_arg" = "$BACKEND_TYPE" ] ||
  die "--backend $type_arg differs from this board's backend, $BACKEND_TYPE (settings.yaml is never rewritten)"
if [ "$have_url" -eq 1 ]; then
  [ "$BACKEND_TYPE" = github-issues ] || die "--backend-repository does not apply to a local board"
  [ "${url_arg,,}" = "${BACKEND_REPOSITORY,,}" ] ||
    die "--backend-repository differs from this board's, $BACKEND_REPOSITORY (settings.yaml is never rewritten)"
fi

if [ "$BACKEND_TYPE" = github-issues ]; then
  source "$here/backends/github-issues/setup.sh"
  checkout=$repository
  if [ -z "$new" ]; then  # the board's own checkout, which need not be the one init runs in
    resolve_location "$conf" repository "" "$HOME" || die "$LOCATION_ERR"
    checkout=$LOCATION
  fi
  github_issues_setup_check "$BACKEND_REPOSITORY" "$checkout" || exit 1
  github_issues_setup_labels "$BACKEND_REPOSITORY" || exit 1
fi

for s in "${STAGES[@]}"; do mkdir -p "$dir/$s"; done
[ -z "$new" ] || cat "$new" >"$dir/settings.yaml"  # cat, not mv: the usual file mode

bash "$here/build-board.sh" "$project" >/dev/null
echo "$dir"
