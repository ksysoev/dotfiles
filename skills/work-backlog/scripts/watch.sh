#!/usr/bin/env bash
# watch.sh <state-dir> <owner/repo> <milestone-or-""> <parallel> [update-every-min]
#
# Waits until something needs the orchestrator, prints one line per event and
# exits. Run it in the background; it is silent while nothing changes.
#
#   finished <issue> <session> <first line of result.md>
#   needs-input <issue> <session> <kind>
#                                      the session is waiting for input; kind is
#                                      permission (it asks for a permission),
#                                      question (it asked in plain text and ended
#                                      its turn) or dialog (it used the question
#                                      dialog); the rules are in lib/agent.sh
#   still-blocked <issue> <session>    still blocked ANSWER_WAIT_MIN minutes
#                                      (default 10) after an answer was recorded
#                                      in answers.tsv for this block
#   ended <issue> <session> <state>    the session failed or was stopped, no result
#   stalled <issue> <session>          idle for STALL_MIN minutes without a result
#   done-no-result <issue> <session> <pr>
#                                      idle (done) without a result while an
#                                      open PR closes the issue; at once, once
#                                      per idle spell, and that spell then gets
#                                      no stalled
#   ready <issue> [<issue>...]         issues that can start, when a slot is free
#                                      (checked every READY_EVERY_SEC, default 300)
#   new <issue> <status> <detail>      an issue appeared in scope
#   changed <issue> <status> <detail>  an issue's backlog status changed
#   gone <issue> [<session>]           an issue was closed or left the milestone;
#                                      the session when its worker is still active
#                                      (new, changed and gone come from issues.sh,
#                                      every ISSUES_EVERY_SEC, default 300, even
#                                      when every slot is busy; see its header)
#   gate <issue> <session> <pr> <verdict>
#                                      a PR that merge.sh left waiting or held
#                                      (prs.tsv) has a new gate.sh verdict;
#                                      checked every GATE_EVERY_SEC (default 60)
#   agents-unreadable <minutes> <error>
#                                      `claude agents` has failed on every poll
#                                      for AGENTS_FAIL_MIN minutes (default 5);
#                                      error is the last line of its stderr
#   idle-exit                          the --idle-exit timer (<state-dir>/idle.until,
#                                      set by idle.sh) ran out, with no other event
#   tick                               update-every minutes (default 10) passed with no other event
#
# A new block prints needs-input again: when the kind changes, or when the
# transcript has an assistant entry from after the answer (the worker took
# the answer and stopped again) or, with no answer, from after the block
# started (a prompt approved in `claude attach`, then another one).
# Blocked with no waitingFor and no question is a turn that ended normally:
# it counts as idle, like done.
#
# When `claude agents` fails, the workers' states are unknown for that poll:
# they get no event (no ended) and their sessions.tsv rows stay as they are;
# the next poll tries again. A failure streak is kept in
# <state-dir>/agents-unreadable ("<began-epoch> <reported 0|1>") so it outlives
# each watcher: agents-unreadable is printed once per streak, and the first
# poll whose list can be read clears it, with or without a worker to read (no
# event for the recovery). Only polls that read a worker's agent count towards
# the streak: with no worker to read (none active, or every one has a result),
# a failing call changes nothing. error is "output is not a JSON array" when
# the call exited 0, else its stderr's last line, or "exit <code>" if empty.
# AGENTS_FAIL_SEC (default AGENTS_FAIL_MIN * 60) sets the threshold in seconds.
#
# A session's result is result.md in its notes directory, which
# implement-issue writes as its very last step: the first of
# <jobs>/<session>/tmp/implement-issue/<issue>/, <jobs>/<session>/tmp/notes/
# and <git-common-dir>/implement-issue/<issue>/ that has files (notes_dir in
# lib/notes.sh; <jobs> is ${CLAUDE_CONFIG_DIR:-~/.claude}/jobs), .git only
# once the job dir is gone, so an earlier attempt's result.md there is never
# taken for a relaunched worker's.
# A session can look idle while it waits on a background job (CI), so idle
# alone is not "finished".
#
# done-no-result: the PR is the newest open PR whose closing issues include
# the issue (as status.sh finds it), from one `gh pr list` per poll, made only
# when a done worker with no result is due for a lookup. A worker is due at
# most every PR_EVERY_SEC (default 60): its last lookup is kept in
# <state-dir>/pr-lookups.tsv ("<session>\t<epoch>"), failed ones included, so
# it outlives each watcher. When gh fails, that poll has no event and the row
# is left as it is (stalled comes as usual). A worker that gets busy again
# and goes idle again starts a new spell, which can print it again.
#
# The gate verdict counts as new when its first word changes (its first two
# for pending: pending ci, review, mergeable or blocked). A row recorded as
# merge-failed or unknown whose gate now passes is retried on a timer, not on
# every poll: once its prs.tsv update is RETRY_SEC (default 600) old. A row
# recorded as queued (in a merge queue or auto-merge) is never retried: it
# gets an event only when the gate says something other than pass or
# pending (merged, conflict, red, ...).
# unknown verdicts from gate.sh are ignored.
#
# A finished worker whose result.md is gone was sent back by merge.sh to fix
# its PR: it counts as working again and prints finished for its new result.
# If it wrote the new result.md between two polls, the row is still finished:
# then a prs.tsv state of fixing with a result.md newer than (or as new as)
# that row's update prints finished again, once per result.md.
#
# Reported states are written back to sessions.tsv so an event is printed once.
# A reported block keeps its kind (needs-input:<kind>, still-blocked:<kind>).
# Its last column is when the session went idle (done) or blocked, for a
# finished one the mtime of the result.md it reported, else "-".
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
GATE_EVERY_SEC="${GATE_EVERY_SEC:-60}"
PR_EVERY_SEC="${PR_EVERY_SEC:-60}"
RETRY_SEC="${RETRY_SEC:-600}"
STALL_MIN="${STALL_MIN:-20}"
ANSWER_WAIT_MIN="${ANSWER_WAIT_MIN:-10}"
AGENTS_FAIL_MIN="${AGENTS_FAIL_MIN:-5}"
AGENTS_FAIL_SEC="${AGENTS_FAIL_SEC:-$((AGENTS_FAIL_MIN * 60))}"
TICK_SEC="${TICK_SEC:-$((update_every * 60))}"

