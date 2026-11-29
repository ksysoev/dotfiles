#!/usr/bin/env bash
# status.sh [--if-changed] <state-dir> <owner/repo> <milestone-or-"">
#
# Prints a markdown table with one row per worker in <state-dir>/sessions.tsv,
# then a one-line queue summary, and writes the same bytes to
# <state-dir>/status.md:
#
#   | # | Issue | Session | Phase | Last activity | PR / CI | Blocked on |
#   queue: 2 ready · 1 blocked (#9 ← #12) · 1 waiting for merge (#7)
#
# Phase comes from the worker's notes (<git-common-dir>/implement-issue/<n>/):
# the first line of result.md, else the last log.md entry that names a phase,
# else which of plan.md / brief.md exist, else the agent state.
# Last activity is the mtime of the session transcript, else of the newest
# file in the notes dir. PR / CI is the newest PR that closes the issue.
#
# --if-changed: print and write nothing when the table (ignoring last activity)
# and the queue line are the same as last time (<state-dir>/status.sig).
# A failing claude or gh call shows `?` instead of stopping the script.
set -uo pipefail

if_changed=0
if [ "${1:-}" = "--if-changed" ]; then
  if_changed=1
  shift
fi
state="${1:?usage: status.sh [--if-changed] <state-dir> <owner/repo> <milestone>}"
repo="${2:?missing repo}"
milestone="${3:-}"

here="$(cd "$(dirname "$0")" && pwd)"
common="$(git rev-parse --path-format=absolute --git-common-dir)"
sessions="$state/sessions.tsv"
handled="$state/handled.txt"
titles="$state/titles.tsv"
projects="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
now="$(date +%s)"
mkdir -p "$state"
touch "$titles"

agents="$(claude agents --json --all 2>/dev/null)"
jq -e 'type == "array"' <<<"$agents" >/dev/null 2>&1 || agents='[]'
prs="$(gh pr list -R "$repo" --state all --limit 200 \
  --json number,url,state,closingIssuesReferences,statusCheckRollup 2>/dev/null)"
jq -e 'type == "array"' <<<"$prs" >/dev/null 2>&1 || prs=''
backlog="$("$here/backlog.sh" "$repo" "$milestone" 2>/dev/null)"
backlog_ok=$?

# mtime <file>: modification time in epoch seconds (BSD stat, then GNU stat).
mtime() {
  local t
  t="$(stat -f %m "$1" 2>/dev/null)"
  case "$t" in '' | *[!0-9]*) t="$(stat -c %Y "$1" 2>/dev/null)" ;; esac
  echo "$t"
}

# ago <epoch>: "HH:MM (Nm ago)" or "HH:MM (Nh ago)".
ago() {
  local hm mins
  hm="$(date -r "$1" +%H:%M 2>/dev/null || date -d "@$1" +%H:%M)"
  mins=$(((now - $1) / 60))
  if [ "$mins" -lt 60 ]; then
    echo "$hm (${mins}m ago)"
  else
    echo "$hm ($((mins / 60))h ago)"
  fi
}

# cell <text> [max]: escapes "|" and truncates to max characters with "…".
cell() {
  jq -Rr --argjson max "${2:-40}" \
    'if length > $max then .[0:$max - 1] + "…" else . end | gsub("\\|"; "\\|")' <<<"$1"
}

# title <issue>: from titles.tsv, else from GitHub (and cached).
title() {
  local t
  t="$(awk -F'\t' -v n="$1" '$1 == n {print $2; exit}' "$titles")"
  if [ -z "$t" ]; then
    t="$(gh issue view -R "$repo" "$1" --json title -q .title 2>/dev/null)"
    [ -n "$t" ] && printf '%s\t%s\n' "$1" "$t" >>"$titles"
  fi
  echo "${t:-?}"
}

# log_phase <log.md>: the phase of the last heading or bullet that names one.
log_phase() {
  awk '
    /^#+ / || /^- / {
      l = tolower($0); p = ""
      if (l ~ /(^|[^a-z0-9])ci([^a-z0-9]|$)/) p = "waiting for CI"
      else if (l ~ /pull request|phase 7|(^|[^a-z0-9])pr([^a-z0-9]|$)/) p = "PR open"
      else if (l ~ /manual|e2e|verif|phase 6/) p = "verifying"
      else if (match(l, /round [0-9]+/)) p = "reviewing (round " substr(l, RSTART + 6, RLENGTH - 6) ")"
      else if (l ~ /review|phase 5/) p = "reviewing"
      else if (l ~ /implement|phase 4/) p = "implementing"
      else if (l ~ /plan|phase 3/) p = "planning"
      else if (l ~ /phase 2|explor|requirement/) p = "exploring"
      if (p != "") last = p
    }
    END { print last }' "$1"
}

