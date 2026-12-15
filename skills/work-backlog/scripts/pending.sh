#!/usr/bin/env bash
# pending.sh <session-id>
#
# Prints what a blocked worker is waiting for:
#
#   kind: question|dialog|permission|none|unknown
#
#   <text, at most 40 lines>
#
# kind comes from `claude agents --json --all` and the session transcript,
# by the rules in lib/agent.sh: permission (it asks for a permission),
# dialog (the question tool), question (it asked in plain text and ended its
# turn) or none (a turn that just ended, or not blocked). One that can't be
# found (or a failing claude) is unknown.
#
# For a question, the text is the last assistant text block of the session
# transcript (${CLAUDE_CONFIG_DIR:-~/.claude}/projects/*/<sessionId>.jsonl);
# a longer one keeps its first 5 and last 34 lines, where the ask usually is.
# For a dialog or a permission request, which aren't in the transcript yet, or
# when the transcript has no text, it is the tail of `claude logs <id>` with
# the terminal escape sequences stripped.
set -uo pipefail

id="${1:?usage: pending.sh <session-id>}"
max=40

here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib/agent.sh
. "$here/lib/agent.sh"

agents="$(claude agents --json --all 2>/dev/null)"
if ! row="$(agent_status "$agents" "$id")"; then
  echo "kind: unknown"
  exit 0
fi
IFS=$'\t' read -r _ kind sid _ <<<"$row"

transcript=""
[ "$sid" != "-" ] && transcript="$(agent_transcript "$sid")"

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
