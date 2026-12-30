#!/usr/bin/env bash
# Usage: source scripts/lib/opencode.sh
# What `agent: opencode` in settings.yaml changes for the loop: the command of a stage, and how its
# output is read.
#   opencode_cmd <stage> <ticket-file>  sets the array OPENCODE_CMD: `opencode run` with a message that
#                           loads the `sherpa-<stage>` skill. An array, so nothing in it is read as shell
#                           code. --auto approves whatever is not denied. The only deny set here is for
#                           pushing, through OPENCODE_CONFIG_CONTENT, which replaces a value already set.
#   opencode_result <out> <err> <exit-code>  replaces the JSON events in <out> with the text of the last
#                           message, or with nothing when that message did not end with reason `stop`.
#                           For a failed run or no text, adds the last events, shortened, to <err>.
# Exit:   0. Never exits the caller. opencode_result needs jq. Sourced only; never run directly.

opencode_cmd() {
  local stage=$1 file=$2
  OPENCODE_CMD=(env 'OPENCODE_CONFIG_CONTENT={"permissions":[{"action":"shell","resource":"git push *","effect":"deny"}]}'
    opencode run --standalone --archived --auto --format json
    "Load the \`sherpa-$stage\` skill with the skill tool and follow it."$'\n\n'"Arguments: --unattended \"$file\"")
}

opencode_result() {
  local out=$1 err=$2 rc=$3
  jq -Rnr '
    [inputs | fromjson? | objects | select(.part.messageID? != null)] as $events
    | [$events[] | select(.part.messageID == $events[-1].part.messageID)]
    | select(map(select(.type == "step_finish")) | last | .part.reason == "stop")
    | map(select(.type == "text") | .part.text) | join("\n") | select(. != "")' "$out" >"$out.text" || : >"$out.text"
  if [ "$rc" -ne 0 ] || [ ! -s "$out.text" ]; then
    [ ! -s "$out" ] || { echo "last opencode events:"; tail -n 5 "$out" | jq -Rr '.[0:1000]' || true; } >>"$err"
  fi
  mv -f "$out.text" "$out"
}