here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib/agent.sh
. "$here/lib/agent.sh"
# shellcheck source=SCRIPTDIR/lib/notes.sh
. "$here/lib/notes.sh"
sessions="$state/sessions.tsv"
handled="$state/handled.txt"
answers="$state/answers.tsv"
prs="$state/prs.tsv"
lookups="$state/pr-lookups.tsv"
streak="$state/agents-unreadable"
touch "$sessions" "$handled"
agents_err="$(mktemp)"
trap 'rm -f "$agents_err"' EXIT

# mtime <file>: modification time in epoch seconds (BSD stat, then GNU stat).
mtime() {
  local t
  t="$(stat -f %m "$1" 2>/dev/null)"
  case "$t" in '' | *[!0-9]*) t="$(stat -c %Y "$1" 2>/dev/null)" ;; esac
  echo "$t"
}

# fixed_since <issue>: the prs.tsv update epoch when merge.sh sent the issue's
# PR back to fix (state fixing), else nothing.
fixed_since() {
  awk -F'\t' -v n="$1" '$1 == n && $4 == "fixing" {print $7; exit}' "$prs" 2>/dev/null
}

# agents_error <exit-code>: why the `claude agents` call failed. Exit 0: its
# output; else the last non-empty line of its stderr (at most 200 characters).
agents_error() {
  local line
  if [ "$1" -eq 0 ]; then
    echo "output is not a JSON array"
    return
  fi
  line="$(grep -v '^[[:space:]]*$' "$agents_err" | tail -n 1 | cut -c 1-200)"
  echo "${line:-exit $1}"
}

# lookup_due <session>: whether the worker's PR may be looked up now, i.e.
# its last lookup in pr-lookups.tsv is PR_EVERY_SEC old or more. If so,
# records this one.
lookup_due() {
  local last
  last="$(awk -F'\t' -v id="$1" '$1 == id {print $2; exit}' "$lookups" 2>/dev/null)"
  case "$last" in '' | *[!0-9]*) last=0 ;; esac
  [ $((now - last)) -ge "$PR_EVERY_SEC" ] || return 1
  {
    awk -F'\t' -v id="$1" '$1 != id' "$lookups" 2>/dev/null
    printf '%s\t%s\n' "$1" "$now"
  } >"$lookups.tmp" && mv "$lookups.tmp" "$lookups"
}

