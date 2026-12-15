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
#                                      issues whose only blocker was <issue>
#                                      (? when backlog.sh fails).
#                                      "(issue still open)" is added when the
#                                      issue isn't closed MERGE_CLOSE_WAIT_SEC
#                                      (60 s) later. When someone else merged
#                                      it, <method> is - and unblocks is ?
#                                      (its branch is deleted when it merged
#                                      from our queued request).
#   merge-failed <issue> <pr> <error>  gh pr merge failed; still waiting
#   waiting <issue> <pr> queued        gh pr merge succeeded but the PR is not
#                                      merged yet (merge queue or auto-merge):
#                                      branch kept, the watcher reports when
#                                      it merges. A queued PR whose gate passes
#                                      or is pending stays queued: gh pr merge
#                                      is not called again
#   waiting <issue> <pr> <verdict>     pending CI, review, mergeability or a
#                                      GitHub block
#   held <issue> <pr> draft            a draft: waits until marked ready
#   fix <issue> <pr> <kind> <k>/<max> <file>
#                                      red, conflict, behind (base branch
#                                      moved on) or changes-requested:
#                                      the details for the worker are in
#                                      <file> (merge-fix-<k>.md in the worker's
#                                      notes directory, where it reads and
#                                      writes: notes_dir in lib/notes.sh, the
#                                      first of <jobs>/<session>/tmp/
#                                      implement-issue/<issue>/, <jobs>/
#                                      <session>/tmp/notes/ and
#                                      <git-common-dir>/implement-issue/
#                                      <issue>/ (once the job dir is gone)
#                                      that has files, else the first), and
#                                      its
#                                      result.md there was renamed to
#                                      result.<k>.md so watch.sh sees it
#                                      working again.
#                                      behind uses no attempt: <k> is the
#                                      attempts so far, the files are named
#                                      merge-fix-behind-<epoch>.md and
#                                      result.behind-<epoch>.md
#   gave-up <issue> <pr> <kind> <summary>
#                                      red, conflict or changes-requested
#                                      after MAX_FIX (2) fixes
#   gave-up <issue> <pr> closed -      the PR was closed
#   unknown <issue> <pr> <reason>      a gh call failed; recorded as waiting
#                                      with verdict "unknown <reason>", so the
#                                      watcher retries it (attempts kept). Also
#                                      when prs.tsv stays locked before the
#                                      gate: then nothing is done or recorded
#
# prs.tsv, one row per issue, rewritten in place (only this script writes it):
#
#   <issue>  <session>  <pr>  <state>  <attempts>  <verdict>  <updated-epoch>
#
# state is waiting, held, fixing, merged or gave-up. Reading the issue's
# row and writing it back each hold the lock <state-dir>/prs.lock (a
# directory holding the owner's pid) briefly, never across gh calls. A run
# waits up to LOCK_WAIT_SEC (30 s) for it, takes over a lock older than
# LOCK_STALE_SEC (120 s) whose pid is gone, and removes only its own lock.
# When the write can't get the lock, the outcome line is still printed and
# a warning goes to stderr. Run it for one PR at a time. Never force-pushes,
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
LOCK_WAIT_SEC="${LOCK_WAIT_SEC:-30}"
LOCK_STALE_SEC="${LOCK_STALE_SEC:-120}"

here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib/notes.sh
. "$here/lib/notes.sh"
notes="$(notes_dir "$issue" "$id")"
prs="$state/prs.tsv"
lock="$state/prs.lock"
mkdir -p "$state"

# mtime <file>: modification time in epoch seconds (BSD stat, then GNU stat).
mtime() {
  local t
  t="$(stat -f %m "$1" 2>/dev/null)"
  case "$t" in '' | *[!0-9]*) t="$(stat -c %Y "$1" 2>/dev/null)" ;; esac
  echo "$t"
}

# lock: takes prs.lock, or returns 1 after LOCK_WAIT_SEC.
lock() {
  local waited=0 owner since
  until mkdir "$lock" 2>/dev/null; do
    owner="$(cat "$lock/pid" 2>/dev/null)"
    since="$(mtime "$lock")"
    if [ -n "$since" ] && [ $(($(date +%s) - since)) -ge "$LOCK_STALE_SEC" ] &&
      ! { [ -n "$owner" ] && kill -0 "$owner" 2>/dev/null; }; then
      rm -rf "$lock"
      continue
    fi
    [ "$waited" -ge "$LOCK_WAIT_SEC" ] && return 1
    sleep 1
    waited=$((waited + 1))
  done
  echo "$$" >"$lock/pid"
}

# unlock: removes prs.lock if this run holds it.
unlock() {
  if [ "$(cat "$lock/pid" 2>/dev/null)" = "$$" ]; then
    rm -rf "$lock"
  fi
}
trap unlock EXIT

if ! lock; then
  echo "unknown $issue $pr prs.tsv is locked by another merge.sh ($lock)"
  exit 0
