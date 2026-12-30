#!/usr/bin/env bash
# Usage: ensure-board.sh [<project>] [--repository <path>] [--backend <type>] [--backend-repository <url>]
#          [--backend-project <url>]
# Input:  run in a repo (any git repository). `repository` is the main
#   worktree of --repository (else $PWD). <project>, the board's ID, defaults to that folder's name.
#   --backend is local (default), github-issues or github-projects; --backend-repository is the https
#   URL of the GitHub repository holding the issues, required for both GitHub types and refused for
#   local. --backend-project is the URL of an existing GitHub project (github-projects only).
# Output: creates <inventory_dir>/<project>/ and its six stage folders if missing, writes
#   settings.yaml ONLY when absent (name, backend, repository, worktree.pattern, tools), builds
#   board.md, prints the project dir. An existing board keeps its settings: a flag that differs from
#   them is refused. A refused or failed setup writes nothing in <inventory_dir>, except after a
#   GitHub project was created (below).
#   A GitHub board is first checked (see backends/github-issues/setup.sh), then gets the labels it
#   lacks: all of them on github-issues, sherpa:waiting and sherpa:running on github-projects.
#   github-projects with a project URL (the flag or settings.yaml) joins that GitHub project: see
#   github_project_setup_board in backends/github-projects/setup.sh for its columns, board view and
#   automations. With no URL it creates a private GitHub project under the repository's owner, linked
#   to the repository,
#   prints its URL on stderr at once, writes settings.yaml right away and then sets it up the same
#   way. Any later failure says to run again with --backend github-projects --backend-repository
#   <url> --backend-project <url>, so no second project is made; that works whether or not
#   settings.yaml was written, and a written one is kept. Warnings go to stderr.
# Exit:   0 ready; 1 with a reason on stderr (not a git repo, bad or unusable project name, bad
#   flags or settings, a failed GitHub check or call); 2 usage. Needs yq and git, and gh for the
#   GitHub types.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$here/../lib/inventory.sh"

usage() {
  echo "usage: ensure-board.sh [<project>] [--repository <path>] [--backend <type>]" \
    "[--backend-repository <url>] [--backend-project <url>]" >&2
  exit 2
}
die() { echo "ensure-board: $*" >&2; exit 1; }
project= repository_arg= have_project=0 type_arg= url_arg= have_type=0 have_url=0
github_project_arg= have_github_project=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repository) [ $# -ge 2 ] || usage; repository_arg=$2; shift 2 ;;
    --backend) [ $# -ge 2 ] || usage; type_arg=$2 have_type=1; shift 2 ;;
    --backend-repository) [ $# -ge 2 ] || usage; url_arg=$2 have_url=1; shift 2 ;;
    --backend-project) [ $# -ge 2 ] || usage; github_project_arg=$2 have_github_project=1; shift 2 ;;
    -*) usage ;;
    *) [ "$have_project" -eq 0 ] || usage; project=$1 have_project=1; shift ;;
  esac
done

