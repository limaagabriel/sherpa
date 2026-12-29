#!/usr/bin/env bash
# Usage: test-backend.sh
# Input:  none; builds a temp SHERPA_CONFIG_DIR and a copy of the scripts with only the local backend.
#   Needs yq.
# Output: "PASS: all backend load cases" or FAIL lines plus "FAILED".
# Exit:   0 when every case passes, 1 otherwise.
set -u
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
source "$here/../lib/assert.sh"
export SHERPA_CONFIG_DIR="$tmp/cfg dir" HOME="$tmp/home"
source "$here/../lib/inventory.sh"
inv=$(inventory_dir)/p; conf=$inv/settings.yaml
copy=$tmp/scripts/inventory
mkdir -p "$inv" "$HOME" "$copy/backends"
# a copy, so the cases stay true whatever other backends the repo gets
cp -R "$here/../lib" "$tmp/scripts/"
cp "$here/run.sh" "$here/backend.sh" "$here/build-board.sh" "$copy/"
cp -R "$here/backends/local" "$copy/backends/"
source "$copy/backend.sh"

hooks=(backend_refresh backend_begin backend_worktree backend_finish backend_interrupt)
load() { # <settings.yaml text>: loads in a subshell; prints rc, type, the reason and the hooks defined
  if [ -n "$1" ]; then printf '%s\n' "$1" >"$conf"; else rm -f "$conf"; fi
  ( rc=0; backend_load p || rc=$?; n=0
    for h in "${hooks[@]}"; do [ "$(type -t "$h")" != function ] || n=$((n + 1)); done
    echo "$rc|$BACKEND_TYPE|$BACKEND_ERR|$n" )
}

for text in "" "runner: x" $'backend:\n  type: local'; do
  assert_eq "local from '$text'" "$(load "$text")" "0|local||5"
done
assert_eq "what load sets" "$(rm -f "$conf"; backend_load p; echo "$BACKEND_PROJECT|$BACKEND_DIR")" "p|$inv"

unknown="settings.yaml: unknown backend.type 'nope' (use local, github-issues or github-projects)"
assert_eq "unknown type" "$(load $'backend:\n  type: nope')" "1||$unknown|0"
# both lead to a real backend.sh if the type were used as a path
for type in ../backends/local local/../local; do
  assert_eq "path type $type" "$(load $'backend:\n  type: '"$type")" \
    "1||settings.yaml: unknown backend.type (use local, github-issues or github-projects)|0"
done
assert_eq "no backend.sh" \
  "$(load $'backend:\n  type: github-issues\n  repository: https://github.com/o/r')" \
  "1|github-issues|backend type 'github-issues' has no backend.sh|0"

# a GitHub project board: also backend.project, a project on the repository's host
github_project_settings() { # <project URL|""> [<repository>]: its settings.yaml
  printf 'backend:\n  type: github-projects\n  repository: %s\n' "${2-https://github.com/o/r}"
  [ -z "$1" ] || printf '  project: %s\n' "$1"
}
read_github_project() { # <settings.yaml text>: rc|type|repository|project URL|reason
  printf '%s\n' "$1" >"$conf"
  rc=0; settings_backend "$conf" || rc=$?
  echo "$rc|$BACKEND_TYPE|$BACKEND_REPOSITORY|$BACKEND_GITHUB_PROJECT_URL|$BACKEND_ERR"
}
board=https://github.com/users/alice/projects/4
assert_eq "no backend.sh for a project board" "$(load "$(github_project_settings "$board")")" \
  "1|github-projects|backend type 'github-projects' has no backend.sh|0"
assert_eq "a user's project" "$(read_github_project "$(github_project_settings "$board/")")" "0|github-projects|https://github.com/o/r|$board|"
org=https://GitHub.com/orgs/acme/projects/12
assert_eq "an organization's project, host in another case" "$(read_github_project "$(github_project_settings "$org")")" \
  "0|github-projects|https://github.com/o/r|$org|"
