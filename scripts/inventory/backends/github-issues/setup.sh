#!/usr/bin/env bash
# Usage: source scripts/inventory/backends/github-issues/setup.sh
#   github_issues_setup_check <repository-url> <checkout>
#   github_issues_setup_labels <repository-url> [<label>...]
# The GitHub repository side of `sherpa init`; ../github-projects/setup.sh does the GitHub project's.
# Input:  <repository-url> as settings_backend gives it; <checkout> is the code checkout on this
#   machine. Needs gh, git and yq.
# Output: check writes nothing: it needs a gh login for the host, write or admin permission on the
#   repository, issues enabled, and an `origin` remote on <checkout>. labels creates the listed
#   labels (default GITHUB_ISSUES_LABELS; a github-projects board passes GITHUB_PROJECT_LABELS) that
#   the repository lacks and leaves existing labels as they are.
#   A failure prints one line on stderr.
# Exit:   0; 1 a check or a GitHub call failed. Sourced only; never run directly. Safe under
#   set -euo pipefail.

GITHUB_ISSUES_LABELS=(sherpa:frame sherpa:shape sherpa:implement sherpa:analyze sherpa:waiting sherpa:running)
GITHUB_PROJECT_LABELS=(sherpa:waiting sherpa:running)  # the card's column is the stage

_github_issues_setup_api() { # <host> <gh api args...>: the response, or gh's error line and 1
  local host=$1 out err rc=0; shift
  err=$(mktemp) || return 1
  out=$(gh api --hostname "$host" "$@" 2>"$err") || { out=$(head -n 1 "$err"); rc=1; }
  rm -f "$err"
  printf '%s\n' "$out"
  return "$rc"
}

github_issues_setup_check() {
  local url=$1 checkout=$2 host slug out login permission
  host=${url#https://}; host=${host%%/*}; slug=${url#https://*/}
  command -v gh >/dev/null 2>&1 || { echo "github-issues: gh is not installed" >&2; return 1; }
  gh auth status --hostname "$host" >/dev/null 2>&1 ||
    { echo "github-issues: gh is not logged in to $host (run: gh auth login --hostname $host)" >&2; return 1; }
  out=$(_github_issues_setup_api "$host" "repos/$slug") ||
    { echo "github-issues: cannot read $slug: $out" >&2; return 1; }
  [ "$(yq -p=json '.has_issues' <<<"$out")" = true ] ||
    { echo "github-issues: issues are disabled on $slug" >&2; return 1; }
  out=$(_github_issues_setup_api "$host" user) ||
    { echo "github-issues: cannot read the gh account on $host: $out" >&2; return 1; }
  login=$(yq -p=json '.login' <<<"$out") || return 1
  # GitHub answers this only to accounts with write access, so a failed call means no access too.
  # Only an admin or write answer passes: a silent failure or an unreadable answer is refused.
  permission=
  if out=$(_github_issues_setup_api "$host" "repos/$slug/collaborators/$login/permission"); then
    permission=$(yq -p=json '.permission' <<<"$out") || permission=
    out="permission is ${permission:-unknown}"
  fi
  case $permission in
    admin | write) ;;
    *) echo "github-issues: no write access to $slug: ${out:-the permission call failed}" >&2; return 1 ;;
  esac
  git -C "$checkout" remote get-url origin >/dev/null 2>&1 ||
    { echo "github-issues: the code checkout has no 'origin' remote: $checkout" >&2; return 1; }
}

github_issues_setup_labels() {
  local url=$1 host slug out have label
  shift
  local wanted=("$@")
  [ $# -gt 0 ] || wanted=("${GITHUB_ISSUES_LABELS[@]}")
  host=${url#https://}; host=${host%%/*}; slug=${url#https://*/}
  out=$(_github_issues_setup_api "$host" --paginate "repos/$slug/labels?per_page=100") ||
    { echo "github-issues: cannot read the labels of $slug: $out" >&2; return 1; }
  # GitHub label names ignore case
  have=$(yq -p=json '.[].name' <<<"$out" | tr '[:upper:]' '[:lower:]') || return 1
  for label in "${wanted[@]}"; do
    ! grep -qxF -- "$label" <<<"$have" || continue
    out=$(_github_issues_setup_api "$host" --method POST "repos/$slug/labels" -f "name=$label" \
      -f color=5319e7 -f "description=Used by sherpa loop") ||
      { echo "github-issues: cannot create the label $label on $slug: $out" >&2; return 1; }
  done
}
