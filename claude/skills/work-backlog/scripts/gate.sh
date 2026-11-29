#!/usr/bin/env bash
# gate.sh <owner/repo> <pr>
#
# The merge gate of one PR. Read-only. Prints exactly one line, the verdict:
#
#   merged | closed                    the PR is no longer open
#   draft                              a draft: not merged, not sent back
#   conflict <base>                    it conflicts with its base branch
#   changes-requested                  changes are requested (reviewDecision,
#                                      or without one (no review rules) a
#                                      reviewer whose latest non-comment review
#                                      requests changes), and the newest of the
#                                      reviewers' latest reviews that request
#                                      changes is newer than (or as new as) the
#                                      head commit
#   red <check>,<check>                a counted check failed
#   pending ci <check>,<check>         a counted check has not finished, or
#   pending ci none-yet                the PR has no checks yet while its base
#                                      branch's head commit has some (CI hasn't
#                                      started; for at most NONE_YET_MAX_SEC,
#                                      900 s, after it is treated as a repo
#                                      with no PR CI), or neither has any and
#                                      the head commit (or the PR's last update,
#                                      whichever is later: a push) is younger
#                                      than NO_CHECKS_GRACE_SEC (120 s)
#   behind <base>                      the base branch requires it to be up to
#                                      date (mergeStateStatus BEHIND)
#   pending review                     a review is required, or changes were
#                                      requested before the head commit:
#                                      waiting for a (re-)review
#   pending mergeable                  GitHub is still computing mergeability
#   pending blocked                    GitHub blocks the merge for a reason not
#                                      above (mergeStateStatus BLOCKED)
#   pass <head-sha>                    ready to merge at that commit
#   unknown <reason>                   a gh call failed (also `gh pr checks
#                                      --required` failing for any reason other
#                                      than "no (required) checks reported")
#
# The first verdict that applies wins, in that order. Counted checks are the
# ones GitHub marks required for the base branch; when none are marked
# required, all checks on the PR count. A failing gh call prints unknown, it
# never stops the script.
set -uo pipefail

repo="${1:?usage: gate.sh <owner/repo> <pr>}"
pr="${2:?missing pr number}"

NO_CHECKS_GRACE_SEC="${NO_CHECKS_GRACE_SEC:-120}"
NONE_YET_MAX_SEC="${NONE_YET_MAX_SEC:-900}"

err="$(mktemp)"
view="$(gh pr view "$pr" -R "$repo" --json number,state,isDraft,mergeable,mergeStateStatus,reviewDecision,headRefOid,headRefName,baseRefName,statusCheckRollup,reviews,commits,updatedAt 2>"$err")"
if ! jq -e 'type == "object"' <<<"$view" >/dev/null 2>&1; then
  # gh may print hints on stderr: the error is its last line.
  echo "unknown gh pr view failed: $(grep . "$err" | tail -n1)"
  rm -f "$err"
  exit 0
fi

# Prints a JSON array (exit 8 while checks are pending), or exits 1 with
# "no required checks reported" / "no checks reported" on stderr: then all
# checks count. Any other failure is unknown, never "all checks".
required="$(gh pr checks "$pr" -R "$repo" --required --json name,bucket,link 2>"$err")"
if ! jq -e 'type == "array"' <<<"$required" >/dev/null 2>&1; then
  if ! grep -qE 'no (required )?checks reported' "$err"; then
    echo "unknown required checks: $(grep . "$err" | tail -n1)"
    rm -f "$err"
    exit 0
  fi
  required='[]'
fi
jq -e 'length > 0' <<<"$required" >/dev/null 2>&1 || required='null'