# pr_ci <issue>: "#<num> <ci>" for the newest PR that closes the issue, or "-".
pr_ci() {
  [ -z "$prs" ] && echo "?" && return
  jq -r --argjson n "$1" '
    [.[] | select(any(.closingIssuesReferences[]?; .number == $n))] | max_by(.number)
    | if . == null then "-" else
        (.statusCheckRollup // []) as $c
        | "#\(.number) " + (
          if .state == "MERGED" then "merged"
          elif .state == "CLOSED" then "closed"
          elif ($c | length) == 0 then "no checks"
          elif any($c[]; (.conclusion // .state // "" | ascii_upcase)
            | IN("FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED")) then "red"
          elif any($c[]; (.status // "COMPLETED") != "COMPLETED" or .state == "PENDING" or .state == "EXPECTED") then "pending"
          else "green" end)
      end' <<<"$prs"
}

out="$(mktemp "$state/status.XXXXXX")"
sig=""
{
  echo "| # | Issue | Session | Phase | Last activity | PR / CI | Blocked on |"
  echo "|---|---|---|---|---|---|---|"
} >"$out"

rows=0
while IFS=$'\t' read -r issue id reported _; do
  [ -z "${issue:-}" ] && continue
  rows=$((rows + 1))
  notes="$common/implement-issue/$issue"
  row="$(jq -r --arg id "$id" '[.[] | select(.id == $id)][0] | "\(.state // "gone")\t\(.sessionId // "")"' <<<"$agents")"
  cur="${row%%$'\t'*}"
  sid="${row#*$'\t'}"

  phase=""
  result=""
  if [ -s "$notes/result.md" ]; then
    result="$(head -n1 "$notes/result.md")"
    case "$result" in
      "status: pr-open"*) phase="PR open" ;;
      "status: stopped"*) phase="stopped: ${result#status: stopped }" ;;
      "status: failed"*) phase="failed: ${result#status: failed }" ;;
      *) phase="$result" ;;
    esac
  fi
  [ -z "$phase" ] && [ -f "$notes/log.md" ] && phase="$(log_phase "$notes/log.md")"
  if [ -z "$phase" ]; then
    if [ -f "$notes/plan.md" ]; then
      phase="implementing"
    elif [ -f "$notes/brief.md" ]; then
      phase="planning"
    elif [ -d "$notes" ]; then
      phase="exploring"
    else
      phase="agent: $cur"
    fi
  fi

  t=""
  if [ -n "$sid" ]; then
    for f in "$projects"/*/"$sid".jsonl; do
      [ -f "$f" ] && t="$(mtime "$f")" && break
    done
  fi
  if [ -z "$t" ] && [ -d "$notes" ]; then
    for f in "$notes"/*; do
      [ -f "$f" ] || continue
      m="$(mtime "$f")"
      [ -z "$t" ] || [ "$m" -gt "$t" ] && t="$m"
    done
  fi
  activity="-"
  [ -n "$t" ] && activity="$(ago "$t")"

  blocked="-"
  if [ "$cur" = "blocked" ]; then
    blocked="needs you: claude attach $id"
  elif [ "$reported" = "stalled" ]; then
    blocked="stalled: idle with no result"
  else
    case "$result" in "status: stopped"* | "status: failed"*) blocked="see result.md" ;; esac
  fi

  cells="$(cell "$(title "$issue")") | $id | $(cell "$phase" 50)"
  pr="$(pr_ci "$issue")"
  echo "| $issue | $cells | $activity | $pr | $blocked |" >>"$out"
  sig="$sig$issue|$cells|$pr|$blocked|$cur"$'\n'
done < <(cat "$sessions" 2>/dev/null)

[ "$rows" -eq 0 ] && echo "(no workers yet)" >>"$out"

if [ "$backlog_ok" -ne 0 ]; then
  queue="queue: unavailable"
else
  queue="$(
    {
      echo "__none__"
      cut -f1 "$sessions" 2>/dev/null
      cat "$handled" 2>/dev/null
    } | awk -F'\t' '
      NR == FNR { taken[$1] = 1; next }
      $2 == "ready" && !($1 in taken) { ready++ }
      $2 == "blocked" { blocked++; b = b (b == "" ? "" : ", ") "#" $1 " ← " $3 }
      $2 == "has-pr" { waiting++; w = w (w == "" ? "" : ", ") "#" $1 }
      END {
        line = "queue: " (ready + 0) " ready · " (blocked + 0) " blocked"
        if (b != "") line = line " (" b ")"
        line = line " · " (waiting + 0) " waiting for merge"
        if (w != "") line = line " (" w ")"
        print line
      }' - <(printf '%s\n' "$backlog")
  )"
fi
echo "$queue" >>"$out"
sig="$sig$queue"

sum="$(printf '%s' "$sig" | cksum)"
if [ "$if_changed" -eq 1 ] && [ "$sum" = "$(cat "$state/status.sig" 2>/dev/null)" ]; then
  rm -f "$out"
  exit 0
fi
cat "$out"
mv "$out" "$state/status.md"
echo "$sum" >"$state/status.sig"
