#!/usr/bin/env bash
# Usage: source scripts/inventory/backends/local/backend.sh   (backend_load does it)
# The local board: the ticket files are the storage. The contract is in ../../backend.sh.
# Input:  scripts/lib/inventory.sh sourced; BACKEND_PROJECT.
# Output: backend_finish writes the result into the ticket and prints done, gate or failed; a write
#   that fails keeps the output in <ID>.lost-output.txt. The other four do nothing.
# Exit:   0.

backend_refresh() { return 0; }
backend_begin() { return 0; }       # <id> <stage>
backend_worktree() { return 0; }    # <id> <worktree>
backend_interrupt() { return 0; }   # <id> <stage>

backend_finish() {  # <id> <stage> <kind> <action> <body> <why> <worktree>
  local id=$1 stage=$2 kind=$3 action=$4 body=$5 res
  if res=$(ticket_apply_result "$BACKEND_PROJECT" "$id" "$stage" "$kind" "$action" "$body"); then kind=$res
  else kind=failed; echo "run: $BACKEND_PROJECT/$id: $res; output kept in $(ticket_save_lost "$BACKEND_PROJECT" "$id" "$body")" >&2; fi
  echo "$kind"
}