# a value is not echoed back: a URL may hold a token
if [ "$have_type" -eq 1 ]; then
  case $type_arg in
    local | github-issues | github-projects) ;;
    *) die "unknown --backend (use local, github-issues or github-projects)" ;;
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
# $new first. A created GitHub project is the exception, so that no second one is made.
new= create=0 github_project_made= finished=0
on_exit() {
  [ -z "$new" ] || rm -f "$new"
  [ -z "$github_project_made" ] || [ "$finished" = 1 ] ||
    echo "ensure-board: the GitHub project exists; run again with --backend github-projects" \
      "--backend-repository $url_arg --backend-project $github_project_made" \
      "(keep any project name and --repository you gave)" >&2
}
trap on_exit EXIT
# a flag URL of a GitHub project: BACKEND_GITHUB_PROJECT_URL, on the host of <repository-url>
check_github_project_flag() { # <repository-url>
  settings_github_project_url "$github_project_arg" "$1" || die "--backend-project: $BACKEND_ERR"
  github_project_arg=$BACKEND_GITHUB_PROJECT_URL
}
q() { local s=\'; printf "'%s'" "${1//$s/$s$s}"; }
# a new settings.yaml of <type> in $new; a GitHub project URL goes under backend
new_settings() { # <type> [<github-project-url>]
  local type=$1 github_project_url=${2:-} backend wt tpl
  if [ "$type" = local ]; then
    backend=$(cat <<'EOF2'
  # backend.repository (GitHub types only): the https URL of the repository holding the issues.
  # repository: https://github.com/owner/repo
EOF2
)
  else
    backend="  # backend.repository: the GitHub repository whose issues are the tickets."$'\n'
    backend+="  repository: $(q "$url_arg")"
  fi
  if [ -n "$github_project_url" ]; then
    backend+=$'\n'"  # backend.project: the GitHub project whose columns are the stages."$'\n'
    backend+="  project: $(q "$github_project_url")"
  fi
  wt="$(dirname "$repository")/$project-worktrees/\$TICKET_ID"
  tpl=$(cat <<'EOF2'
# name is only a display label (board heading, loop start line); the folder name stays the ID.
name: @NAME@
# worktree.create, runner and any command: run arbitrary shell: keep this file yours.
# source: ~/.local/share/my-tool.sh   # sourced before every command below (one file or a list)
# backend: where the tickets live, local (the folders beside this file), github-issues or
# github-projects.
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
# agent: opencode  # who runs a stage (default: claude); opencode runs with no command limits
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
}

if [ ! -e "$dir/settings.yaml" ] && [ ! -L "$dir/settings.yaml" ]; then
  type=${type_arg:-local}
  [ "$have_github_project" -eq 0 ] || [ "$type" = github-projects ] ||
    die "--backend-project goes with --backend github-projects only"
  if [ "$type" = local ]; then
    [ "$have_url" -eq 0 ] || die "--backend-repository goes with the GitHub backends only"
  else
    [ "$have_url" -eq 1 ] || die "--backend $type needs --backend-repository <url>"
  fi
  [ "$have_github_project" -eq 0 ] || check_github_project_flag "$url_arg"
  if [ "$type" = github-projects ] && [ "$have_github_project" -eq 0 ]; then
    create=1  # settings.yaml needs the URL, so it is built once the GitHub project exists
    [ ! -e "$dir" ] || [ -d "$dir" ] || die "not a directory: $dir"
    BACKEND_TYPE=$type BACKEND_REPOSITORY=$url_arg
  else
    new_settings "$type" "$github_project_arg"
    conf=$new
  fi
else
  conf=$dir/settings.yaml
fi

[ "$create" = 1 ] || settings_backend "$conf" || die "$BACKEND_ERR"
[ "$have_type" -eq 0 ] || [ "$type_arg" = "$BACKEND_TYPE" ] ||
  die "--backend $type_arg differs from this board's backend, $BACKEND_TYPE (settings.yaml is never rewritten)"
if [ "$have_url" -eq 1 ]; then
  [ "$BACKEND_TYPE" != local ] || die "--backend-repository does not apply to a local board"
  [ "${url_arg,,}" = "${BACKEND_REPOSITORY,,}" ] ||
    die "--backend-repository differs from this board's, $BACKEND_REPOSITORY (settings.yaml is never rewritten)"
fi
if [ "$have_github_project" -eq 1 ]; then
  [ "$BACKEND_TYPE" = github-projects ] || die "--backend-project does not apply to a $BACKEND_TYPE board"
  github_project_url=$BACKEND_GITHUB_PROJECT_URL
  check_github_project_flag "$BACKEND_REPOSITORY"
  [ "${github_project_arg,,}" = "${github_project_url,,}" ] ||
    die "--backend-project differs from this board's GitHub project, $github_project_url (settings.yaml is never rewritten)"
  BACKEND_GITHUB_PROJECT_URL=$github_project_url
fi

if [ "$BACKEND_TYPE" != local ]; then
  source "$here/backends/$BACKEND_TYPE/setup.sh"
  checkout=$repository
  if [ -e "$dir/settings.yaml" ]; then  # the board's own checkout, which need not be the one init runs in
    resolve_location "$conf" repository "" "$HOME" || die "$LOCATION_ERR"
    checkout=$LOCATION
  fi
  github_issues_setup_check "$BACKEND_REPOSITORY" "$checkout" || exit 1
fi

if [ "$create" = 1 ]; then
  # the first write: without the permission nothing is left behind
  made=$(github_project_setup_create "$BACKEND_REPOSITORY" "sherpa: $project") || exit 1
  read -r github_project_made github_project_id public <<<"$made"
  echo "ensure-board: created the GitHub project $github_project_made" >&2
  new_settings github-projects "$github_project_made"
  settings_backend "$new" || die "$BACKEND_ERR"
  mkdir -p "$dir"
  cat "$new" >"$dir/settings.yaml"
  [ "$public" != true ] || github_project_setup_private "$BACKEND_REPOSITORY" "$github_project_id" || exit 1
fi

case $BACKEND_TYPE in
  github-issues) github_issues_setup_labels "$BACKEND_REPOSITORY" || exit 1 ;;
  github-projects)
    new_project=
    [ "$create" != 1 ] || new_project=new
    github_project_setup_board "$BACKEND_GITHUB_PROJECT_URL" "$new_project" || exit 1
    github_issues_setup_labels "$BACKEND_REPOSITORY" "${GITHUB_PROJECT_LABELS[@]}" || exit 1 ;;
esac

for s in "${STAGES[@]}"; do mkdir -p "$dir/$s"; done
# cat, not mv: the usual file mode
[ -z "$new" ] || [ "$create" = 1 ] || cat "$new" >"$dir/settings.yaml"

bash "$here/build-board.sh" "$project" >/dev/null
finished=1
echo "$dir"
