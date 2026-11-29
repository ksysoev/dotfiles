#!/usr/bin/env bash
# merge.sh <state-dir> <owner/repo> <milestone-or-""> <issue> <session> <pr>
#
# The coordinator's one action on a worker's finished PR: runs gate.sh, acts
# on its verdict, records the outcome in <state-dir>/prs.tsv and prints one
# line:
#
#   merged <issue> <pr> <method> unblocks #a,#b|-|?
#                                      gate passed: merged at the gated head
#                                      commit (squash, else merge, else rebase,
#                                      as the repo allows), remote branch
#                                      deleted; unblocks lists the blocked
#                                      issues whose only blocker was <issue>.
#                                      "(issue still open)" is added when the
#                                      issue isn't closed MERGE_CLOSE_WAIT_SEC
#                                      (60 s) later. When someone else merged
#                                      it, <method> is - and unblocks is ?.
#   merge-failed <issue> <pr> <error>  gh pr merge failed; still waiting
#   waiting <issue> <pr> <verdict>     pending CI, review, mergeability or a
#                                      GitHub block
#   held <issue> <pr> draft            a draft: waits until marked ready
#   fix <issue> <pr> <kind> <k>/<max> <file>
#                                      red, conflict, behind (base branch
#                                      moved on) or changes-requested:
#                                      the details for the worker are in
#                                      <file> (<git-common-dir>/implement-issue/
#                                      <issue>/merge-fix-<k>.md), and its
#                                      result.md was renamed to result.<k>.md
#                                      so watch.sh sees it working again
#   gave-up <issue> <pr> <kind> <summary>
#                                      still failing after MAX_FIX (2) fixes,
#                                      or the PR was closed
#   unknown <issue> <pr> <reason>      a gh call failed; recorded as waiting
#                                      with verdict "unknown <reason>", so the
#                                      watcher retries it (attempts kept)
#
# prs.tsv, one row per issue, rewritten in place (only this script writes it):
#
#   <issue>  <session>  <pr>  <state>  <attempts>  <verdict>  <updated-epoch>
#
# state is waiting, held, fixing, merged or gave-up. Never force-pushes,
# never touches local branches, never messages the worker.
set -uo pipefail

state="${1:?usage: merge.sh <state-dir> <owner/repo> <milestone> <issue> <session> <pr>}"
repo="${2:?missing repo}"
milestone="${3:-}"
issue="${4:?missing issue number}"
id="${5:?missing session id}"
pr="${6:?missing pr number}"

MAX_FIX="${MAX_FIX:-2}"
MERGE_CLOSE_WAIT_SEC="${MERGE_CLOSE_WAIT_SEC:-60}"
MERGE_CLOSE_POLL_SEC="${MERGE_CLOSE_POLL_SEC:-5}"

here="$(cd "$(dirname "$0")" && pwd)"
common="$(git rev-parse --path-format=absolute --git-common-dir)"
notes="$common/implement-issue/$issue"
prs="$state/prs.tsv"
mkdir -p "$state"
touch "$prs"

attempts="$(awk -F'\t' -v n="$issue" '$1 == n {print $5; exit}' "$prs")"
attempts="${attempts:-0}"

# record <state> <attempts> <verdict>: replaces the issue's row in prs.tsv.
record() {
  local tmp
  tmp="$(mktemp "$state/prs.XXXXXX")"
  awk -F'\t' -v n="$issue" '$1 != n' "$prs" >"$tmp"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$issue" "$id" "$pr" "$1" "$2" "$3" "$(date +%s)" >>"$tmp"
  mv "$tmp" "$prs"
}

# unblocked: "#a,#b" for the blocked issues whose only blocker is <issue>, or "-".
unblocked() {
  local list
  list="$("$here/backlog.sh" "$repo" "$milestone" 2>/dev/null |
    awk -F'\t' -v b="#$issue" '$2 == "blocked" && $3 == b {printf "%s#%s", (n++ ? "," : ""), $1}')"
  echo "${list:--}"
}

# wait_closed: "" once the issue is closed, else " (issue still open)".
wait_closed() {
  local waited=0
  while true; do
    [ "$(gh issue view "$issue" -R "$repo" --json state -q .state 2>/dev/null)" = "CLOSED" ] && return
    if [ "$waited" -ge "$MERGE_CLOSE_WAIT_SEC" ]; then
      echo " (issue still open)"
      return
    fi
    sleep "$MERGE_CLOSE_POLL_SEC"
    waited=$((waited + MERGE_CLOSE_POLL_SEC))
  done
}