# load_open_prs: lists the open PRs into open_prs, once per poll (empty when
# gh fails). Not run in a command substitution, so the list is kept.
load_open_prs() {
  [ "$open_prs_loaded" -eq 1 ] && return
  open_prs_loaded=1
  open_prs="$(gh pr list -R "$repo" --state open --limit 200 \
    --json number,closingIssuesReferences 2>/dev/null)"
  jq -e 'type == "array"' <<<"$open_prs" >/dev/null 2>&1 || open_prs=""
}

# open_pr <issue>: the number of the newest open PR that closes the issue, or
# nothing. Status 1 when the list could not be read.
open_pr() {
  [ -n "$open_prs" ] || return 1
  jq -r --argjson n "$1" '
    [.[] | select(any(.closingIssuesReferences[]?; .number == $n))]
    | max_by(.number) | .number // empty' <<<"$open_prs"
}

# gate_class <verdict>: the part of a verdict that makes it a change.
gate_class() {
  local first second
  read -r first second _ <<<"$1"
  case "$first" in
    pending) echo "pending $second" ;;
    *) echo "$first" ;;
  esac
}

last_ready_check=0
last_gate_check=0
started="$(date +%s)"

while true; do
  agents="$(claude agents --json --all 2>"$agents_err")"
  agents_rc=$?
  now="$(date +%s)"
  events=()
  tmp="$(mktemp)"
  active=0
  agents_read=0
  agents_failed=0
  open_prs_loaded=0
  open_prs=""
  jq -e 'type == "array"' <<<"$agents" >/dev/null 2>&1 && agents_read=1

  while IFS=$'\t' read -r issue id reported since; do
    [ -z "${issue:-}" ] && continue
    result="$(notes_dir "$issue" "$id")/result.md"
    new="$reported"

    # Sent back to fix its PR: result.md was renamed, it is working again.
    if [ "$reported" = "finished" ] && [ ! -s "$result" ]; then
      reported="working" since="-" new="working"
    fi
    # Sent back and already finished again between two polls.
    if [ "$reported" = "finished" ]; then
      sent="$(fixed_since "$issue")"
      written="$(mtime "$result")"
      if [ -n "$sent" ] && [ -n "$written" ] && [ "$written" -ge "$sent" ] && [ "$written" != "$since" ]; then
        reported="working"
      fi
    fi

    if [ -s "$result" ]; then
      if [ "$reported" != "finished" ]; then
        events+=("finished $issue $id $(head -n1 "$result")")
        new="finished" since="$(mtime "$result")"
      fi
    # Read the agent (and its transcript) only without a result. Status 2: the
    # agent list could not be read, the state is unknown: change nothing but
    # the failure streak.
    elif row="$(agent_status "$agents" "$id")"; rc=$?
      [ "$rc" -eq 2 ] && agents_failed=1
      [ "$rc" -ne 2 ]; then
      IFS=$'\t' read -r cur kind sid at <<<"$row"
      [ "$rc" -eq 1 ] && cur="gone" kind="none" sid="-" at="-"
      [ "$sid" = "-" ] && sid=""
      [ "$at" = "-" ] && at=""
      case "$kind" in
        permission | dialog | question) cur="blocked" ;;
        *) [ "$cur" = "blocked" ] && cur="done" ;;
      esac
      case "$cur" in
        blocked)
          case "$reported" in
            needs-input* | still-blocked*)
              [ "$since" = "-" ] && since="$now"
              old="${reported#*:}"
              [ "$old" = "$reported" ] && old="$kind"
              answered="$(awk -F'\t' -v id="$id" -v s="$since" \
                '$2 == id && $3 >= s && $3 > m {m = $3} END {print m}' "$answers" 2>/dev/null)"
              fresh=0
              [ "$kind" != "$old" ] && fresh=1
              # Stamps are whole seconds, and the answer is recorded before it is sent.
              if [ -n "$at" ]; then
                if [ -n "$answered" ]; then
                  [ "$at" -ge "$answered" ] && fresh=1
                else
                  [ "$at" -gt "$since" ] && fresh=1
                fi
              fi
              if [ "$fresh" -eq 1 ]; then
                events+=("needs-input $issue $id $kind")
                new="needs-input:$kind" since="$now"
              elif [ "${reported%%:*}" = "still-blocked" ]; then
                new="still-blocked:$kind"
              elif [ -n "$answered" ] && [ $((now - answered)) -ge $((ANSWER_WAIT_MIN * 60)) ]; then
                events+=("still-blocked $issue $id")
                new="still-blocked:$kind"
              else
                new="needs-input:$kind"
              fi
              ;;
            *)
              events+=("needs-input $issue $id $kind")
              new="needs-input:$kind" since="$now"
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
            needs-input* | still-blocked*) new="working" since="$now" ;;
          esac
          [ "$since" = "-" ] && since="$now"
          # Done with an open PR but no result: at once, once per idle spell.
          case "$new" in
            stalled | done-no-result) ;;
            *)
              if lookup_due "$id"; then
                load_open_prs
                pr="$(open_pr "$issue")"
                if [ -n "$pr" ]; then
                  events+=("done-no-result $issue $id $pr")
                  new="done-no-result"
                fi
              fi
              ;;
          esac
          case "$new" in
            stalled | done-no-result) ;;
            *)
              if [ $((now - since)) -ge $((STALL_MIN * 60)) ]; then
                events+=("stalled $issue $id")
                new="stalled"
              fi
              ;;
          esac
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

  # A lasting failure of `claude agents`: once per streak, see the header.
  if [ "$agents_read" -eq 1 ]; then
    rm -f "$streak"
  elif [ "$agents_failed" -eq 1 ]; then
    began="" fired=""
    [ -f "$streak" ] && read -r began fired _ <"$streak"
    case "$began" in '' | *[!0-9]*) began="$now" fired=0 ;; esac
    if [ "$fired" != 1 ] && [ $((now - began)) -ge "$AGENTS_FAIL_SEC" ]; then
      events+=("agents-unreadable $(((now - began) / 60)) $(agents_error "$agents_rc")")
      fired=1
    fi
    echo "$began $fired" >"$streak"
  fi

  # New, changed and gone issues. The ready check reads the backlog through
  # issues.sh too (--full), so it is queried once.
  free=$((parallel - active))
  due_ready=0
  if [ "$free" -gt 0 ] && [ $((now - last_ready_check)) -ge "$READY_EVERY_SEC" ]; then
    due_ready=1
    last_ready_check="$now"
    changes="$("$here/issues.sh" --full "$state" "$repo" "$milestone" 2>/dev/null)"
  else
    changes="$("$here/issues.sh" "$state" "$repo" "$milestone" 2>/dev/null)"
  fi
  issues_ok=$?
  while IFS= read -r line; do
    [ -n "$line" ] && events+=("$line")
  done <<<"$changes"

  if [ "$due_ready" -eq 1 ] && [ "$issues_ok" -eq 0 ]; then
    taken="$(
      cut -f1 "$sessions"
      cat "$handled"
    )"
    ready="$(awk -F'\t' '$2 == "ready" {print $1}' "$state/backlog.tsv" 2>/dev/null |
      grep -vxF -f <(printf '%s\n' "$taken" | grep . || echo __none__) |
      head -n "$free" | tr '\n' ' ')"
    [ -n "${ready// /}" ] && events+=("ready ${ready% }")
  fi

  if [ -s "$prs" ] && [ $((now - last_gate_check)) -ge "$GATE_EVERY_SEC" ]; then
    last_gate_check="$now"
    while IFS=$'\t' read -r issue id pr pstate _ recorded updated; do
      case "${pstate:-}" in waiting | held) ;; *) continue ;; esac
      verdict="$("$here/gate.sh" "$repo" "$pr" 2>/dev/null)"
      case "$verdict" in '' | unknown*) continue ;; esac
      new_class="$(gate_class "$verdict")"
      old_class="$(gate_class "$recorded")"
      case "$old_class" in
        queued)
          case "$new_class" in pass | pending*) continue ;; esac
          ;;
        merge-failed | unknown)
          if [ "$new_class" = "pass" ]; then
            case "${updated:-}" in '' | *[!0-9]*) updated=0 ;; esac
            [ $((now - updated)) -ge "$RETRY_SEC" ] || continue
          fi
          ;;
      esac
      if [ "$new_class" != "$old_class" ]; then
        events+=("gate $issue $id $pr $verdict")
      fi
    done <"$prs"
  fi

  if [ "${#events[@]}" -gt 0 ]; then
    printf '%s\n' "${events[@]}"
    exit 0
  fi
  if "$here/idle.sh" "$state" left 2>/dev/null | grep -qx 0; then
    echo "idle-exit"
    exit 0
  fi
  if [ $((now - started)) -ge "$TICK_SEC" ]; then
    echo "tick"
    exit 0
  fi
  sleep "$POLL_SEC"
done
