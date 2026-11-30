#!/usr/bin/env bash
# issues.sh [--seed | --full] <state-dir> <owner/repo> <milestone-or-"">
#
# Notices issues that are added, changed or removed in the run's scope (the
# milestone, or the whole open backlog) and prints one line per change:
#
#   new <issue> <status> <detail>      an issue appeared in scope
#   changed <issue> <status> <detail>  its backlog.sh status changed (a label
#                                      or blocker change, e.g. needs-triage
#                                      removed by hand)
#   gone <issue>                       closed or left the milestone, and the
#                                      run never started it
#   gone <issue> <session>             the same for an issue whose worker is
#                                      still active (not finished or ended)
#                                      and whose PR merge.sh doesn't track
#                                      (prs.tsv)
#
# Issues the run started (sessions.tsv) or set aside (handled.txt) get no new
# or changed lines, and no gone line once their worker is finished or ended:
# the run already tracks them.
#
# What it has seen is <state-dir>/issues.tsv, one row per issue:
#
#   <number>  <status>  <detail>  <labels>  <first seen epoch>  <seed|new>
#
# seed rows were there when the queue was first built, new rows were added
# during the run. A gone issue keeps its row with status gone, so the run
# can count what it added. If it comes back it is announced as new again,
# but keeps its origin and first seen time.
#
# A cheap check comes first: open issue numbers and labels from
# `gh issue list`. Its signature and the time of the check are kept in
# <state-dir>/issues.sig. backlog.sh (the full query) runs only when the
# signature changed. Without a flag the check runs at most every
# ISSUES_EVERY_SEC (default 300) seconds; in between it prints nothing.
#
#   --full  always run the check and backlog.sh (the watcher's ready check,
#           so the backlog is read once), and write the backlog to
#           <state-dir>/backlog.tsv.
#   --seed  build the queue at the start of a run: run backlog.sh, print its
#           lines, write backlog.tsv, and seed issues.tsv with every issue
#           unless it exists already (a resume keeps what the run knew, and
#           announces only what is new since).
#
# issues.sig is "<epoch>\t<signature>\t<misses>". The time is written before
# the gh calls, so a failing GitHub is retried every ISSUES_EVERY_SEC too.
#
# The search index behind backlog.sh can lag behind `gh issue list`. When the
# two disagree on the issues or their labels, nothing is printed or stored
# (issues.tsv, the signature, and with --full backlog.tsv stay as they were),
# it exits 2, and the next due check reads both again. After MAX_MISSES
# (default 3) such reads in a row the backlog is trusted as it is, so a gap
# that never closes (the search API stops at 1000 results) can't stop the
# watch; it is then read on every due check until the two agree. A --seed
# on a resume stores no signature either, so the watcher's first check
# announces what changed while the run was down.
#
# Without issues.tsv (a watcher started without --seed), the first full read
# seeds it silently. When a gh call fails it says so on stderr and exits 1.
set -uo pipefail

mode=""
case "${1:-}" in
  --seed | --full)
    mode="${1#--}"
    shift
    ;;
esac
state="${1:?usage: issues.sh [--seed | --full] <state-dir> <owner/repo> <milestone>}"
repo="${2:?missing repo}"
milestone="${3:-}"

ISSUES_EVERY_SEC="${ISSUES_EVERY_SEC:-300}"
MAX_MISSES="${MAX_MISSES:-3}"

here="$(cd "$(dirname "$0")" && pwd)"
seen="$state/issues.tsv"
sigfile="$state/issues.sig"
sessions="$state/sessions.tsv"
handled="$state/handled.txt"
now="$(date +%s)"
mkdir -p "$state"

last_check=0 old_sig="" misses=0
[ -f "$sigfile" ] && read -r last_check old_sig misses _ <"$sigfile"
case "${last_check:-}" in '' | *[!0-9]*) last_check=0 ;; esac
case "${misses:-}" in '' | *[!0-9]*) misses=0 ;; esac
[ "$old_sig" = "-" ] && old_sig=""
if [ -z "$mode" ] && [ $((now - last_check)) -lt "$ISSUES_EVERY_SEC" ]; then
  exit 0
fi
# save_sig <signature> <misses>: when this check ran and what it saw. Written
# before the gh calls too, so a failing GitHub is retried on the same cadence.
save_sig() {
  printf '%s\t%s\t%s\n' "$now" "${1:--}" "$2" >"$sigfile"
}
save_sig "$old_sig" "$misses"

# The cheap check: "<number>\t<labels>" per open issue in scope, sorted.
list_args=(-R "$repo" --state open --limit 2000 --json "number,labels")
[ -n "$milestone" ] && list_args+=(--milestone "$milestone")
if ! cheap="$(gh issue list "${list_args[@]}" \
  --jq '.[] | "\(.number)\t\([.labels[].name] | sort | join(","))"')"; then
  echo "issues.sh: gh issue list failed for $repo${milestone:+ milestone \"$milestone\"}" >&2
  exit 1
fi
cheap="$(printf '%s\n' "$cheap" | grep . | sort)"
sig="$(printf '%s' "$cheap" | cksum | tr -d ' ')"

