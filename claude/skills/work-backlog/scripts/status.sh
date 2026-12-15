#!/usr/bin/env bash
# status.sh [--if-changed] <state-dir> <owner/repo> <milestone-or-"">
#
# Prints a markdown table with one row per worker in <state-dir>/sessions.tsv,
# then a one-line queue summary, and writes the same bytes to
# <state-dir>/status.md:
#
#   | # | Issue | Session | Phase | Last activity | PR / CI | Blocked on |
#   queue: 2 ready · 1 blocked (#9 ← #12) · 1 waiting for merge (#7) · 1 needs triage · 0 needs review · 2 added this run
#   queue empty · watching for new issues (25 min left)
#
# The last line shows only while the --idle-exit timer runs (idle.sh).
# needs triage and needs review count the backlog issues with that status
# that the run hasn't started; added this run counts the issues issues.sh saw
# appear during the run (<state-dir>/issues.tsv), gone ones included.
#
# Phase comes from the worker's notes directory, the first of
# <jobs>/<session>/tmp/implement-issue/<n>/, <jobs>/<session>/tmp/notes/ and
# <git-common-dir>/implement-issue/<n>/ (once the job dir is gone) that has
# files (notes_dir in
# lib/notes.sh; <jobs> is ${CLAUDE_CONFIG_DIR:-~/.claude}/jobs): the first
# line of result.md, else the last log.md entry that names a phase, else
# which of plan.md / brief.md exist, else the agent state.
# Last activity is the mtime of the session transcript, else of the newest
# file in the notes dir. PR / CI is the newest PR that closes the issue,
# then its merge state from <state-dir>/prs.tsv (written by merge.sh):
# waiting for CI, waiting for review (a required or re-review), waiting for
# GitHub (mergeability), blocked by GitHub, in merge queue, gate unknown
# (retried), held: draft, sent back n/2, sent back (behind), merge failed,
# gave up (<kind>) or merged, as in
# `#23 red · sent back 1/2`. Phase is merged once merge.sh merged it.
# Blocked on tells a permission request from a plain-text question (which the
# coordinator answers) and a dialog (which needs you), a worker still stuck
# after an answer (watch.sh's still-blocked), and, for a worker that went on,
# the newest answer recorded in <state-dir>/answers.tsv (by the coordinator
# or relayed from the user).
#
# --if-changed: print and write nothing when the table (ignoring last activity)
# and the queue line (and whether the idle wait runs) are the same as last
# time (<state-dir>/status.sig).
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
# shellcheck source=SCRIPTDIR/lib/agent.sh
. "$here/lib/agent.sh"
# shellcheck source=SCRIPTDIR/lib/notes.sh
. "$here/lib/notes.sh"
sessions="$state/sessions.tsv"
handled="$state/handled.txt"
titles="$state/titles.tsv"
answers="$state/answers.tsv"
prs_tsv="$state/prs.tsv"
projects="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
now="$(date +%s)"
mkdir -p "$state"
touch "$titles"

agents="$(claude agents --json --all 2>/dev/null)"
agents_ok=1
if ! jq -e 'type == "array"' <<<"$agents" >/dev/null 2>&1; then
  agents_ok=0
fi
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

