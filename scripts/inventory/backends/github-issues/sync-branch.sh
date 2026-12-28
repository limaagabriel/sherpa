#!/usr/bin/env bash
# Usage: source scripts/inventory/backends/github-issues/sync-branch.sh
#   github_issues_branch_in <worktree> <id> <expected-sha|"">
#   github_issues_branch_on <worktree> <id>
#   github_issues_branch_out <repository> <id>
# Moves a ticket's branch, refs/heads/<id>, between machines through the code repository's `origin`.
# Input:  <worktree> is the ticket's worktree (ensure-worktree.sh prints it); <repository> the main
#   checkout; <expected-sha> the last commit an earlier stage recorded. git uses the user's own login
#   settings and never prompts. Needs git 2.29 or newer (fetch --stdin), awk.
# Output: in: brings the worktree up to origin's branch before a stage. It only moves forward, or, when
#   every commit of the worktree is on origin or on another local branch, with `git reset --keep`;
#   uncommitted changes are never touched. on: checks the worktree is still on the branch. out: pushes
#   the branch, unforced, when origin lacks its commits; while origin has no such branch, commits the
#   main checkout's HEAD holds, or the branch was created from (read from its reflog), do not count,
#   so a stage without commits creates none. The main checkout's pre-push hook runs.
#   Nothing is printed on stdout; git's own messages go to stderr.
# Limits: once a stage has its own commits, pushing the branch also publishes the unpushed commits it
#   was created from. An agent that edits the shared .git/config can still change what the push runs.
# Exit:   0 done, or nothing to do; 1 with a fixed sentence in GITHUB_ISSUES_BRANCH_ERR, safe to post
#   on the issue (no git output, path or URL). Call them directly: a subshell loses the reason.
#   Sourced only; never run directly. Safe under set -euo pipefail.

GITHUB_ISSUES_BRANCH_ERR=

_github_issues_branch_git() { # <dir> <git args...>: git in <dir>, never prompting
  local dir=$1; shift
  # an inherited GIT_* variable must not decide which repository, index or refs are used
  env -u GIT_DIR -u GIT_COMMON_DIR -u GIT_WORK_TREE -u GIT_OBJECT_DIRECTORY -u GIT_INDEX_FILE \
    -u GIT_NAMESPACE GIT_TERMINAL_PROMPT=0 GIT_ASKPASS= GCM_INTERACTIVE=never \
    SSH_ASKPASS=false SSH_ASKPASS_REQUIRE=force \
    git -C "$dir" "$@"
}

_github_issues_branch_has() { # <dir> <commit> <tip>: <tip> contains <commit>
  _github_issues_branch_git "$1" merge-base --is-ancestor "$2" "$3"
}

# Sets _github_issues_branch_remote to origin's commit of <id> ("" when origin has no such branch)
# and _github_issues_branch_heads to one "^<sha>" line per branch on origin, all fetched.
_github_issues_branch_read() { # <dir> <id>
  local refs
  # --refmap= : fetch objects only, whatever the configured refspecs would move. It needs at least
  # one refspec, so an origin without branches is not fetched
  refs=$(_github_issues_branch_git "$1" ls-remote --heads origin) && { [ -z "$refs" ] ||
    awk '{ print $2 }' <<<"$refs" |
    _github_issues_branch_git "$1" fetch -q --no-tags --no-recurse-submodules --refmap= --stdin origin >&2; } || {
    GITHUB_ISSUES_BRANCH_ERR="Could not read the ticket's branch from origin. Check that this machine can reach and log in to origin, then run the stage again."
    return 1
  }
  _github_issues_branch_remote=$(awk -v ref="refs/heads/$2" '$2 == ref { print $1 }' <<<"$refs")
  _github_issues_branch_heads=$(awk 'NF { print "^" $1 }' <<<"$refs")
}

# succeeds when a file <commit> adds would replace something untracked or ignored in the worktree
_github_issues_branch_in_the_way() { # <worktree> <commit>
  local path others
  while IFS= read -r -d '' path; do
    [ -e "$1/$path" ] || [ -L "$1/$path" ] || continue
    # lists a file or link, and whatever a directory holds that is untracked, ignored or not
    others=$(_github_issues_branch_git "$1" --literal-pathspecs ls-files --others -- "$path") &&
      [ -z "$others" ] || return 0
  # a failed diff adds an empty name: git will not list one, so the move is refused
  done < <(_github_issues_branch_git "$1" diff -z -O/dev/null --name-only --no-renames \
    --diff-filter=A HEAD "$2" || printf '\0')
  return 1
}

github_issues_branch_on() {
  local ref
  ref=$(_github_issues_branch_git "$1" symbolic-ref -q HEAD) && [ "$ref" = "refs/heads/$2" ] || {
    GITHUB_ISSUES_BRANCH_ERR="The worktree is not on the ticket's branch. Check that branch out in it, then run the stage again."
    return 1
  }
}