if [ -z "$mode" ] && [ "$sig" = "$old_sig" ]; then
  save_sig "$sig" 0
  exit 0
fi

if ! backlog="$("$here/backlog.sh" "$repo" "$milestone")"; then
  echo "issues.sh: backlog.sh failed for $repo${milestone:+ milestone \"$milestone\"}" >&2
  exit 1
fi
[ "$mode" = "seed" ] && printf '%s\n' "$backlog" | grep .

# backlog.sh columns: number, status, detail, title, labels.
full="$(printf '%s\n' "$backlog" | awk -F'\t' 'NF {print $1 "\t" $5}' | sort)"
consistent=1 save_as="$sig"
if [ "$full" != "$cheap" ]; then
  misses=$((misses + 1))
  if [ "$misses" -lt "$MAX_MISSES" ]; then
    consistent=0
    # Keep the old signature, so the next due check reads both again.
    save_as="$old_sig"
  else
    # A gap that never closes (the search API stops at 1000 results) must
    # not stop the watch for good: after MAX_MISSES reads in a row, trust
    # the backlog. Saving no signature keeps every due check reading it
    # until the two agree, so what the search adds later is still seen.
    save_as=""
  fi
else
  misses=0
fi

# Not consistent yet: no events, and the watcher doesn't trust this read.
# Only --seed goes on, because it shows the queue.
if [ "$consistent" -eq 0 ] && [ "$mode" != "seed" ]; then
  save_sig "$save_as" "$misses"
  exit 2
fi
if [ -n "$mode" ]; then
  tmp="$(mktemp "$state/backlog.XXXXXX")"
  printf '%s\n' "$backlog" | grep . >"$tmp"
  mv "$tmp" "$state/backlog.tsv"
fi

if [ ! -e "$seen" ]; then
  # First read of this run: everything in the backlog was already there.
  tmp="$(mktemp "$state/issues.XXXXXX")"
  printf '%s\n' "$backlog" | awk -F'\t' -v now="$now" \
    'NF {print $1 "\t" $2 "\t" $3 "\t" $5 "\t" now "\tseed"}' >"$tmp"
  mv "$tmp" "$seen"
  # A lagging --seed read: no signature, so the next check reads it again.
  [ "$consistent" -eq 1 ] || save_as=""
  save_sig "$save_as" "$misses"
  exit 0
fi
if [ "$mode" = "seed" ]; then
  # A resume keeps what the run already knew. No signature, so the
  # watcher's first check compares it with the backlog and announces
  # what changed while the run was down.
  save_sig "" "$misses"
  exit 0
fi

tmp="$(mktemp "$state/issues.XXXXXX")"
events="$(
  awk -F'\t' -v OFS='\t' -v now="$now" -v out="$tmp" '
    FILENAME == ARGV[1] { if ($1 != "") taken[$1] = "-"; next }
    FILENAME == ARGV[2] {
      # sessions.tsv: issue, session, reported state, since.
      if ($1 != "") { taken[$1] = ($3 == "finished" || $3 == "ended") ? "-" : $2 }
      next
    }
    # prs.tsv: its PR is in the merge pipeline, so a merge closing the
    # issue (a merge queue, say) is no news.
    FILENAME == ARGV[3] { if ($1 != "") taken[$1] = "-"; next }
    FILENAME == ARGV[4] {
      if ($1 == "") next
      order[++n] = $1
      status[$1] = $2; detail[$1] = $3; labels[$1] = $4; first[$1] = $5; origin[$1] = $6
      next
    }
    NF {
      # backlog.sh: number, status, detail, title, labels.
      cur[$1] = 1
      if (!($1 in status)) {
        order[++n] = $1
        first[$1] = now; origin[$1] = "new"
        if (!($1 in taken)) print "new", $1, $2, $3
      } else if (status[$1] == "gone") {
        # Back in scope (reopened, or moved back): announced again, but it
        # keeps its origin, so a seed issue does not count as added.
        if (!($1 in taken)) print "new", $1, $2, $3
      } else if (status[$1] != $2 && !($1 in taken)) {
        print "changed", $1, $2, $3
      }
      status[$1] = $2; detail[$1] = $3; labels[$1] = $5
    }
    END {
      for (i = 1; i <= n; i++) {
        k = order[i]
        if (!(k in cur) && status[k] != "gone") {
          if (!(k in taken)) print "gone", k
          else if (taken[k] != "-") print "gone", k, taken[k]
          status[k] = "gone"; detail[k] = "-"
        }
        print k, status[k], detail[k], labels[k], first[k], origin[k] > out
      }
    }' <(cat "$handled" 2>/dev/null) <(cat "$sessions" 2>/dev/null) <(cat "$state/prs.tsv" 2>/dev/null) "$seen" - <<<"$backlog"
)" || {
  rm -f "$tmp"
  exit 1
}
mv "$tmp" "$seen"
save_sig "$save_as" "$misses"
[ -n "$events" ] && printf '%s\n' "$events" | sed 's/\t/ /g'
exit 0
