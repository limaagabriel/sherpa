#!/usr/bin/env bash
# Usage: source scripts/inventory/backends/github-issues/claim.sh
#   github_issues_claim_take <repository-url> <n> <stage> <record-file>
#   github_issues_claim_holds <repository-url> <n> <record-file>
#   github_issues_claim_drop <repository-url> <n> <sha>
#   github_issues_claim_list <repository-url>
#   github_issues_claim_stage <repository-url> <n> <sha>
# Input:  a claim is the git ref refs/sherpa/claims/<n> in the issues repo; it exists only while one
#   machine holds issue <n>. Git logs in through `gh auth git-credential` and never prompts.
#   SHA-1 and SHA-256 repositories both work: take reads the format from the repository's HEAD (an
#   empty one gets git's default), drop and stage from the length of <sha>.
# Output: take writes <record-file> as one line, "<commit sha> <process group> <stage>", before it
#   pushes. The commit is new each time, has no parent, and names only `sherpa`; its message says
#   "stage <stage>", so another machine can tell what ran. take replaces any <record-file>, so settle
#   an earlier one first. list prints one "<n> <sha>" line per claim. stage prints the <stage> the
#   claim <sha> of issue <n> names.
#   Failures print a reason on stderr.
# Exit:   take: 0 taken, 1 not taken (the record is removed, or never written when HEAD cannot be
#   read; it is kept only when GitHub could not be read to tell whether the push landed). holds: 0 the ref still equals the recorded sha,
#   1 it does not or there is no record, 2 GitHub could not be read. drop: 0 deleted, 1 not (the ref
#   is deleted only while it equals <sha>). list: 0, or 1 when GitHub could not be read. stage: 0, or
#   1 when GitHub could not be read, the claim is no longer <sha>, or it does not name exactly one stage.
#   Sourced only; never run directly. Safe under set -euo pipefail.

_github_issues_claim_git() { # <dir> <git args...>: git in <dir>, logged in through gh, never prompting
  local dir=$1; shift
  env -u GIT_DIR -u GIT_COMMON_DIR -u GIT_WORK_TREE -u GIT_OBJECT_DIRECTORY GIT_TERMINAL_PROMPT=0 GIT_ASKPASS= \
    SSH_ASKPASS=false SSH_ASKPASS_REQUIRE=force \
    git -C "$dir" -c credential.helper= -c 'credential.helper=!gh auth git-credential' "$@"
}

_github_issues_claim_init() { # <dir> <hash, or empty>: bare repo in <dir>, in the hash's object format
  local format=()
  case ${#2} in
    40) format=(--object-format=sha1) ;;
    64) format=(--object-format=sha256) ;;
  esac
  _github_issues_claim_git "$1" init -q --bare ${format[@]+"${format[@]}"} .
}

_github_issues_claim_why() { # <git stderr file>: the line that says why git failed
  grep -m1 -E '^( !|fatal:|remote:|error:)' "$1" || tail -n 1 "$1"
}

