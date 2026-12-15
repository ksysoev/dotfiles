# shellcheck shell=bash
# lib/agent.sh: what a worker is blocked on, sourced by watch.sh, pending.sh
# and status.sh. The rules live here only; the callers keep their own words
# for the results (gone, unknown, ?).
#
#   agent_status <agents-json> <agent-id>
#     <agents-json> is the output of `claude agents --json --all` the caller
#     already has. Prints one line
#
#       <state>\t<kind>\t<sessionId>\t<epoch>
#
#     and returns 0. Empty fields are "-" (tab is whitespace for IFS, so
#     consecutive tabs would collapse in `IFS=$'\t' read`).
#       state      claude agents' state as is (blocked, done, working, ...)
#       kind       permission  blocked on one of the four permission
#                              waitingFor values in agent_status
#                  dialog      blocked on any other waitingFor (the question
#                              tool)
#                  question    blocked with no waitingFor, or done, and the
#                              transcript's last assistant entry has a
#                              question line (see _agent_last_assistant)
#                  none        anything else (with blocked: the turn ended)
#       sessionId  the agent's session id
#       epoch      when the transcript's last assistant entry was written
#     Returns 1 with no output when the agent is not in the list (or its row
#     has no state), 2 when the list could not be read (not a JSON array,
#     e.g. empty because `claude agents` failed).
#
#   agent_transcript <sessionId>
#     Prints the path of the session transcript,
#     ${CLAUDE_CONFIG_DIR:-~/.claude}/projects/*/<sessionId>.jsonl, or returns
#     1 with no output.
#
# Only the last 200 lines of a transcript are read for the epoch and the
# question check: a transcript can be large.

agent_transcript() {
  local f
  for f in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"/*/"$1".jsonl; do
    [ -f "$f" ] || continue
    echo "$f"
    return 0
  done
  return 1
}

# _agent_last_assistant <sessionId>: "<epoch>\t<q>" for the transcript's last
# assistant entry, where q is 1 when a line of its text starts with QUESTION:
# (after spaces, #, * or _).
_agent_last_assistant() {
  local f
  f="$(agent_transcript "$1")" || return 0
  tail -n 200 "$f" | jq -c 'select(.type == "assistant" and .isSidechain != true)
    | [(try (.timestamp | sub("\\.[0-9]+"; "") | fromdateiso8601) catch ""),
      ([.message.content[]? | select(.type == "text") | .text] | join("\n")
        | if test("(^|\\n)[ \\t#*_]*QUESTION:") then 1 else 0 end)]' 2>/dev/null |
    tail -n 1 | jq -r '"\(.[0])\t\(.[1])"' 2>/dev/null
}

agent_status() {
  local row state waiting sid last at q kind
  jq -e 'type == "array"' <<<"$1" >/dev/null 2>&1 || return 2
  row="$(jq -r --arg id "$2" '[.[] | select(.id == $id)][0]
    | if . == null or (.state // "") == "" then ""
      else "\(.state)\t\(.waitingFor // "")\t\(.sessionId // "")" end' <<<"$1")"
  [ -n "$row" ] || return 1
  state="${row%%$'\t'*}"
  sid="${row##*$'\t'}"
  waiting="${row#*$'\t'}"
  waiting="${waiting%$'\t'*}"

  last=""
  [ -n "$sid" ] && last="$(_agent_last_assistant "$sid")"
  at="${last%%$'\t'*}"
  q="${last#*$'\t'}"

  kind="none"
  case "$state" in
    blocked)
      case "$waiting" in
        "permission prompt" | "sandbox request" | "worker request" | "goal proposal") kind="permission" ;;
        "") [ "$q" = "1" ] && kind="question" ;;
        *) kind="dialog" ;;
      esac
      ;;
    done) [ "$q" = "1" ] && kind="question" ;;
  esac

  printf '%s\t%s\t%s\t%s\n' "$state" "$kind" "${sid:--}" "${at:--}"
}
