#!/usr/bin/env bash
# pending.sh <session-id>
#
# Prints what a blocked worker is waiting for:
#
#   kind: question|dialog|permission|none|unknown
#
#   <text, at most 40 lines>
#
# kind comes from `claude agents --json --all`: a blocked session waiting on
# a "permission prompt" is permission, one with no waitingFor ended its turn
# with a plain-text question, any other waitingFor is a dialog (the question
# tool). A session that isn't blocked is none, one that can't be found (or a
# failing claude) is unknown.
#
# For a question, the text is the last assistant text block of the session
# transcript (${CLAUDE_CONFIG_DIR:-~/.claude}/projects/*/<sessionId>.jsonl).
# For a dialog or permission prompt, which aren't in the transcript yet, or
# when the transcript has no text, it is the tail of `claude logs <id>` with
# the terminal escape sequences stripped.
set -uo pipefail

id="${1:?usage: pending.sh <session-id>}"
projects="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
max=40

agents="$(claude agents --json --all 2>/dev/null)"
if ! jq -e 'type == "array"' <<<"$agents" >/dev/null 2>&1; then
  echo "kind: unknown"
  exit 0
fi
row="$(jq -r --arg id "$id" '
  [.[] | select(.id == $id)][0]
  | if . == null then "unknown\t"
    elif .state != "blocked" then "none\t\(.sessionId // "")"
    elif .waitingFor == "permission prompt" then "permission\t\(.sessionId // "")"
    elif (.waitingFor // "") == "" then "question\t\(.sessionId // "")"
    else "dialog\t\(.sessionId // "")" end' <<<"$agents")"
kind="${row%%$'\t'*}"
sid="${row#*$'\t'}"

echo "kind: $kind"
case "$kind" in none | unknown) exit 0 ;; esac

# last_text <transcript>: the last assistant text block, at most $max lines.
last_text() {
  jq -c 'select(.type == "assistant") | .message.content[]? | select(.type == "text") | .text' \
    "$1" 2>/dev/null | tail -n 1 | jq -r '.' 2>/dev/null | head -n "$max"
}

# screen <id>: the tail of `claude logs`, a terminal redraw stream, as text.
# Cursor moves become line breaks; other escape sequences, \r, runs of
# spaces, blank lines, box-drawing-only lines and box edges are dropped.
screen() {
  claude logs "$1" 2>/dev/null | perl -CSD -pe '
    s/\e\][^\a\e]*(?:\a|\e\\)//g;
    s/\e\[[0-9]*[BE]/\n/g;
    s/\e\[[0-9]*(?:;[0-9]*)?H/\n/g;
    s/\e\[[0-?]*[ -\/]*[@-~]//g;
    s/\e[()][0-9A-Za-z]//g;
    s/\e[=>78]//g;
    s/\r//g;
  ' | perl -CSD -ne '
    s/[ \t]+/ /g;
    s/^[ \x{2500}-\x{259F}]+|[ \x{2500}-\x{259F}]+$//g;
    next if /^[\s\x{2500}-\x{259F}]*$/;
    print;
  ' | tail -n "$max"
}

text=""
if [ "$kind" = "question" ] && [ -n "$sid" ]; then
  for f in "$projects"/*/"$sid".jsonl; do
    [ -f "$f" ] || continue
    text="$(last_text "$f")"
    break
  done
fi
[ -z "$text" ] && text="$(screen "$id")"

echo
echo "$text"
exit 0