github_issues_claim_take() {
  ( url=$1 n=$2 stage=$3 record=$4 ref=refs/sherpa/claims/$2
    [[ $n =~ ^[1-9][0-9]*$ ]] || { echo "github-issues: not an issue number: $n" >&2; exit 1; }
    tmp=$(mktemp -d) || exit 1
    trap 'rm -rf "$tmp"' EXIT
    head=$(_github_issues_claim_git / ls-remote "$url" HEAD 2>"$tmp/err") ||
      { echo "github-issues: claim for issue $n not taken: cannot read $url: $(_github_issues_claim_why "$tmp/err")" >&2; exit 1; }
    _github_issues_claim_init "$tmp" "${head%%[[:space:]]*}" || exit 1
    tree=$(_github_issues_claim_git "$tmp" mktree </dev/null) || exit 1
    nonce=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n') && [ ${#nonce} -eq 32 ] || exit 1
    export GIT_AUTHOR_NAME=sherpa GIT_AUTHOR_EMAIL=sherpa@sherpa.invalid GIT_AUTHOR_DATE="$(date +%s) +0000"
    export GIT_COMMITTER_NAME=sherpa GIT_COMMITTER_EMAIL=sherpa@sherpa.invalid GIT_COMMITTER_DATE=$GIT_AUTHOR_DATE
    sha=$(_github_issues_claim_git "$tmp" commit-tree "$tree" -m "sherpa claim $nonce" -m "stage $stage") || exit 1
    pgid=$(ps -o pgid= -p $$) || exit 1
    printf '%s %s %s\n' "$sha" "${pgid//[[:space:]]/}" "$stage" >"$record" || exit 1

    # not forced: an existing claim refuses the push
    _github_issues_claim_git "$tmp" push -q "$url" "$sha:$ref" 2>"$tmp/err" && exit 0
    # a failed push may still have landed, so the ref decides
    if claims=$(github_issues_claim_list "$url"); then
      grep -qxF "$n $sha" <<<"$claims" && exit 0
      rm -f "$record"
      echo "github-issues: claim for issue $n not taken: $(_github_issues_claim_why "$tmp/err")" >&2
    else
      echo "github-issues: claim for issue $n not taken: the push failed and the claim cannot be read; record kept" >&2
    fi
    exit 1 )
}

github_issues_claim_holds() {
  local sha rest claims
  [ -f "$3" ] && read -r sha rest <"$3" || return 1
  claims=$(github_issues_claim_list "$1") || return 2
  grep -qxF "$2 $sha" <<<"$claims"
}

github_issues_claim_drop() {
  ( url=$1 n=$2 sha=$3 ref=refs/sherpa/claims/$2
    [[ $n =~ ^[1-9][0-9]*$ && $sha =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] ||
      { echo "github-issues: not an issue number and a commit: $n $sha" >&2; exit 1; }
    tmp=$(mktemp -d) || exit 1
    trap 'rm -rf "$tmp"' EXIT
    _github_issues_claim_init "$tmp" "$sha" || exit 1
    # the lease makes this a compare-and-delete: another holder's claim stays
    _github_issues_claim_git "$tmp" push -q --force-with-lease="$ref:$sha" "$url" ":$ref" 2>"$tmp/err" ||
      { echo "github-issues: claim for issue $n not dropped: $(_github_issues_claim_why "$tmp/err")" >&2; exit 1; } )
}

github_issues_claim_list() {
  local refs
  refs=$(_github_issues_claim_git / ls-remote "$1" 'refs/sherpa/claims/*') ||
    { echo "github-issues: cannot read the claims of $1" >&2; return 1; }
  # ls-remote matches a pattern against the end of a name, so keep exact names only
  awk '$2 ~ /^refs\/sherpa\/claims\/[1-9][0-9]*$/ { sub(/.*\//, "", $2); print $2, $1 }' <<<"$refs"
}

github_issues_claim_stage() {
  ( url=$1 n=$2 sha=$3
    tmp=$(mktemp -d) || exit 1
    trap 'rm -rf "$tmp"' EXIT
    _github_issues_claim_init "$tmp" "$sha" || exit 1
    _github_issues_claim_git "$tmp" fetch -q "$url" "refs/sherpa/claims/$n" 2>/dev/null ||
      { echo "github-issues: cannot read the claim of issue $n" >&2; exit 1; }
    # the fetch brought the claim that is there now, so <sha> is missing when another replaced it
    message=$(_github_issues_claim_git "$tmp" log -1 --format=%B "$sha" 2>/dev/null) ||
      { echo "github-issues: the claim of issue $n changed meanwhile" >&2; exit 1; }
    stage=$(sed -nE 's/^stage (frame|shape|implement|analyze)$/\1/p' <<<"$message")
    # anyone who can push can write a claim: two such lines are not a stage
    [[ $stage =~ ^(frame|shape|implement|analyze)$ ]] ||
      { echo "github-issues: the claim of issue $n does not name one stage; once its machine is off," \
        "delete refs/sherpa/claims/$n by hand" >&2; exit 1; }
    echo "$stage" )
}
