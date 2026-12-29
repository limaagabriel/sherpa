#!/usr/bin/env bash
# Usage: source scripts/inventory/backend.sh
#   backend_load <project>
# Names: <project>, BACKEND_PROJECT and `project` in this code mean sherpa's own board (its folder in
# the inventory). A GitHub Projects board is always `github_project` (BACKEND_GITHUB_PROJECT_URL).
# Picks where a board is stored: sources backends/<backend.type>/backend.sh, which defines the five
# backend_* functions below. run.sh calls them without knowing the type.
# Input:  scripts/lib/inventory.sh already sourced; <inventory_dir>/<project>/settings.yaml (see
#   settings_backend there).
# Output: none. Sets BACKEND_PROJECT, BACKEND_DIR (the project folder), BACKEND_TYPE,
#   BACKEND_REPOSITORY and BACKEND_GITHUB_PROJECT_URL.
# Exit:   0 loaded; 1 with the reason in BACKEND_ERR: settings_backend refused the file, or the type
#   has no backend.sh. Nothing is written. A backend.sh is sourced from inside backend_load, so a
#   top-level `declare` or `local` in it (or in what it sources) stays local: use `declare -g`.
#
# Contract of the five functions
#   All run in run.sh's own shell, never a subshell: what they set stays. So declare variables
#   `local` (run.sh has globals of its own), and do not `cd`, trap or `set`. git, gh and the like
#   must not write to stdout. Call a function that reports through a variable directly, not in
#   `$( )` or a pipeline, then read the variable.
#   Names starting with `run_` belong to run.sh.
#
#   backend_refresh
#     When: once per pass, under the pass lock, before board.md is first built and the stage folders
#       are read.
#     Exit: 0 go on; other: the pass ends with exit 1, and a loop tries again later.
#     set -e is off inside: check every step. Messages to stderr.
#   backend_begin <id> <stage>
#     When: for each ticket found queued, before its worktree. <id> is the file name without .md,
#       <stage> analyze, implement, shape or frame. It may rewrite the ticket, at the same path;
#       run.sh does not check it again.
#     Exit: 0 run it; other: skip it: no worktree, run, backend_finish or TICKET line, and the
#       pass's exit code does not change. board.md is rebuilt.
#     To fail the run instead of skipping it, return 0 and fail in backend_worktree.
#     set -e is off inside. Messages to stderr.
#   backend_worktree <id> <worktree>
#     When: the worktree is ready, before the runner. Not called when it could not be made.
#     Exit: 0 start the runner; other: no runner, the run failed, and BACKEND_WHY (one line, set it)
#       is the reason. backend_finish is still called, with that <worktree>.
#     set -e is off inside. Messages to stderr.
#   backend_finish <id> <stage> <kind> <action> <body> <why> <worktree>
#     When: once for each ticket backend_begin accepted, after its run or failure. Then run.sh
#       prints the TICKET line and rebuilds board.md.
#     <kind> done, gate or failed; <action> answers, approval, review or decision; <body> a file with
#     the output after the STATUS line, or the diagnosis when <why> is set; <why> why run.sh or
#     backend_worktree failed the run, else empty (also when the runner said FAILED); <worktree> its
#     path, empty when it could not be made.
#     Output: stdout is the final result and nothing else: done, gate or failed. run.sh sends it to a
#       file, so functions called here keep their variables; capture with `$( )` only one whose
#       stdout is the answer. Messages to stderr.
#     Exit: 0 once the result is printed (failed makes the pass exit 1). set -e is on inside: guard
#       every call that may fail. Any other exit ends the pass at once with that code.
#   backend_interrupt <id> <stage>
#     When: INT or TERM arrived after backend_begin was called and before backend_finish returned, so
#       either may be half done. A backend that must not undo a finish notes in a variable that it
#       started. Not called when the pass ends any other way (an error, kill -9): the next
#       backend_refresh has to recover those.
#     bash gets here after the running command ends; `sherpa loop` signals the whole process group,
#     so that command got the signal too, and a second one can end what this function starts.
#     Exit: ignored; the pass exits 130 or 143. set -e is off inside. Messages to stderr.

backend_load() {
  local dir
  BACKEND_PROJECT=$1
  BACKEND_DIR="$(inventory_dir)/$1"
  settings_backend "$BACKEND_DIR/settings.yaml" || return 1
  # settings_backend allows only known names, so the type cannot lead out of backends/
  dir=$(dirname "${BASH_SOURCE[0]}")/backends/$BACKEND_TYPE
  [ -f "$dir/backend.sh" ] || { BACKEND_ERR="backend type '$BACKEND_TYPE' has no backend.sh"; return 1; }
  source "$dir/backend.sh"
}
