#!/usr/bin/env bash
# backlog.sh <owner/repo> [milestone-title]
#
# Prints the open issues of a repo (optionally one milestone), one per line,
# tab-separated, in the order they should be worked:
#
#   <number>  <status>  <detail>  <title>  <labels>
#
# labels are the issue's label names, sorted and comma-joined ("" for none),
# so issues.sh can compare the result with a plain `gh issue list`.
#
# status is one of:
#   ready     can start now
#   blocked   waiting on open issues (detail: #n,#m)
#   has-pr    an open PR already closes it (detail: PR numbers)
#   assigned  assigned to someone else (detail: logins)
#   tracking  has open sub-issues, or is a tracking/epic/roadmap issue: the
#             issues under it are the work
#   skipped   carries a label that means "not work" (detail: label)
#   needs-triage  labeled needs-triage: waits for triage, never started
#   needs-review  labeled needs-review: waits for a person, never started
#             (detail for both: "follow-up of #n" for a follow-up issue whose
#             body names its source issue, "blocked by #a,#b", both joined
#             with "; ", or -)
#
# Blockers come from GitHub's native issue dependencies and, for repos that
# write them as text, from "Blocked by: #n" / "Depends on: #n" lines and from
# a "## Dependencies" / "## Blocked by" section in the body. A text blocker
# counts while it is still an open issue in the same repo.
#
# Order: milestone due date (no due date, then no milestone, last), then issue number.
set -euo pipefail

repo="${1:?usage: backlog.sh <owner/repo> [milestone-title]}"
milestone="${2:-}"

me="$(gh api user --jq .login)"
open_numbers="$(gh issue list -R "$repo" --state open --limit 2000 --json number --jq '[.[].number]')"
q="repo:${repo} is:issue is:open"
[ -n "$milestone" ] && q="${q} milestone:\"${milestone}\""

# shellcheck disable=SC2016
gh api graphql --paginate -f q="$q" -f query='
query($q: String!, $endCursor: String) {
  search(query: $q, type: ISSUE, first: 100, after: $endCursor) {
    pageInfo { hasNextPage endCursor }
    nodes {
      ... on Issue {
        number title body
        milestone { title dueOn }
        assignees(first: 10) { nodes { login } }
        labels(first: 100) { nodes { name } }
        subIssuesSummary { total completed }
        blockedBy(first: 50) { nodes { number state repository { nameWithOwner } } }
        closedByPullRequestsReferences(first: 10, includeClosedPrs: false) { nodes { number state } }
      }
    }
  }
}' --jq '.data.search.nodes[]' |
  jq -rs --arg me "$me" --arg repo "$repo" --argjson open "$open_numbers" '
    def skiplabel: map(select(test("^(duplicate|invalid|wontfix|won.t fix|question|discussion)$"; "i"))) | first;
    # Issue numbers named as blockers in the body text.
    def textblockers:
      (. // "") | gsub("\r"; "") | split("\n") as $lines
      | reduce $lines[] as $l ({sec: false, seen: false, out: []};
          if ($l | test("^#{1,6} "))
          then .sec = ($l | test("^#{1,6} +(dependencies|blocked by|depends on)\\b"; "i")) | .seen = false
          elif .sec and ($l | test("^\\s*$")) then (if .seen then .sec = false else . end)
          elif .sec then .seen = true
          else . end
          | if .sec or ($l | test("^[-*> ]*(\\*\\*)?(blocked by|depends on)(\\*\\*)?:?"; "i"))
            then .out += [$l | scan("(?<![\\w/])#([0-9]+)") | .[0] | tonumber]
            else . end)
      | .out | unique;
    map(
      . as $i
      | (([.blockedBy.nodes[] | select(.state == "OPEN")
          | if .repository.nameWithOwner == $repo then "#\(.number)" else "\(.repository.nameWithOwner)#\(.number)" end])
         + [.body | textblockers | .[] | select(. as $n | $open | index($n)) | select(. != $i.number) | "#\(.)"]
        | unique) as $blockers
      | ([.closedByPullRequestsReferences.nodes[] | select(.state == "OPEN") | "#\(.number)"]) as $prs
      | ([.assignees.nodes[].login]) as $who
      | ([.labels.nodes[].name]) as $labels
      | ($labels | skiplabel) as $skip
      | ($labels | map(ascii_downcase)) as $lc
      # The source of a follow-up: the issue a "follow-up of/to/from #n" or
      # "found in #n" names, else the first issue the body refers to that
      # is not one of its blockers.
      | ($repo | gsub("\\."; "\\.")) as $repo_re
      | "#([0-9]+)|github\\.com/\($repo_re)/issues/([0-9]+)" as $ref
      | (if ($lc | index("follow-up")) != null
         then (.body // "") as $body
         # (?i) and a look-behind do not mix in jq: the marker needs none.
         | ([$body | scan("(?i)(?:follow[- ]?up[- ](?:of|to|from|for)|found (?:in|while working on)|source):?\\s+(?:issue\\s+)?(?:" + $ref + ")")]
            + [$body | scan("(?<![\\w/])" + $ref) | select((map(select(. != null)) | .[0] | "#\(.)") as $b | $blockers | index($b) | not)]
           | map(map(select(. != null)) | .[0] | tonumber | select(. != $i.number)) | .[0])
         else null end) as $source
      | ([if $source != null then "follow-up of #\($source)" else empty end,
          if ($blockers | length) > 0 then "blocked by \($blockers | join(","))" else empty end]
         | if length > 0 then join("; ") else "-" end) as $route
      | {
          number, title,
          labels: ($labels | sort | join(",")),
          sort: [ (if .milestone == null then "2" elif .milestone.dueOn == null then "1" else "0" + .milestone.dueOn end), .number ],
          status: (
            if $skip != null then ["skipped", $skip]
            elif ($prs | length) > 0 then ["has-pr", ($prs | join(","))]
            elif ($who | length) > 0 and ($who | index($me)) == null then ["assigned", ($who | join(","))]
            elif .subIssuesSummary.total > .subIssuesSummary.completed then ["tracking", "\(.subIssuesSummary.total - .subIssuesSummary.completed) open sub-issues"]
            elif ([.labels.nodes[].name] | any(test("^(tracking|epic|roadmap|meta)$"; "i"))) or (.title | test("\\b(tracking|epic|roadmap)\\b"; "i"))
              then ["tracking", "tracking/epic issue"]
            elif ($lc | index("needs-triage")) != null then ["needs-triage", $route]
            elif ($lc | index("needs-review")) != null then ["needs-review", $route]
            elif ($blockers | length) > 0 then ["blocked", ($blockers | join(","))]
            else ["ready", "-"] end)
        })
    | sort_by(.sort)
    | .[] | [.number, .status[0], .status[1], .title, .labels] | @tsv'