# A PR with no checks at all: does the base branch's head commit have any?
# If it does, CI just hasn't started on the PR yet.
base_checks=false
if [ "$required" = "null" ] && jq -e '(.statusCheckRollup // []) | length == 0' <<<"$view" >/dev/null; then
  base="$(jq -r .baseRefName <<<"$view")"
  runs="$(gh api "repos/$repo/commits/$base/check-runs?per_page=1" -q .total_count 2>"$err")"
  statuses="$(gh api "repos/$repo/commits/$base/status" -q .total_count 2>>"$err")"
  for count in "$runs" "$statuses"; do
    case "$count" in
      '' | *[!0-9]*)
        echo "unknown base branch checks: $(grep . "$err" | tail -n1)"
        rm -f "$err"
        exit 0
        ;;
    esac
  done
  [ $((runs + statuses)) -gt 0 ] && base_checks=true
fi
rm -f "$err"

jq -r --argjson req "$required" --argjson base_checks "$base_checks" --argjson now "$(date +%s)" --argjson grace "$NO_CHECKS_GRACE_SEC" \
  --argjson none_yet_max "$NONE_YET_MAX_SEC" '
  def epoch: try (sub("\\.[0-9]+"; "") | fromdateiso8601) catch 0;
  . as $pr
  | ([.commits[]? | select(.oid == $pr.headRefOid)] + [.commits[-1]?])[0].committedDate as $head_date
  | ($head_date // "" | epoch) as $head_at
  # A push updates the PR: it may be newer than the commit date.
  | ([$head_at, (.updatedAt // "" | epoch)] | max) as $pushed_at
  # Counted checks as {name, kind: pass|fail|pending}.
  | (if $req != null then
      [$req[] | {name, kind: (
        if .bucket == "pass" or .bucket == "skipping" then "pass"
        elif .bucket == "fail" or .bucket == "cancel" then "fail"
        else "pending" end)}]
    else
      [(.statusCheckRollup // [])[] | {name: (.name // .context // "?"), kind: (
        if (.conclusion // .state // "" | ascii_upcase)
          | IN("FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE", "STALE") then "fail"
        elif (.status // "COMPLETED") != "COMPLETED" or .state == "PENDING" or .state == "EXPECTED" then "pending"
        elif (.conclusion // .state // "SUCCESS" | ascii_upcase) | IN("SUCCESS", "NEUTRAL", "SKIPPED") then "pass"
        else "fail" end)}]
    end) as $checks
  # Each reviewer'"'"'s latest review that is more than a comment.
  | ([.reviews[]? | select(.state != "COMMENTED" and .state != "PENDING")]
    | group_by(.author.login // "?") | map(max_by(.submittedAt | epoch))) as $latest
  | ([$latest[] | select(.state == "CHANGES_REQUESTED") | .submittedAt | epoch] | max) as $cr_at
  # Without review rules there is no reviewDecision: the latest reviews decide.
  | (if (.reviewDecision // "") != "" then .reviewDecision == "CHANGES_REQUESTED"
    else $cr_at != null end) as $changes
  | def names(k): [$checks[] | select(.kind == k) | .name] | unique | join(",");
  if .state == "MERGED" then "merged"
  elif .state == "CLOSED" then "closed"
  elif .isDraft then "draft"
  elif .mergeable == "CONFLICTING" or .mergeStateStatus == "DIRTY" then "conflict \(.baseRefName)"
  elif $changes and ($cr_at // 0) >= $head_at then "changes-requested"
  elif any($checks[]; .kind == "fail") then "red \(names("fail"))"
  elif any($checks[]; .kind == "pending") then "pending ci \(names("pending"))"
  elif ($checks | length) == 0 and (($base_checks and ($now - $pushed_at) < $none_yet_max)
    or ($now - $pushed_at) < $grace) then "pending ci none-yet"
  elif .mergeStateStatus == "BEHIND" then "behind \(.baseRefName)"
  elif $changes or .reviewDecision == "REVIEW_REQUIRED" then "pending review"
  elif .mergeable != "MERGEABLE" then "pending mergeable"
  elif .mergeStateStatus == "BLOCKED" then "pending blocked"
  else "pass \(.headRefOid)" end' <<<"$view" 2>/dev/null || echo "unknown could not read the PR"