# ago <epoch>: "HH:MM (Nm ago)", "HH:MM (Nh ago)" or "HH:MM (Nd ago)".
ago() {
  local hm mins
  hm="$(date -r "$1" +%H:%M 2>/dev/null || date -d "@$1" +%H:%M)"
  mins=$(((now - $1) / 60))
  if [ "$mins" -lt 60 ]; then
    echo "$hm (${mins}m ago)"
  elif [ "$mins" -lt 2880 ]; then
    echo "$hm ($((mins / 60))h ago)"
  else
    echo "$hm ($((mins / 1440))d ago)"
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

# log_phase <log.md>: the phase of the last entry that names one. Entries are
# headings, or top-level bullets when the log has no phase headings.
log_phase() {
  awk '
    # Only the label an entry starts with counts, not words later in the line.
    /^#+ / || /^- / {
      l = tolower($0)
      sub(/^(#+|-) +/, "", l)
      sub(/^\*+/, "", l)
      p = ""
      if (l ~ /^phase [2-8]/) {
        n = substr(l, 7, 1)
        if (n == 2) p = "exploring"
        else if (n == 3) p = "planning"
        else if (n == 4) p = "implementing"
        else if (n == 5) p = "reviewing"
        else if (n == 6) p = "verifying"
        else if (n == 7) p = "PR open"
        else p = "waiting for CI"
      }
      if (match(l, /^(review |code review )?round [0-9]+/)) {
        r = substr(l, RSTART, RLENGTH)
        sub(/^[^0-9]*/, "", r)
        p = "reviewing (round " r ")"
      }
      else if (l ~ /^ci([^a-z0-9]|$)/) p = "waiting for CI"
      else if (l ~ /^(pr|pull request)([^a-z0-9]|$)/) p = "PR open"
      else if (l ~ /^(manual|e2e)/) p = "verifying"
      else if (p == "" && l ~ /^review/) p = "reviewing"
      else if (p == "" && l ~ /^implement/) p = "implementing"
      else if (p == "" && l ~ /^plan/) p = "planning"
      else if (p == "" && l ~ /^(explor|requirement)/) p = "exploring"
      if (p == "reviewing" && match(l, /round [0-9]+/)) p = "reviewing (round " substr(l, RSTART + 6, RLENGTH - 6) ")"
      if (p != "" && $0 ~ /^#/) hlast = p
      else if (p != "") blast = p
    }
    # A log with heading entries keeps notes in its bullets: read the headings.
    END { print (hlast != "" ? hlast : blast) }' "$1"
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
            | IN("FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE", "STALE")) then "red"
          elif any($c[]; (.status // "COMPLETED") != "COMPLETED" or .state == "PENDING" or .state == "EXPECTED") then "pending"
          elif any($c[]; (.conclusion // .state // "SUCCESS" | ascii_upcase)
            | IN("SUCCESS", "NEUTRAL", "SKIPPED") | not) then "red"
          else "green" end)
      end' <<<"$prs"
}

# merge_state <issue>: "<state>\t<label>" from prs.tsv, or nothing.
merge_state() {
  awk -F'\t' -v n="$1" -v max="${MAX_FIX:-2}" '$1 == n {
    split($6, v, " ")
    if ($4 == "merged") l = "merged"
    else if ($4 == "fixing" && v[1] == "behind") l = "sent back (behind)"
    else if ($4 == "fixing") l = "sent back " $5 "/" max
    else if ($4 == "gave-up") l = "gave up (" v[1] ")"
    else if ($4 == "held") l = "held: " v[1]
    else if ($6 == "merge-failed") l = "merge failed"
    else if ($6 == "queued") l = "in merge queue"
    else if (v[1] == "pending" && v[2] == "ci") l = "waiting for CI"
    else if (v[1] == "pending" && v[2] == "review") l = "waiting for review"
    else if (v[1] == "pending" && v[2] == "mergeable") l = "waiting for GitHub"
    else if (v[1] == "pending" && v[2] == "blocked") l = "blocked by GitHub"
    else if (v[1] == "unknown") l = "gate unknown"
    else l = "waiting"
    print $4 "\t" l
    exit
  }' "$prs_tsv" 2>/dev/null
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
  notes="$(notes_dir "$issue" "$id")"
  row="$(agent_status "$agents" "$id")"
  rc=$?
  IFS=$'\t' read -r cur kind sid _ <<<"$row"
  [ "$rc" -eq 1 ] && cur="gone" kind="none" sid=""
  [ "$rc" -eq 2 ] && cur="?" kind="none" sid=""
  [ "$sid" = "-" ] && sid=""

  phase=""
  result=""
  if [ -s "$notes/result.md" ]; then
    result="$(head -n1 "$notes/result.md")"
    case "$result" in
      "status: pr-open"*) phase="PR open" ;;
      "status: stopped "*) phase="stopped: ${result#status: stopped }" ;;
      "status: failed "*) phase="failed: ${result#status: failed }" ;;
      "status: stopped" | "status: failed") phase="${result#status: }" ;;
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

  # Newest of: the transcript, its subagent transcripts, the notes files.
  t=""
  files=()
  if [ -n "$sid" ]; then
    for f in "$projects"/*/"$sid".jsonl "$projects"/*/"$sid"; do
      [ -e "$f" ] && files+=("$f")
    done
  fi
  [ -d "$notes" ] && files+=("$notes")
  if [ "${#files[@]}" -gt 0 ]; then
    while IFS= read -r f; do
      m="$(mtime "$f")"
      [ -n "$m" ] || continue
      if [ -z "$t" ] || [ "$m" -gt "$t" ]; then t="$m"; fi
    done < <(find "${files[@]}" -type f 2>/dev/null)
  fi
  activity="-"
  [ -n "$t" ] && activity="$(ago "$t")"

  blocked="-"
  if [ -n "$result" ]; then
    case "$result" in "status: stopped"* | "status: failed"*) blocked="see result.md" ;; esac
  elif [ "$cur" = "?" ]; then
    blocked="?"
  elif [ "${reported%%:*}" = "still-blocked" ] && { [ "$cur" = "blocked" ] || [ "$cur" = "done" ]; }; then
    blocked="still blocked after answer: claude attach $id"
  elif [ "$cur" = "blocked" ] && [ "$kind" = "permission" ]; then
    blocked="permission prompt: claude attach $id"
  elif [ "$cur" = "blocked" ] && [ "$kind" = "dialog" ]; then
    blocked="needs you: claude attach $id"
  elif { [ "$cur" = "blocked" ] || [ "$cur" = "done" ]; } && [ "$reported" = "needs-input:question" ]; then
    # A question message (watch.sh); without it, blocked with no waitingFor is idle.
    blocked="question: coordinator is answering"
  elif [ "$reported" = "ended" ] || [ "$cur" = "failed" ] || [ "$cur" = "stopped" ] || [ "$cur" = "gone" ]; then
    blocked="ended ($cur) with no result: claude attach $id"
  elif [ "$reported" = "stalled" ]; then
    blocked="stalled: idle with no result"
  elif [ "$reported" = "done-no-result" ]; then
    blocked="done without result.md, PR open: claude attach $id"
  else
    last="$(awk -F'\t' -v id="$id" '$2 == id && $3 >= t {t = $3; by = $4} END {if (by != "") print by "\t" t}' \
      "$answers" 2>/dev/null)"
    if [ -n "$last" ]; then
      by="${last%%$'\t'*}"
      [ "$by" = "user" ] && by="you"
      hm="$(date -r "${last#*$'\t'}" +%H:%M 2>/dev/null || date -d "@${last#*$'\t'}" +%H:%M)"
      blocked="answered by $by $hm"
    fi
  fi

  pr="$(pr_ci "$issue")"
  merge="$(merge_state "$issue")"
  if [ -n "$merge" ]; then
    [ "${merge%%$'\t'*}" = "merged" ] && phase="merged"
    # GitHub's own "merged" says it already.
    case "$pr" in *" merged") ;; *) pr="$pr · ${merge#*$'\t'}" ;; esac
  fi
  cells="$(cell "$(title "$issue")") | $id | $(cell "$phase" 50)"
  echo "| $issue | $cells | $activity | $pr | $blocked |" >>"$out"
  sig="$sig$issue|$cells|$pr|$blocked"$'\n'
