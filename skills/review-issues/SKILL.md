---
name: review-issues
description: Go through GitHub issues labelled `needs-review` together with the user, one issue or all of them (optionally one milestone). Read-only subagents check every issue first (claims, already fixed, duplicates, blockers, milestone, what a plan still lacks), then the user settles each issue's open questions in dialog rounds and approves one outcome per issue, so each one ends rewritten ready to implement, closed (not planned, fixed or duplicate), split into new issues, or deferred. Use when the user asks to review, clear or go through needs-review issues, or to answer the questions triage left on them.
argument-hint: "[owner/repo] [issue] [--milestone <title>]"
disable-model-invocation: true
allowed-tools: Bash(gh issue view *) Bash(gh issue list *) Bash(gh pr view *) Bash(gh pr list *) Bash(gh label list *) Bash(gh repo view *) Bash(git status *) Bash(git log *) Bash(git show *) Bash(git grep *) Bash(git remote *) Bash(git rev-parse *) Agent Read AskUserQuestion
---

# Review needs-review issues with the user

Arguments: `$ARGUMENTS` (Claude Code fills this in; in another agent, take them from
the message that started this skill)

Issues get the `needs-review` label when work-backlog (Claude Code only) triage
can't decide on them, and people add it by hand. They wait for a person, and nothing
starts them. This skill is that person's tool: check each issue, settle its open
questions with the user, and leave it either ready for the implement-issue skill to
pick up cold, or closed, split or deferred with a comment that says why.

