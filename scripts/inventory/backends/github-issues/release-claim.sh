#!/usr/bin/env bash
# Usage: release-claim.sh <project> <issue number>   (`sherpa release`)
# Frees an issue that a machine still claims. Only for a machine that is off.
# Input:  <inventory_dir>/<project>/settings.yaml with backend.type github-issues;
#   <project dir>/claims/<id> when this machine took the claim. Needs gh, git, yq, ps.
# Output: a result the run posted in full, or an earlier notice, gets the label steps that are left.
#   Else an issue that is still a ticket loses sherpa:waiting, gets a "claim released by hand" notice
#   as a failed run and is parked with `fix`; a closed or opted-out one only loses sherpa:running.
#   Then the claim that was read is dropped; one taken meanwhile stays. No ticket file or claim
#   record on this machine changes. One line on stdout says what was done.
# Exit:   0 released; 1 refused or a step failed (one line on stderr; after a failed write it says
#   what was done, and whether running it again is safe); 2 usage.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$here/../../../lib/inventory.sh"
source "$here/../../backend.sh"

die() { echo "sherpa: $1" >&2; exit 1; }
# the last line a failed step printed
why() { local line; line=$(tail -n 1 "$tmp/err"); echo "${line#github-issues: }"; }
stop() { die "issue #$n is not released: $1. The claim is kept, and running the command again is safe"; }
unread() { # the issue cannot be turned into a ticket: why, and the way out
  local reason s sec
  reason=$(why)
  # half a result of an earlier stage blocks the issue; back at that stage it no longer does
  for s in "${LAYERS[@]}"; do
    sec=$(section_of "$s")
    [[ $reason != *" ${sec#*'## '} result misses a part" ]] ||
      die "issue #$n is not released: $reason. Move the stage label back to sherpa:$s, the stage of that result, then run release again"
  done
  die "issue #$n cannot be read, so nothing was changed: $reason. If GitHub could not be reached, run release again"
}

[ $# -eq 2 ] || { echo "usage: release-claim.sh <project> <issue number>" >&2; exit 2; }
project=$1 n=$2
[[ $n =~ ^[1-9][0-9]*$ ]] || { echo "sherpa: release needs an issue number, like 12" >&2; exit 2; }
valid_id "$project" && [ -d "$(inventory_dir)/$project" ] || die "unknown project: $project"
backend_load "$project" || die "$BACKEND_ERR"
[ "$BACKEND_TYPE" = github-issues ] || die "release is for GitHub boards only, and $project is a local one"
_github_issues_fetch_project "$project" # sets dir, url and prefix
id=$prefix$n
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

claims=$(github_issues_claim_list "$url" 2>"$tmp/err") ||
  die "the claims on GitHub cannot be read, so nothing was changed: $(why)"
sha=$(awk -v n="$n" '$1 == n { print $2 }' <<<"$claims")
[ -n "$sha" ] || die "no machine holds issue #$n, so there is nothing to release"

# a record of another claim is left over from a run that lost it
if [ -f "$dir/claims/$id" ] && read -r held pgid rest <"$dir/claims/$id" && [ "$held" = "$sha" ] &&
  _github_issues_run_alive "$pgid"; then
  die "issue #$n is being run on this machine: process group $pgid still has processes. List them with \`ps -A -o pid= -o pgid= -o args= | awk '\$2 == $pgid'\` and end them first"
fi

# a result posted in full is never covered: only when there is none is a notice posted
notice=$(_github_issues_notice_run "$sha")
did= next=
for run in "$sha" "$notice"; do
  rc=0; github_issues_publish_finish "$project" "$n" "$run" 2>"$tmp/err" || rc=$?
  case $rc in
    0) did="what was already posted stays the result, and its last steps are done"; break ;;
    1) stop "its result is already posted, but $(why)" ;;
    2) ;;
    *) unread ;;
  esac
done

if [ -z "$did" ]; then
  # into the temporary folder: the ticket copies of this machine stay as they are
  _github_issues_fetch_build "$url" "$n" "$tmp" "$id" 2>"$tmp/err" || unread
  stage=
  for s in "${LAYERS[@]}"; do [ ! -f "$tmp/new/$s/$id.md" ] || stage=$s; done
  if [ -z "$stage" ]; then
    _github_issues_label "$n" remove sherpa:running 2>"$tmp/err" || stop "$(why)"
    did="it is closed or opted out, so nothing was posted"
  else
    # with sherpa:waiting still on the issue, the park after the notice would not count
    _github_issues_label "$n" remove sherpa:waiting 2>"$tmp/err" || stop "nothing was changed, as $(why)"
    github_issues_publish "$project" "$n" "$stage" failed fix /dev/null \
      "claim released by hand, and work that was not pushed is still on that machine" "" "$notice" \
      2>"$tmp/err" || {
      reason=$(why)
      case $reason in
        *"cannot add the label"*) stop "the notice is posted, but $reason" ;;
        *"cannot remove the label"*) stop "the notice is posted and the issue parked, but $reason" ;;
        *) stop "sherpa:waiting is removed, but $reason" ;;
      esac
    }
    did="a notice is posted and it is parked with fix" next="; remove sherpa:waiting to run it again"
  fi
fi

if ! github_issues_claim_drop "$url" "$n" "$sha" 2>"$tmp/err"; then
  reason=$(why)
  # another claim, or none: running this again could take a claim from a machine that is on
  if claims=$(github_issues_claim_list "$url" 2>/dev/null) && ! grep -qxF "$n $sha" <<<"$claims"; then
    die "issue #$n: $did. The claim changed meanwhile, so it is left as it is"
  fi
  stop "$did, but $reason"
fi
echo "released issue #$n: $did$next"
