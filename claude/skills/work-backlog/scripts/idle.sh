#!/usr/bin/env bash
# idle.sh <state-dir> check <min> | start <min> | stop | left
#
# The --idle-exit timer: how long a run whose queue drained keeps watching
# for new issues before it finishes. The deadline is <state-dir>/idle.until
# (epoch seconds), so it outlives each watcher; watch.sh prints idle-exit once
# it has passed, and status.sh shows the minutes left.
#
#   check <min>  checks an --idle-exit value: a whole number of minutes from
#                0 to 720. Prints nothing; exit 2 with the valid range if not.
#                It never reads <state-dir>, so "-" works before it is known.
#   start <min>  starts the timer for <min> minutes, a whole number from 1 to
#                720, and prints "idle started <min>". A timer that already runs
#                keeps its deadline and prints "idle running <m>" (minutes left),
#                so calling it after every batch is safe.
#   stop         clears the timer (a worker was started, or the run resumes).
#                Prints nothing.
#   left         prints the whole minutes left, rounded up (0 once it ran out),
#                or nothing with exit 1 when no timer runs.
#
# Exit 2: bad arguments, with the valid range on stderr. A value is never
# clamped.
set -uo pipefail

usage="usage: idle.sh <state-dir> check <min> | start <min> | stop | left"
state="${1:?$usage}"
action="${2:?$usage}"
file="$state/idle.until"
MAX_MIN=720

# left_min <until>: whole minutes left until <until>, rounded up, at least 0.
left_min() {
  local secs=$(($1 - $(date +%s)))
  [ "$secs" -lt 0 ] && secs=0
  echo $(((secs + 59) / 60))
}

# valid_min <value> <lowest>: the value as a number when it is a whole number
# from <lowest> to MAX_MIN; otherwise prints the valid range and exits 2.
valid_min() {
  local min="$1" ok=0
  case "$min" in
    '' | *[!0-9]* | ????*) ;;
    *)
      min=$((10#$min))
      [ "$min" -ge "$2" ] && [ "$min" -le "$MAX_MIN" ] && ok=1
      ;;
  esac
  if [ "$ok" -ne 1 ]; then
    echo "idle-exit must be a whole number of minutes from $2 to $MAX_MIN (got: $1)" >&2
    exit 2
  fi
  echo "$min"
}

# deadline: the recorded deadline, or nothing when no valid one is recorded.
deadline() {
  local until
  until="$(cat "$file" 2>/dev/null)"
  case "$until" in '' | *[!0-9]*) return ;; esac
  echo "$until"
}

case "$action" in
  check)
    valid_min "${3:-}" 0 >/dev/null || exit 2
    ;;
  start)
    # 0 means no wait: the coordinator finishes instead of starting a timer.
    min="$(valid_min "${3:-}" 1)" || exit 2
    until="$(deadline)"
    if [ -n "$until" ]; then
      echo "idle running $(left_min "$until")"
      exit 0
    fi
    mkdir -p "$state"
    echo $(($(date +%s) + min * 60)) >"$file"
    echo "idle started $min"
    ;;
  stop)
    rm -f "$file"
    ;;
  left)
    until="$(deadline)"
    [ -n "$until" ] || exit 1
    left_min "$until"
    ;;
  *)
    echo "$usage" >&2
    exit 2
    ;;
esac