It is the plan-feature skill applied to an issue that already exists. Its rules
apply here and are not repeated: read [plan-feature](../plan-feature/SKILL.md) and
its [issue templates](../plan-feature/issue-templates.md) (in the plan-feature
skill's folder, next to this one) before Phase 3. This file says only what
differs. Like plan-feature, it plans and doesn't build: write no code and change
no files in the work tree.

## Ground rules

- plan-feature's ground rules all hold: facts are your job and decisions the
  user's, the repo's conventions come first, no silent assumptions, the project's
  words, every Ask goes through the dialog (the question tool, in Claude Code
  `AskUserQuestion`, or plain text where the agent has none), and subagents run
  inline where the agent has none.
- **Nothing is written to GitHub without approval of that issue's full draft**:
  every body, comment, close, label, milestone and blocker change. Approval covers
  one issue; the next one gets its own.
- **Checking is read-only.** The check subagents only read, and so do you until an
  issue's draft is approved. In Claude Code, `allowed-tools` pre-approves only
  reads, so each write also goes through the user's normal permission flow.
- Only `needs-review` issues. `needs-triage` is work-backlog's job.
- Keep the `follow-up` label and the `<!-- follow-up-of: #n -->` marker: they record
  where an issue came from.

Keep notes in `NOTES="$(git rev-parse --git-common-dir)/review-issues"` (inside
`.git`, never committed; outside a git checkout, in a scratch folder), one folder per issue: `<n>/check.md` (the check report),
`<n>/decisions.md` (the settled decisions, as in plan-feature), and the drafts
(`<n>/body.md`, `<n>/comment.md`, `<n>/issues/NN-<slug>.md` for a split). They
survive context compaction and let you publish with `--body-file`.

Create `NOTES` (`mkdir -p <absolute notes path>`) before any other step. If that
fails (the sandbox refuses it, or the user declines the write), stop there and tell
the user, in one message, that the notes can't be kept in this session and why. In
Codex, whose sandbox keeps `.git` read-only, point them to the dotfiles README's Codex
note ("Codex: make the notes dir writable", at the end of its Skills section). Never
write the notes anywhere else.

## Phase 1: Find the issues

1. **Arguments.** `owner/repo` (default: the current checkout's repo), an issue
   number or URL, and `--milestone <title>`. With an issue, review that one;
   `--milestone` only narrows the list when there is no issue.
2. **Repo and checkout.** `gh repo view [<repo>] --json nameWithOwner,hasIssuesEnabled`.
   Pass `-R <repo>` to every `gh issue` and `gh pr` command, yours and the check
   subagents'. `gh api` has no `-R`: run it as `GH_REPO=<repo> gh api ...`, so
   `{owner}/{repo}` in its path names that repo. The check reads code and history in the current directory, so it
   needs to be a checkout of that repo (`git remote -v`). If it isn't, **Ask**:
   stop, so the user can start the skill there (Recommended), or check without the
   code (the reports then mark code claims `unclear`).
3. **Scope.**
   - One issue: `gh issue view <n> -R <repo> --json number,title,state,labels`. If it is
     closed, say so and stop. If it lacks `needs-review`, say so and **Ask** whether
     to review it anyway.
   - Otherwise: `gh issue list -R <repo> --state open --label needs-review --limit 1000
     --search "sort:created-asc" --json number,title,milestone [--milestone "<title>"]`,
     oldest first.
   - None in scope: say so (naming the milestone, if any) and stop.

## Phase 2: Check every issue first

Before anything is discussed, check every issue in scope, so the user never waits
between issues and overlaps inside the batch show up.

1. Start one read-only subagent per issue (in Claude Code, `Explore`), at most 4 at
   a time, each with a fresh context and the brief in
   [check-brief.md](check-brief.md) (in this skill's folder) as its whole prompt.
   Give it the repo, the other issues in scope as `number  title` lines, and
   whether it can read the code (Phase 1 step 2).
2. Save each report to `$NOTES/<n>/check.md` as it arrives. A report that breaks
   the format, or says it changed something, is a failed check: run it again once,
   then tell the user and review that issue from your own reading.
3. Settle conflicts between reports yourself: if two issues each call the other a
   duplicate, recommend keeping the clearer one.

## Phase 3: Overview

Print one line per issue, in review order, then go through them one by one:

```
#31 ready         <title>   2 open questions
#32 duplicate #12 <title>   adds: <the new detail, in a few words>
#33 fixed         <title>   by abc1234 (#28)
#34 split         <title>   3 open questions, about 3 slices
```

Review an issue before the issues that its outcome affects (an original before its
duplicates).

## Phase 4: One issue at a time

For each issue:

1. **Re-read it** (`gh issue view <n> -R <repo> --json state,labels,updatedAt,comments`).
   If it was closed, lost `needs-review` or got new comments since the check, tell
   the user; skip a closed one, and take new comments into account.
2. **Settle the open questions.** Grill as in plan-feature Phase 2 (decision
   frontier, at most 4 questions a round, recommended option first, answers into
   `decisions.md`), with these differences:
   - The scan covers the issue as it stands: what the check found, the `open:`
     list, and what `missing:` says a plan still lacks.
   - The first round starts with the triage question, when there is one and the
     check didn't answer it.
   - Never ask what the issue, the check or the code already answers. Quote the
     evidence in the option descriptions when it helps the user decide.
   - The outcome is a decision too: put the check's recommendation first, and
     offer the other fitting outcomes as options.
   - Skip plan-feature's confirmation of the shared understanding: the full
     draft in step 3 is what the user confirms.
3. **Draft the outcome** (see **Outcomes**) into the notes, then **Ask** for
   approval. First print, as text, everything that will be written: the full new
   body, every comment, and the label, milestone, blocker and close changes. Then
   ask through one dialog: "Publish as drafted" (Recommended), up to two kinds of
   change that fit (the wording, the outcome, blockers or milestone), and "Skip
   this issue for now" (nothing written; it keeps `needs-review`). Apply changes
   and ask again until the user approves or skips.
4. **Publish** with `gh` (see **Outcomes**). If a step fails, stop that issue,
   tell the user what was written and what wasn't, and fix forward. Never repeat a
   create or a comment blindly: look first (`gh issue view`, `gh issue list`).
5. Record the outcome and the links in `decisions.md`, then move to the next issue.

## Outcomes

Every `gh issue` command below also takes `-R <repo>`, and every `gh api` call
(milestones, the dependency fallback) runs with `GH_REPO=<repo>`.

**Blockers and milestone** found in the check and agreed go along with the ready
and defer outcomes: `gh issue edit <n> --add-blocked-by <m,m> --milestone
"<title>"` (reuse a milestone as in plan-feature Phase 3), and
`--remove-blocked-by <m>` for an existing edge the review dropped (the check
lists the current ones). Then check the edges
landed as in plan-feature Phase 5, steps 3 and 4.

**Issues it blocks.** Before a close or a split, read what the issue blocks:
`gh issue view <n> --json blocking`. `backlog.sh` counts only open blockers, so
closing the issue lets those start at once. Put the moved edges in the draft and
add them before the close (`gh issue edit <dependent> --add-blocked-by <m>`): for
a duplicate, onto #m; for a split, onto the slices that deliver what they need.
For not planned or fixed, the draft names the issues that become unblocked, so
the user sees it before approving.

### Ready

The issue becomes one spec that reads cold, because implement-issue and
work-backlog's `backlog.sh` read only the issue.

- **Body** (`$NOTES/<n>/body.md`): plan-feature's *Single issue* template, or
  its *Child issue* template when the issue is in a milestone whose description
  holds the shared context. Use the repo's issue template if it has one. Then the
  original, at the end:

  ```markdown
  <details>
  <summary>Original issue</summary>

  <the original body, verbatim>

  </details>

  <!-- follow-up-of: #n -->
  ```

  Keep the `follow-up-of` marker outside the `<details>`, and only when the original
  has one. `backlog.sh` still reads blocker lines inside `<details>`, so in the
  kept copy prefix with `Was: ` each `Blocked by:` / `Depends on:` line and each
  heading, at any level, that starts with `Dependencies`, `Blocked by` or
  `Depends on`. The blockers that still hold become
  native edges.
- **Labels:** `backlog.sh` never starts an issue with a label like `question`,
  `discussion`, `wontfix`, `invalid` or `duplicate` (skipped), or `tracking`,
  `epic`, `roadmap` or `meta` (tracking; also those words in the title). If the
  issue has one, propose removing it (or retitling) in the draft.
- **Comment** (`$NOTES/<n>/comment.md`): a few lines: the decisions taken (the
  answer to the triage question first), and that the body was rewritten with the
  original kept at the end.
- **Publish:** `gh issue edit <n> --body-file $NOTES/<n>/body.md` (with blockers and
  milestone), `gh issue comment <n> --body-file $NOTES/<n>/comment.md`, and last
  `gh issue edit <n> --remove-label needs-review`, after the edge check and any
  text fallback, so nothing starts the issue before its body and blockers are in
  place. A running work-backlog then sees it as `changed`,
  `ready` or `blocked`.

### Close

- **Not planned, or already fixed:** `gh issue close <n> --reason "not planned"
  --comment "<why: the goal it doesn't fit, or the commit or PR that fixed it>"`.
- **Duplicate of open #m:** first, if this issue adds a detail #m doesn't have,
  `gh issue comment <m> --body "<the detail, with a link back to #n>"`. Then
  `gh issue close <n> --duplicate-of <m> --comment "<what #m already covers>"`. If
  #m was closed meanwhile, ask again: it is no longer a duplicate of open work.

### Split

The issue is planned again as several slices with plan-feature's Phase 3 rules
(tracer bullets, dependencies, milestones), drafted and checked as in its Phase 4
(issues in `$NOTES/<n>/issues/`, milestone descriptions in
`$NOTES/<n>/milestones/`), and published as in its Phase 5, steps 1 to 4. When
the original is in a milestone that the slices fit, reuse it rather than make a
new one, so they stay in the same `--milestone` runs. The original's open
blockers go onto the slices that need them, and the edges it held as a blocker
move as above.

Each slice of a follow-up keeps the `follow-up` label and the `follow-up-of`
marker of the original.

Approval is this skill's Phase 4 step 3, asked as plan-feature's Phase 4
dialog (the plan, the labels, reused milestones), with "Skip this issue for now"
as one of the plan question's options (in place of a change option, to stay within 4). Print its breakdown, milestone
descriptions and slice bodies, plus the original's close comment and every edge
moved on other issues.

Once the slices exist, close the original instead of plan-feature's Phase 5
step 5: `gh issue close <n> --reason "not planned" --comment "<split into #a, #b,
#c; the decisions are in them>"`, with the real numbers.

### Defer

`needs-review` stays. `gh issue comment <n> --body-file $NOTES/<n>/comment.md`: what
is still missing, or which decision is open and what it waits for, and the
decisions already taken, so the next review starts from there.

## Finish

Report briefly:

- Each issue as `#<n> <title>` with its link and outcome: ready (and whether it is
  blocked, by what), closed (not planned, fixed, or duplicate of #m), split (into
  which new issues, and which can start now), deferred (what it waits for), or
  skipped.
- The milestones created or reused, and any dependency that fell back to text.
- The assumptions recorded in the issues.
- The next step: work-backlog to work the ready issues (in Claude Code,
  `/work-backlog`), or the implement-issue skill for one of them (in Claude Code,
  `/implement-issue <n>`).
