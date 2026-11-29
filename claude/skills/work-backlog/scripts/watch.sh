#!/usr/bin/env bash
# watch.sh <state-dir> <owner/repo> <milestone-or-""> <parallel> [update-every-min]
#
# Waits until something needs the orchestrator, prints one line per event and
# exits. Run it in the background; it is silent while nothing changes.
#
#   finished <issue> <session> <first line of result.md>
#   needs-input <issue> <session> <kind>
#                                      the session is waiting for input; kind is
#                                      permission (a permission prompt), question
#                                      (it asked in plain text and ended its turn)
#                                      or dialog (it used the question dialog)
#   still-blocked <issue> <session>    still blocked ANSWER_WAIT_MIN minutes
#                                      (default 10) after an answer was recorded
#                                      in answers.tsv for this block
#   ended <issue> <session> <state>    the session failed or was stopped, no result
#   stalled <issue> <session>          idle for STALL_MIN minutes without a result
#   ready <issue> [<issue>...]         issues that can start, when a slot is free
#   tick                               update-every minutes (default 10) passed with no other event
#
# A session's result is <git-common-dir>/implement-issue/<issue>/result.md,
# which implement-issue writes as its very last step. A session can look idle
# while it waits on a background job (CI), so idle alone is not "finished".
#
# Reported states are written back to sessions.tsv so an event is printed once.
# Its last column is when the session went idle (done) or blocked, else "-".
set -uo pipefail

state="${1:?usage: watch.sh <state-dir> <owner/repo> <milestone> <parallel> [update-every-min]}"
repo="${2:?missing repo}"
milestone="${3:-}"
parallel="${4:-1}"
update_every="${5:-10}"

case "$update_every" in
  '' | *[!0-9]* | ????*) ok=0 ;;
  *)
    update_every=$((10#$update_every))
    [ "$update_every" -ge 5 ] && [ "$update_every" -le 30 ] && ok=1 || ok=0
    ;;
esac
if [ "$ok" -ne 1 ]; then
  echo "update-every must be a whole number of minutes from 5 to 30 (got: $update_every)" >&2
  exit 2
fi

POLL_SEC="${POLL_SEC:-30}"
READY_EVERY_SEC="${READY_EVERY_SEC:-300}"
STALL_MIN="${STALL_MIN:-20}"
ANSWER_WAIT_MIN="${ANSWER_WAIT_MIN:-10}"
TICK_SEC="${TICK_SEC:-$((update_every * 60))}"

here="$(cd "$(dirname "$0")" && pwd)"
common="$(git rev-parse --path-format=absolute --git-common-dir)"
sessions="$state/sessions.tsv"
handled="$state/handled.txt"
answers="$state/answers.tsv"
touch "$sessions" "$handled"

last_ready_check=0
started="$(date +%s)"

while true; do
  agents="$(claude agents --json --all 2>/dev/null || echo '[]')"
  now="$(date +%s)"
  events=()
  tmp="$(mktemp)"
  active=0

  while IFS=$'\t' read -r issue id reported since; do
    [ -z "${issue:-}" ] && continue
    row="$(jq -r --arg id "$id" '[.[] | select(.id == $id)][0]
      | "\(.state // "gone")\t\(.waitingFor // "")"' <<<"$agents")"
    cur="${row%%$'\t'*}"
    waiting="${row#*$'\t'}"
    result="$common/implement-issue/$issue/result.md"
    new="$reported"

    if [ -s "$result" ]; then
      if [ "$reported" != "finished" ]; then
        events+=("finished $issue $id $(head -n1 "$result")")
        new="finished"
      fi
    else
      case "$cur" in
        blocked)
          case "$reported" in
            needs-input)
              [ "$since" = "-" ] && since="$now"
              answered="$(awk -F'\t' -v id="$id" -v s="$since" \
                '$2 == id && $3 >= s && $3 > m {m = $3} END {print m}' "$answers" 2>/dev/null)"
              if [ -n "$answered" ] && [ $((now - answered)) -ge $((ANSWER_WAIT_MIN * 60)) ]; then
                events+=("still-blocked $issue $id")
                new="still-blocked"
              fi
              ;;
            still-blocked) ;;
            *)
              case "$waiting" in
                "permission prompt") kind="permission" ;;
                "") kind="question" ;;
                *) kind="dialog" ;;
              esac
              events+=("needs-input $issue $id $kind")
              new="needs-input" since="$now"
              ;;
          esac
          ;;
        failed | stopped | gone)
          [ "$reported" != "ended" ] && events+=("ended $issue $id $cur")
          new="ended"
          ;;
        done)
          # Leaving a block for idle starts the idle clock.
          case "$reported" in
            needs-input | still-blocked) new="working" since="$now" ;;
          esac
          [ "$since" = "-" ] && since="$now"
          if [ $((now - since)) -ge $((STALL_MIN * 60)) ] && [ "$reported" != "stalled" ]; then
            events+=("stalled $issue $id")
            new="stalled"
          fi
          ;;
        *)
          new="working" since="-"
          ;;
      esac
    fi

    case "$new" in finished | ended) ;; *) active=$((active + 1)) ;; esac
    printf '%s\t%s\t%s\t%s\n' "$issue" "$id" "$new" "$since" >>"$tmp"
  done <"$sessions"
  mv "$tmp" "$sessions"

  free=$((parallel - active))
  if [ "$free" -gt 0 ] && [ $((now - last_ready_check)) -ge "$READY_EVERY_SEC" ]; then
    last_ready_check="$now"
    taken="$(
      cut -f1 "$sessions"
      cat "$handled"
    )"
    ready="$("$here/backlog.sh" "$repo" "$milestone" 2>/dev/null |
      awk -F'\t' '$2 == "ready" {print $1}' |
      grep -vxF -f <(printf '%s\n' "$taken" | grep . || echo __none__) |
      head -n "$free" | tr '\n' ' ')"
    [ -n "${ready// /}" ] && events+=("ready ${ready% }")
  fi

  if [ "${#events[@]}" -gt 0 ]; then
    printf '%s\n' "${events[@]}"
    exit 0
  fi
  if [ $((now - started)) -ge "$TICK_SEC" ]; then
    echo "tick"
    exit 0
  fi
  sleep "$POLL_SEC"
done
