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
# a "permission prompt", "sandbox request", "worker request" or "goal
# proposal" is permission, any other waitingFor is a dialog (the question
# tool). A blocked session with no waitingFor, or a done one, is a question
# when its last message has a line starting with QUESTION: (after spaces,
# #, * or _); without it the turn just ended. Any other session is none, one
# that can't be found (or a failing claude) is unknown.
#
# For a question, the text is the last assistant text block of the session
# transcript (${CLAUDE_CONFIG_DIR:-~/.claude}/projects/*/<sessionId>.jsonl);
# a longer one keeps its first 5 and last 34 lines, where the ask usually is.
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
row="$(jq -r --arg id "$id" '[.[] | select(.id == $id)][0]
  | if . == null then "unknown" else "\(.state // "")\t\(.waitingFor // "")\t\(.sessionId // "")" end' <<<"$agents")"
cur="${row%%$'\t'*}"
sid="${row##*$'\t'}"
waiting="${row#*$'\t'}"
waiting="${waiting%$'\t'*}"

transcript=""
if [ "$cur" != "unknown" ] && [ -n "$sid" ]; then
  for f in "$projects"/*/"$sid".jsonl; do
    [ -f "$f" ] && transcript="$f" && break
  done
fi

# asked_in_text: a line of the transcript's last assistant entry starts with
# QUESTION:.
asked_in_text() {
  [ -n "$transcript" ] || return 1
  [ "$(jq -c 'select(.type == "assistant" and .isSidechain != true)
    | [.message.content[]? | select(.type == "text") | .text] | join("\n")
    | test("(^|\\n)[ \\t#*_]*QUESTION:")' "$transcript" 2>/dev/null | tail -n 1)" = "true" ]
}

case "$cur" in
  unknown) kind="unknown" ;;
  blocked)
    case "$waiting" in
      "permission prompt" | "sandbox request" | "worker request" | "goal proposal") kind="permission" ;;
      "") if asked_in_text; then kind="question"; else kind="none"; fi ;;
      *) kind="dialog" ;;
    esac
    ;;
  done) if asked_in_text; then kind="question"; else kind="none"; fi ;;
  *) kind="none" ;;
esac

echo "kind: $kind"
case "$kind" in none | unknown) exit 0 ;; esac

# last_text <transcript>: the last assistant text block. Past $max lines it
# keeps the first 5, a "…" line and the last $max - 6.
last_text() {
  local t n
  t="$(jq -c 'select(.type == "assistant" and .isSidechain != true)
    | .message.content[]? | select(.type == "text") | .text' "$1" 2>/dev/null |
    tail -n 1 | jq -r '.' 2>/dev/null)"
  n="$(printf '%s\n' "$t" | wc -l)"
  if [ "$n" -le "$max" ]; then
    printf '%s\n' "$t"
  else
    printf '%s\n' "$t" | head -n 5
    echo "…"
    printf '%s\n' "$t" | tail -n $((max - 6))
  fi
}

# screen <id>: the tail of `claude logs`, a terminal redraw stream, as text.
# Cursor moves down or to a position become line breaks, cursor moves forward
# or to a column become spaces; other escape sequences, \r, runs of spaces, blank lines,
# box-drawing-only lines, box edges and spinner-glyph lines are dropped.
screen() {
  claude logs "$1" 2>/dev/null | perl -CSD -pe '
    s/\e\][^\a\e]*(?:\a|\e\\)//g;
    s/\e\[([0-9]*)C/" " x ($1 eq "" ? 1 : $1)/ge;
    s/\e\[[0-9]*G/ /g;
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
    next if /^[^\p{L}\p{N}]{1,2}$/;
    print;
  ' | tail -n "$max"
}

text=""
[ "$kind" = "question" ] && [ -n "$transcript" ] && text="$(last_text "$transcript")"
[ -z "$text" ] && text="$(screen "$id")"

echo
echo "$text"
exit 0