fi
touch "$prs"
attempts="$(awk -F'\t' -v n="$issue" '$1 == n {print $5; exit}' "$prs")"
attempts="${attempts:-0}"
recorded="$(awk -F'\t' -v n="$issue" '$1 == n {print $6; exit}' "$prs")"
unlock

# record <state> <attempts> <verdict>: replaces the issue's row in prs.tsv,
# keeping the other rows as they are now.
record() {
  local tmp
  if ! lock; then
    echo "prs.tsv is locked: #$issue not recorded as $1 ($3)" >&2
    return 1
  fi
  tmp="$(mktemp "$state/prs.XXXXXX")"
  awk -F'\t' -v n="$issue" '$1 != n' "$prs" >"$tmp"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$issue" "$id" "$pr" "$1" "$2" "$3" "$(date +%s)" >>"$tmp"
  mv "$tmp" "$prs"
  unlock
}

# unblocked: "#a,#b" for the blocked issues whose only blocker is <issue>,
# "-" for none, "?" when backlog.sh fails.
unblocked() {
  local backlog list
  if ! backlog="$("$here/backlog.sh" "$repo" "$milestone" 2>/dev/null)"; then
    echo "?"
    return
  fi
  list="$(awk -F'\t' -v b="#$issue" '$2 == "blocked" && $3 == b {printf "%s#%s", (n++ ? "," : ""), $1}' <<<"$backlog")"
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
        view="$(gh pr view "$pr" -R "$repo" --json reviews,commits,headRefOid 2>/dev/null)"
        # Only a reviewer whose latest review (more than a comment) requests changes.
        jq -r '[.reviews[]? | select(.state != "COMMENTED" and .state != "PENDING")]
          | group_by(.author.login // "?") | map(max_by(.submittedAt)) | .[]
          | select(.state == "CHANGES_REQUESTED")
          | "- \(.author.login // "?") (\(.submittedAt)): \(.body | .[0:2000])"' <<<"$view" 2>/dev/null
        head_date="$(jq -r '. as $p | ([.commits[]? | select(.oid == $p.headRefOid)] + [.commits[-1]?])[0].committedDate // ""' \
          <<<"$view" 2>/dev/null)"
        echo
        echo "## Inline review comments (since the head commit, else the newest 20)"
        echo
        # --paginate prints one array per page. ISO dates in UTC compare as text.
        gh api --paginate "repos/$repo/pulls/$pr/comments?per_page=100" 2>/dev/null |
          jq -rs --arg since "$head_date" 'add // [] | sort_by(.created_at)
            | [.[] | select(.created_at > $since)] as $new
            | (if ($new | length) > 0 then $new else . end) | .[-20:][]
            | "- \(.path):\(.line // .original_line // "?"): \(.body | .[0:1000])"' 2>/dev/null
        ;;
    esac
    echo
    echo "Fix it, push (no force-push), wait for CI, then write result.md again as your last step."
  } >"$file"
}

verdict="$("$here/gate.sh" "$repo" "$pr")"
kind="${verdict%% *}"

# Already in a merge queue (or auto-merge): don't ask to merge again.
if [ "$recorded" = "queued" ] && { [ "$kind" = "pass" ] || [ "$kind" = "pending" ]; }; then
  record waiting "$attempts" queued
  echo "waiting $issue $pr queued"
  exit 0
fi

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
    # A merge queue or auto-merge accepts the request without merging yet.
    now_state="$(gh pr view "$pr" -R "$repo" --json state -q .state 2>/dev/null)"
    if [ "$now_state" != "MERGED" ]; then
      record waiting "$attempts" queued
      echo "waiting $issue $pr queued"
      exit 0
    fi
    # A repo that deletes merged branches itself answers 422 or 404: fine.
    gh api -X DELETE "repos/$repo/git/refs/heads/$branch" >/dev/null 2>&1
    record merged "$attempts" "merged $method"
    echo "merged $issue $pr $method unblocks $unblocks$(wait_closed)"
    ;;
  merged)
    # Merged from our queued request: the branch is still ours to delete.
    if [ "$recorded" = "queued" ]; then
      branch="$(gh pr view "$pr" -R "$repo" --json headRefName -q .headRefName 2>/dev/null)"
      [ -n "$branch" ] && gh api -X DELETE "repos/$repo/git/refs/heads/$branch" >/dev/null 2>&1
    fi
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
    echo "gave-up $issue $pr closed -"
    ;;
  behind)
    # Keeping up with the base branch is not the worker's failure: no attempt.
    stamp="$(date +%s)"
    mkdir -p "$notes"
    file="$notes/merge-fix-behind-$stamp.md"
    fix_details "$kind" "$verdict" "$file"
    [ -f "$notes/result.md" ] && mv "$notes/result.md" "$notes/result.behind-$stamp.md"
    record fixing "$attempts" "$verdict"
    echo "fix $issue $pr behind $attempts/$MAX_FIX $file"
    ;;
  red | conflict | changes-requested)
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