# fix_details <kind> <verdict> <file>: what the worker needs to fix, as markdown.
fix_details() {
  local kind="$1" verdict="$2" file="$3" base checks jobs job
  {
    echo "# Merge gate failed for PR #$pr: $kind"
    echo
    case "$kind" in
      red)
        echo "Failed checks: ${verdict#red }"
        echo
        checks="$(gh pr checks "$pr" -R "$repo" --json name,bucket,link 2>/dev/null)"
        jq -e 'type == "array"' <<<"$checks" >/dev/null 2>&1 || checks='[]'
        jq -r '.[] | select(.bucket == "fail" or .bucket == "cancel") | "- \(.name): \(.link)"' <<<"$checks"
        jobs="$(jq -r '.[] | select(.bucket == "fail" or .bucket == "cancel") | .link // ""
          | capture("/actions/runs/[0-9]+/job/(?<j>[0-9]+)")? | .j' <<<"$checks" | head -n 3)"
        for job in $jobs; do
          echo
          echo "## Log of job $job (last 40 failed lines)"
          echo
          echo '```'
          gh run view --job "$job" -R "$repo" --log-failed 2>/dev/null | tail -n 40
          echo '```'
        done
        ;;
      conflict)
        base="${verdict#conflict }"
        echo "The branch conflicts with $base. Merge origin/$base into the branch (no force-push),"
        echo "resolve the conflicts, run the checks, and push."
        ;;
      behind)
        base="${verdict#behind }"
        echo "The branch is behind $base, which must be up to date to merge. Merge origin/$base"
        echo "into the branch (no force-push), run the checks, and push."
        ;;
      changes-requested)
        echo "## Reviews requesting changes"
        echo
        gh pr view "$pr" -R "$repo" --json reviews 2>/dev/null |
          jq -r '.reviews[]? | select(.state == "CHANGES_REQUESTED")
            | "- \(.author.login // "?") (\(.submittedAt)): \(.body | .[0:2000])"' 2>/dev/null
        echo
        echo "## Inline review comments (newest 20)"
        echo
        # --paginate prints one array per page.
        gh api --paginate "repos/$repo/pulls/$pr/comments?per_page=100" 2>/dev/null |
          jq -rs 'add // [] | sort_by(.created_at) | .[-20:][]
            | "- \(.path):\(.line // .original_line // "?"): \(.body | .[0:1000])"' 2>/dev/null
        ;;
    esac
    echo
    echo "Fix it, push (no force-push), wait for CI, then write result.md again as your last step."
  } >"$file"
}

verdict="$("$here/gate.sh" "$repo" "$pr")"
kind="${verdict%% *}"

case "$kind" in
  pass)
    sha="${verdict#pass }"
    info="$(gh pr view "$pr" -R "$repo" --json headRefName 2>/dev/null)"
    branch="$(jq -r '.headRefName // empty' <<<"$info" 2>/dev/null)"
    allowed="$(gh repo view "$repo" --json squashMergeAllowed,mergeCommitAllowed,rebaseMergeAllowed 2>/dev/null)"
    method="$(jq -r 'if .squashMergeAllowed then "squash" elif .mergeCommitAllowed then "merge"
      elif .rebaseMergeAllowed then "rebase" else empty end' <<<"$allowed" 2>/dev/null)"
    if [ -z "$branch" ] || [ -z "$method" ]; then
      reason="could not read the PR branch or the repo's merge methods"
      record waiting "$attempts" "unknown $reason"
      echo "unknown $issue $pr $reason"
      exit 0
    fi
    # Read before merging: after it, the unblocked issues are no longer blocked.
    unblocks="$(unblocked)"
    if ! out="$(gh pr merge "$pr" -R "$repo" "--$method" --match-head-commit "$sha" 2>&1)"; then
      record waiting "$attempts" merge-failed
      echo "merge-failed $issue $pr $(printf '%s\n' "$out" | grep . | tail -n1)"
      exit 0
    fi
    # A repo that deletes merged branches itself answers 422 or 404: fine.
    gh api -X DELETE "repos/$repo/git/refs/heads/$branch" >/dev/null 2>&1
    record merged "$attempts" "merged $method"
    echo "merged $issue $pr $method unblocks $unblocks$(wait_closed)"
    ;;
  merged)
    # Merged elsewhere: the backlog no longer shows what it blocked.
    record merged "$attempts" merged
    echo "merged $issue $pr - unblocks ?$(wait_closed)"
    ;;
  pending)
    record waiting "$attempts" "$verdict"
    echo "waiting $issue $pr $verdict"
    ;;
  draft)
    record held "$attempts" draft
    echo "held $issue $pr draft"
    ;;
  closed)
    record gave-up "$attempts" closed
    echo "gave-up $issue $pr closed"
    ;;
  red | conflict | behind | changes-requested)
    if [ "$attempts" -ge "$MAX_FIX" ]; then
      record gave-up "$attempts" "$verdict"
      summary="${verdict#"$kind"}"
      summary="${summary# }"
      echo "gave-up $issue $pr $kind ${summary:--}"
      exit 0
    fi
    k=$((attempts + 1))
    mkdir -p "$notes"
    file="$notes/merge-fix-$k.md"
    fix_details "$kind" "$verdict" "$file"
    [ -f "$notes/result.md" ] && mv "$notes/result.md" "$notes/result.$k.md"
    record fixing "$k" "$verdict"
    echo "fix $issue $pr $kind $k/$MAX_FIX $file"
    ;;
  *)
    reason="${verdict#unknown }"
    reason="${reason:-gate.sh printed nothing}"
    record waiting "$attempts" "unknown $reason"
    echo "unknown $issue $pr $reason"
    ;;
esac