done < <(cat "$sessions" 2>/dev/null)

[ "$rows" -eq 0 ] && echo "(no workers yet)" >>"$out"

# Issues issues.sh saw appear during the run (origin new in issues.tsv).
added="$(awk -F'\t' '$6 == "new" {n++} END {print n + 0}' "$state/issues.tsv" 2>/dev/null)"
[ -n "$added" ] || added=0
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
      $2 == "blocked" && !($1 in taken) {
        blocked++
        if (blocked <= 5) b = b (b == "" ? "" : ", ") "#" $1 " ← " $3
        else if (blocked == 6) b = b ", …"
      }
      $2 == "has-pr" { waiting++; w = w (w == "" ? "" : ", ") "#" $1 }
      $2 == "needs-triage" && !($1 in taken) { triage++ }
      $2 == "needs-review" && !($1 in taken) { review++ }
      END {
        line = "queue: " (ready + 0) " ready · " (blocked + 0) " blocked"
        if (b != "") line = line " (" b ")"
        line = line " · " (waiting + 0) " waiting for merge"
        if (w != "") line = line " (" w ")"
        line = line " · " (triage + 0) " needs triage · " (review + 0) " needs review · " (added + 0) " added this run"
        print line
      }' added="$added" - <(printf '%s\n' "$backlog")
  )"
fi
echo "$queue" >>"$out"
sig="$sig$queue"

# The --idle-exit wait. The minutes left are not part of the signature, so a
# countdown alone is no change.
if left="$("$here/idle.sh" "$state" left 2>/dev/null)"; then
  echo "queue empty · watching for new issues ($left min left)" >>"$out"
  sig="$sig"$'\n'"idle"
fi

sum="$(printf '%s' "$sig" | cksum)"
# Without the agent states the table can't be trusted: don't post it as a change.
if [ "$if_changed" -eq 1 ] && [ "$agents_ok" -eq 0 ]; then
  rm -f "$out"
  exit 0
fi
if [ "$if_changed" -eq 1 ] && [ "$sum" = "$(cat "$state/status.sig" 2>/dev/null)" ]; then
  rm -f "$out"
  exit 0
fi
cat "$out"
mv "$out" "$state/status.md"
echo "$sum" >"$state/status.sig"
