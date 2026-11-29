#!/usr/bin/env bash
# gate.sh <owner/repo> <pr>
#
# The merge gate of one PR. Read-only. Prints exactly one line, the verdict:
#
#   merged | closed                    the PR is no longer open
#   draft                              a draft: not merged, not sent back
#   conflict <base>                    it conflicts with its base branch
#   changes-requested                  a "changes requested" review newer than
#                                      (or as new as) the head commit
#   red <check>,<check>                a counted check failed
#   pending ci <check>,<check>         a counted check has not finished, or
#   pending ci none-yet                there are no checks and the head commit
#                                      (or the PR's last update, whichever is
#                                      later: a push) is younger than
#                                      NO_CHECKS_GRACE_SEC (120 s)
#   behind <base>                      the base branch requires it to be up to
#                                      date (mergeStateStatus BEHIND)
#   pending review                     a review is required, or changes were
#                                      requested before the head commit:
#                                      waiting for a (re-)review
#   pending mergeable                  GitHub is still computing mergeability
#   pending blocked                    GitHub blocks the merge for a reason not
#                                      above (mergeStateStatus BLOCKED)
#   pass <head-sha>                    ready to merge at that commit
#   unknown <reason>                   a gh call failed
#
# The first verdict that applies wins, in that order. Counted checks are the
# ones GitHub marks required for the base branch; when none are marked
# required, all checks on the PR count. A failing gh call prints unknown, it
# never stops the script.
set -uo pipefail

repo="${1:?usage: gate.sh <owner/repo> <pr>}"
pr="${2:?missing pr number}"

NO_CHECKS_GRACE_SEC="${NO_CHECKS_GRACE_SEC:-120}"

err="$(mktemp)"
view="$(gh pr view "$pr" -R "$repo" --json number,state,isDraft,mergeable,mergeStateStatus,reviewDecision,headRefOid,headRefName,baseRefName,statusCheckRollup,reviews,commits,updatedAt 2>"$err")"
if ! jq -e 'type == "object"' <<<"$view" >/dev/null 2>&1; then
  # gh may print hints on stderr: the error is its last line.
  echo "unknown gh pr view failed: $(grep . "$err" | tail -n1)"
  rm -f "$err"
  exit 0
fi
rm -f "$err"

# Prints JSON, or text like "no required checks reported" with exit 1: both
# mean "use all checks" unless it is a non-empty array.
required="$(gh pr checks "$pr" -R "$repo" --required --json name,bucket,link 2>/dev/null)"
jq -e 'type == "array" and length > 0' <<<"$required" >/dev/null 2>&1 || required='null'

jq -r --argjson req "$required" --argjson now "$(date +%s)" --argjson grace "$NO_CHECKS_GRACE_SEC" '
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
  | ([.reviews[]? | select(.state == "CHANGES_REQUESTED") | .submittedAt | epoch] | max) as $cr_at
  | def names(k): [$checks[] | select(.kind == k) | .name] | unique | join(",");
  if .state == "MERGED" then "merged"
  elif .state == "CLOSED" then "closed"
  elif .isDraft then "draft"
  elif .mergeable == "CONFLICTING" or .mergeStateStatus == "DIRTY" then "conflict \(.baseRefName)"
  elif .reviewDecision == "CHANGES_REQUESTED" and ($cr_at // 0) >= $head_at then "changes-requested"
  elif any($checks[]; .kind == "fail") then "red \(names("fail"))"
  elif any($checks[]; .kind == "pending") then "pending ci \(names("pending"))"
  elif ($checks | length) == 0 and ($now - $pushed_at) < $grace then "pending ci none-yet"
  elif .mergeStateStatus == "BEHIND" then "behind \(.baseRefName)"
  elif .reviewDecision == "CHANGES_REQUESTED" or .reviewDecision == "REVIEW_REQUIRED" then "pending review"
  elif .mergeable != "MERGEABLE" then "pending mergeable"
  elif .mergeStateStatus == "BLOCKED" then "pending blocked"
  else "pass \(.headRefOid)" end' <<<"$view" 2>/dev/null || echo "unknown could not read the PR"