needs="needs the URL of a GitHub project, like https://github.com/users/<login>/projects/<number> (or /orgs/<org>/)"
view="takes the project's URL without a view: remove /views/<number>"
host="the project must be on the same host as backend.repository, github.com"
token="the URL must not carry a login or token (user:token@host)"
while IFS='|' read -r url why; do
  assert_eq "bad project $url" "$(read_github_project "$(github_project_settings "$url")")" "1||||settings.yaml: backend.project: $why"
done <<EOF
$board/views/1|$view
$board/views/1?layout=board|$view
http://github.com/users/alice/projects/4|$needs
https://github.com/alice/projects/4|$needs
https://github.com/users/alice/projects/x|$needs
https://github.com/users/alice/projects/04|$needs
https://github.com/o/r|$needs
https://github.example/users/alice/projects/4|$host
https://token@github.com/users/alice/projects/4|$token
EOF
for text in "$(github_project_settings "")" "$(github_project_settings "[1]")" "$(github_project_settings 4)"; do
  assert_contains "no project: $text" "$(read_github_project "$text")" "1||||settings.yaml: backend."
done
assert_eq "no project" "$(read_github_project "$(github_project_settings "")")" \
  "1||||settings.yaml: backend.type github-projects needs backend.project"
assert_eq "no repository" "$(read_github_project "$(github_project_settings "$board" '""')")" \
  "1||||settings.yaml: backend.type github-projects needs backend.repository"
for text in "" $'backend:\n  type: github-issues\n  repository: https://github.com/o/r\n  project: x'; do
  BACKEND_GITHUB_PROJECT_URL=left
  printf '%s\n' "$text" >"$conf"; settings_backend "$conf"
  assert_eq "no project URL for another type" "$BACKEND_GITHUB_PROJECT_URL" ""
done

printf 'runner: "true"\nbackend:\n  type: nope\n' >"$conf"
out=$(bash "$here/run.sh" p 2>&1); rc=$?
assert_exit "run: unknown type exit" "$rc" 2
assert_eq "run: unknown type message" "$out" "run: $unknown"
assert_eq "run: unknown type touches nothing" "$(ls -A "$inv")" "settings.yaml"

# a TERM inside a backend function: the trap runs there, with that function's locals in scope
cat >"$copy/backends/local/backend.sh" <<'FAKE'
backend_refresh() { printf '%s' "$tmp" >"$CTL/run-tmp"; }  # run.sh's temp dir
backend_begin() {
  local tmp=$CTL/own-tmp lock=$CTL/own-lock busy= stage=wrong
  mkdir "$tmp" "$lock"
  kill -TERM $$
}
backend_interrupt() { echo "$1 $2" >"$CTL/interrupted"; }
FAKE
export CTL="$tmp/ctl"
mkdir -p "$CTL" "$inv/frame"
printf 'backend:\n  type: local\n' >"$conf"
printf '# T\n' >"$inv/frame/T-1.md"
bash "$copy/run.sh" p >/dev/null 2>&1; rc=$?
assert_exit "TERM in a hook: exit" "$rc" 143
assert_eq "TERM in a hook: interrupt" "$(cat "$CTL/interrupted" 2>/dev/null)" "T-1 frame"
assert_eq "TERM in a hook: lock gone" "$([ -e "$inv/.lock" ] || echo gone)" gone
assert_eq "TERM in a hook: temp dir gone" \
  "$(d=$(cat "$CTL/run-tmp"); [ -n "$d" ] && [ ! -e "$d" ] && echo gone)" gone
assert_eq "TERM in a hook: backend's folders stay" \
  "$([ -d "$CTL/own-tmp" ] && [ -d "$CTL/own-lock" ] && echo stay)" stay

[ "$fail" = 0 ] && echo "PASS: all backend load cases" || { echo FAILED; exit 1; }
