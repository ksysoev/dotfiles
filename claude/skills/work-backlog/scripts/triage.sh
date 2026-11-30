#!/usr/bin/env bash
# triage.sh <state-dir> <owner/repo> <issue> accept|review <<'EOF'
# <comment>
# EOF
# triage.sh <state-dir> <owner/repo> <issue> duplicate <original> <<'EOF'
# <reason>
# DETAIL:
# <new detail for the original, optional>
# EOF
#
# Applies one triage verdict to a needs-triage issue. It is the coordinator's
# only way to edit issues, and it does only this:
#
#   accept     comments the reason on the issue and removes needs-triage, so
#              the issue routes into the normal queue
#   duplicate  comments the detail on <original> when there is one, comments
#              the reason on the issue and closes it as a duplicate of
#              <original>
#   review     comments the question on the issue, creates the needs-review
#              label if the repo has none, and swaps needs-triage for
#              needs-review
#
# Any other action is refused. So is an issue that isn't open or doesn't carry
# needs-triage, and for duplicate an <original> that is the issue itself or
# isn't open. The comment text comes from stdin, so it never passes through
# the shell. For duplicate, the lines after the first line that is exactly
# "DETAIL:" are the detail for <original>; nothing (or just "-") after it
# means no detail.
#
# On success it appends one row to <state-dir>/triage.tsv,
#
#   <issue>  <epoch>  <accept|duplicate|review>  <original or ->  <summary>
#
# (summary: the reason or question on one line, cut to 200 characters), and
# prints one line:
#
#   accepted <issue>
#   duplicate <issue> <original>
#   review <issue>
#
# Exit codes: 2 for a refused or malformed call (nothing changed), 1 when a gh
# call fails (the message says which step; the steps before it are done).
set -uo pipefail

usage='usage: triage.sh <state-dir> <owner/repo> <issue> accept|review|duplicate <original>'
state="${1:?$usage}"
repo="${2:?$usage}"
issue="${3:?$usage}"
action="${4:?$usage}"
original="-"

refuse() {
  echo "triage.sh: refused: $*" >&2
  exit 2
}

fail() {
  echo "triage.sh: #$issue: $* failed" >&2
  exit 1
}

case "$issue" in
  '' | *[!0-9]*) refuse "issue must be a number (got: $issue)" ;;
esac
case "$action" in
  accept | review)
    [ "$#" -eq 4 ] || refuse "$action takes no other argument"
    ;;
  duplicate)
    [ "$#" -eq 5 ] || refuse "duplicate takes the original issue number"
    original="$5"
    case "$original" in
      '' | *[!0-9]*) refuse "original must be a number (got: $original)" ;;
    esac
    [ "$original" != "$issue" ] || refuse "#$issue can't be a duplicate of itself"
    ;;
  *) refuse "unknown action: $action (only accept, duplicate and review)" ;;
esac

input="$(cat)"
text="$(printf '%s\n' "$input" | awk '$0 == "DETAIL:" { exit } { print }')"
detail=""
if [ "$action" = "duplicate" ]; then
  detail="$(printf '%s\n' "$input" | awk 'found { print } $0 == "DETAIL:" { found = 1 }')"
fi
trimmed() { printf '%s' "$1" | tr -d ' \t\r\n'; }
# A detail of just "-" means none, as the triage subagent reports it.
[ "$(trimmed "$detail")" != "-" ] || detail=""
[ -n "$(trimmed "$text")" ] || refuse "missing the comment text on stdin"

# The issue must be open and still waiting for triage.
info="$(gh issue view "$issue" -R "$repo" --json state,labels \
  --jq '[.state, ([.labels[].name] | map(ascii_downcase) | index("needs-triage") != null)] | @tsv')" ||
  fail "reading the issue"
[ "$(cut -f1 <<<"$info")" = "OPEN" ] || refuse "#$issue is not open"
[ "$(cut -f2 <<<"$info")" = "true" ] || refuse "#$issue is not labeled needs-triage"

if [ "$action" = "duplicate" ]; then
  orig_state="$(gh issue view "$original" -R "$repo" --json state --jq .state)" ||
    fail "reading #$original"
  [ "$orig_state" = "OPEN" ] || refuse "#$original is not open"
fi

comment() { # comment <issue> <body>
  printf '%s\n' "$2" | gh issue comment "$1" -R "$repo" --body-file - >/dev/null
}

case "$action" in
  accept)
    comment "$issue" "$(printf '**Triage: accepted.** %s' "$text")" || fail "commenting"
    gh issue edit "$issue" -R "$repo" --remove-label needs-triage >/dev/null ||
      fail "removing needs-triage"
    out="accepted $issue"
    ;;
  duplicate)
    if [ -n "$(trimmed "$detail")" ]; then
      comment "$original" "$(printf '**More detail from #%s**, closed as a duplicate of this issue:\n\n%s' "$issue" "$detail")" ||
        fail "commenting the detail on #$original"
    fi
    comment "$issue" "$(printf '**Triage: duplicate of #%s.** %s' "$original" "$text")" || fail "commenting"
    gh issue close "$issue" -R "$repo" --duplicate-of "$original" >/dev/null ||
      fail "closing as a duplicate of #$original"
    out="duplicate $issue $original"
    ;;
  review)
    comment "$issue" "$(printf '**Triage: needs review.** %s' "$text")" || fail "commenting"
    if ! gh label list -R "$repo" --limit 1000 --json name --jq '.[].name' | grep -qix needs-review; then
      # "already exists": another run created it first, which is fine.
      gh label create needs-review -R "$repo" --color d93f0b \
        --description "Waits for a person to decide" >/dev/null 2>&1 || true
    fi
    gh issue edit "$issue" -R "$repo" --remove-label needs-triage --add-label needs-review >/dev/null ||
      fail "swapping needs-triage for needs-review"
    out="review $issue"
    ;;
esac

summary="$(printf '%s' "$text" | tr '\n\t\r' '   ' | sed -e 's/^ *//' -e 's/ *$//')"
summary="$(jq -Rr '.[0:200]' <<<"$summary")"
mkdir -p "$state"
printf '%s\t%s\t%s\t%s\t%s\n' "$issue" "$(date +%s)" "$action" "$original" "$summary" >>"$state/triage.tsv"
echo "$out"