github_issues_branch_in() {
  local wt=$1 id=$2 expected=$3 remote others own
  local stuck="git could not move the worktree to the branch on origin, usually because of uncommitted changes or files in the way. Commit or remove them, then run the stage again."
  github_issues_branch_on "$wt" "$id" || return 1
  _github_issues_branch_read "$wt" "$id" || return 1
  remote=$_github_issues_branch_remote

  if [ -z "$remote" ]; then
    [ -z "$expected" ] || {
      GITHUB_ISSUES_BRANCH_ERR="origin has no branch for this ticket, although an earlier stage recorded code. Push that branch from the machine that made it, then run the stage again."
      return 1
    }
    return 0
  fi
  [ -z "$expected" ] || _github_issues_branch_has "$wt" "$expected" "$remote" || {
    GITHUB_ISSUES_BRANCH_ERR="The ticket's branch on origin lacks the commit an earlier stage recorded. Push that commit from the machine that made it, then run the stage again."
    return 1
  }
  ! _github_issues_branch_has "$wt" "$remote" HEAD || return 0

  if _github_issues_branch_has "$wt" HEAD "$remote"; then
    _github_issues_branch_git "$wt" merge -q --ff-only --no-autostash --no-overwrite-ignore "$remote" >&2 ||
      { GITHUB_ISSUES_BRANCH_ERR=$stuck; return 1; }
    return 0
  fi

  # HEAD is not behind origin: move it only if every commit it has stays reachable elsewhere
  others=$(_github_issues_branch_git "$wt" for-each-ref --format='^%(objectname) %(refname)' refs/heads |
    awk -v ref="refs/heads/$id" '$2 != ref { print $1 }') &&
    own=$(printf '%s\n' $_github_issues_branch_heads $others | _github_issues_branch_git "$wt" rev-list -n 1 HEAD --stdin) &&
    [ -z "$own" ] || {
    GITHUB_ISSUES_BRANCH_ERR="The ticket's branch has different commits on this machine and on origin. Merge or rebase them by hand on this machine, then run the stage again."
    return 1
  }
  # reset --keep drops a staged version and overwrites ignored files, so rule both out first
  _github_issues_branch_git "$wt" diff --cached --quiet &&
    ! _github_issues_branch_in_the_way "$wt" "$remote" &&
    _github_issues_branch_git "$wt" reset -q --keep "$remote" >&2 ||
    { GITHUB_ISSUES_BRANCH_ERR=$stuck; return 1; }
}

# succeeds when the GIT_TRACE2_EVENT file <file> shows a pre-push hook that failed; git's own
# messages are translated, this is not
_github_issues_branch_hook_failed() { # <file>
  awk '
    function field(name,   v) {
      if (!match($0, "\"" name "\":(\"[^\"]*\"|-?[0-9]+)")) return ""
      v = substr($0, RSTART, RLENGTH); sub(/^[^:]*:/, "", v); return v
    }
    /"event":"child_start"/ && /"hook_name":"pre-push"/ { hook[field("sid") field("child_id")] = 1 }
    /"event":"child_exit"/ && ((field("sid") field("child_id")) in hook) && field("code") != "0" { failed = 1 }
    END { exit !failed }
  ' "$1" </dev/null # awk skips an empty <file> and would wait on stdin
}

github_issues_branch_out() {
  local repo=$1 id=$2 ref=refs/heads/$2 tip born own trace out hook=0
  [[ $id =~ ^sherpa-[a-z0-9._-]+-[a-z0-9._-]+-[1-9][0-9]*$ ]] || {
    GITHUB_ISSUES_BRANCH_ERR="The ticket ID is not a GitHub ticket ID, so no branch was pushed. Check this board's ticket files."
    return 1
  }
  tip=$(_github_issues_branch_git "$repo" rev-parse -q --verify "$ref^{commit}") || {
    GITHUB_ISSUES_BRANCH_ERR="The code checkout has no branch for this ticket. Check the worktree settings, then run the stage again."
    return 1
  }
  _github_issues_branch_read "$repo" "$id" || return 1

  if [ -n "$_github_issues_branch_remote" ]; then
    ! _github_issues_branch_has "$repo" "$tip" "$_github_issues_branch_remote" || return 0
  else
    # born: the commit the branch was created from, unless that reflog entry has expired
    born=$(_github_issues_branch_git "$repo" log -g --format='%H %gs' "$ref") &&
      born=$(awk '{ first = /^[0-9a-f]+ branch: Created/ ? "^" $1 : "" } END { print first }' <<<"$born") &&
      own=$(printf '%s\n' '^HEAD' $born $_github_issues_branch_heads |
        _github_issues_branch_git "$repo" rev-list -n 1 "$tip" --stdin) || {
      GITHUB_ISSUES_BRANCH_ERR="Could not tell whether the ticket's branch has new commits, so nothing was pushed. Check the code checkout on this machine, then run the stage again."
      return 1
    }
    [ -n "$own" ] || return 0
  fi

  trace=$(mktemp) || trace= # without it a hook refusal reads as a failed push
  # one ref, unforced; the flags and the mirror override keep the user's push settings from adding more
  out=$(GIT_TRACE2_EVENT=$trace _github_issues_branch_git "$repo" -c remote.origin.mirror=false \
    push --porcelain --no-follow-tags --no-recurse-submodules origin "$ref:$ref") && { rm -f "$trace"; return 0; }
  printf '%s\n' "$out" >&2
  ! _github_issues_branch_hook_failed "$trace" || hook=1
  rm -f "$trace"

  if [ "$hook" = 1 ]; then
    GITHUB_ISSUES_BRANCH_ERR="The pre-push hook of the code checkout refused the push, so the commits are only on that machine. Push the ticket's branch there by hand to see why, fix it, then run the stage again."
  elif grep -q $'^!\t' <<<"$out"; then
    GITHUB_ISSUES_BRANCH_ERR="origin refused the push of the ticket's branch: it moved, or a rule there forbids it. The commits are only on this machine; reconcile the branch by hand, then run the stage again."
  else
    GITHUB_ISSUES_BRANCH_ERR="Could not push the ticket's branch to origin, so the commits are only on this machine. Check that it can reach origin and may push there, then run the stage again."
  fi
  return 1
}
