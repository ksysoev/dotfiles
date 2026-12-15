---
name: plan-feature
description: Turn feature requirements into one or more GitHub issues ready to implement. Explores the codebase, grills the user in rounds until every decision is settled, slices the work into vertical, independently shippable issues with blocking edges, groups several issues under a GitHub milestone (one per phase for large features), and publishes them after the user approves. Use when the user gives feature requirements (text, a file or an issue) and asks to plan, spec, break down or file issues for it.
argument-hint: <requirements text | path to file | issue url-or-number>
disable-model-invocation: true
allowed-tools: Bash(gh issue view *) Bash(gh issue list *) Bash(gh label list *) Bash(gh repo view *) Bash(git status *) Bash(git log *) Bash(git remote *) Bash(git rev-parse *)
---

# Plan a feature into GitHub issues

Requirements: `$ARGUMENTS` (Claude Code fills this in; in another agent, take them
from the message that started this skill)

If that is a file path, read the file. If it is an issue URL or number, read it with
`gh issue view <issue> --comments`. If it is empty, ask the user for the requirements
and stop until they answer.

Your output is GitHub issues that someone (a person, or the implement-issue skill)
can pick up cold and finish without coming back to ask. Your job here is to plan,
not to build: write no code and change no files in the work tree.

Work through the phases in order. Stop only at the **Ask** checkpoints.

## Ground rules

- **Facts are your job, decisions are the user's.** Never ask the user something the
  code, git history, docs or existing issues can answer. Look it up. Never settle a
  decision for the user by assuming it. Put it to them, with your recommendation.
- **The repo's conventions come first.** Issue templates in `.github/ISSUE_TEMPLATE/`,
  existing labels, issue types and how past issues are written beat the defaults here.
- **Nothing is published without approval.** The user sees every title and body
  before anything is created.
- **No silent assumptions.** Each assumption is either confirmed by the user or
  written into the issue under *Assumptions*, where the implementer will see it.
- **Use the project's words.** Name things the way the code and docs already do.
- **Every Ask goes through the dialog.** Whenever you stop for the user, ask with
  the agent's interactive question or choice tool if it has one (in Claude Code,
  `AskUserQuestion`), not a question in the chat that they have to type an answer to.
  If the agent has no such tool, ask in plain text: number the questions (1, 2, ...)
  and letter each question's options under it (1a, 1b, ...). Tell the user they can
  answer with the labels (such as `1a, 2b`, or `3a, 3c` where a question takes more
  than one) or in their own words, which count as *Other*, then end your turn and
  wait. Either way, *the dialog* below means that question:
  - Give each question 2–4 concrete options. Put your recommended option first,
    end its label with `(Recommended)`, and say why in its description.
  - Don't add an "Other" option. The question tool always lets the user type their
    own answer. In plain text, say they can type their own.
  - Open-ended questions (a name, a config key, a default value) get 2–4 proposed
    candidates too.
  - Make each question stand on its own: lead with the context the user needs to
    answer it. The dialog may hide the chat text above it.
  - If the user picks an option that needs details (a change, a correction) and
    types none, ask a follow-up dialog with the concrete choices instead of
    guessing.
  - The one exception: when there are no requirements at all, ask for them in
    plain text.
- **Subagents if the agent has them.** Where a step starts a subagent, start one
  with a fresh context if the agent can (in Claude Code, the Agent tool; for
  read-only work, a read-only type such as `Explore`). If it can't, do the step
  yourself from the same brief, and keep only its conclusion (the report it would
  return) in the notes.

Keep working notes in
`NOTES="$(git rev-parse --git-common-dir)/plan-feature/<feature-slug>"` (inside `.git`,
never committed): `decisions.md` for the settled decisions, then `issues/NN-<slug>.md`
for the drafts. They survive context compaction and let you publish with
`--body-file`.

Create the notes' parent dir, `<git-common-dir>/plan-feature` (`mkdir -p <absolute
path>`), before any other step, and `NOTES` itself once the slug is chosen. If that
fails (the sandbox refuses it, or the user declines the write), stop there and tell
the user, in one message, that the notes can't be kept in this session and why. In
Codex, whose sandbox keeps `.git` read-only, point them to the dotfiles README's Codex
note ("Codex: make the notes dir writable", at the end of its Skills section). Never
write the notes anywhere else.

## Phase 1: Understand the requirements and the code

1. Confirm the target repo: `gh repo view --json nameWithOwner,hasIssuesEnabled`. If it
   is a fork or not the user's repo, or issues are disabled, **Ask** where to file
   (offer the likely candidates, such as the upstream repo, as options).
2. Restate the requirements to yourself: the problem, who has it, the goal, and
   what *done* looks like from the user's side.
3. Start a read-only exploration subagent (in Claude Code, `Explore`) with a fresh
   context. Ask it for a report under ~40 lines covering:
   - the modules and seams the feature touches, and the closest existing feature to copy
   - constraints the code imposes (data model, public APIs, config, compatibility)
   - how features are tested here, and where the docs live
   - anything in the code that contradicts or already covers part of the requirements
4. At the same time, look for overlap yourself:
   `gh issue list --state all --search "<key terms>" --limit 20`. Note duplicates and
   related issues to link.
5. Write what you learned into `decisions.md` (facts section).

Skip the subagent when the feature is clearly tiny and the relevant code is a file
or two; read it yourself.

## Phase 2: Grill the user until nothing is open

Map the open questions as a **decision tree**: each decision opens the ones that hang
off it. The **frontier** is every open decision whose prerequisites are already
settled. Ask the frontier in one round, wait for the answers, recompute the
frontier, ask the next round. A question that depends on another question in the
same round belongs to a later round.

Find the gaps with this checklist. Use it as a scan; don't ask the user about every
item. Ask only about the ones that are unclear **and** would change behavior, scope or
design:

- scope: what is in, what is explicitly out, which users or roles
- behavior: the main flows, plus the error, empty, edge and concurrent cases
- data: new or changed entities, migrations, compatibility with existing data
- interfaces: CLI flags, API contracts, config keys, UI, and their defaults
- non-functional: performance, security, privacy, observability, only where it matters
- rollout: feature flags, backwards compatibility, deprecations, docs
- done: what observable result proves each part works

Ask each round as one dialog (see the ground rules for how to word the options):

- A round has at most 4 questions, the question tool's limit (keep it in plain text
  too). If more of the frontier is open, ask the 4 that matter most and carry the
  rest to the next round.
- Lead each question with the context the user needs. They may not have the code in
  their head, and they may not see the chat text above the dialog.
- Put the trade-off in the option descriptions, so the user can pick without
  scrolling back.
- If a fact is needed mid-round, start a subagent to look it up. Ask the questions
  that don't depend on it now; ask the rest once it reports.
- Record every answer in `decisions.md` as you go.
- If the user answers "you decide" or "skip" through *Other*, take your
  recommendation and record it as an assumption.

Stop grilling when the frontier is empty. A two-line, obvious feature may need no
questions at all. Say so and move on.

**Ask** for confirmation of the shared understanding. First print a short summary
of the goal, the decisions and what is out of scope as text. Then ask through the
dialog whether it is right, with options such as "Correct, move on (Recommended)"
and "Something is wrong or missing". If something is wrong, take the correction,
grill again where it opens new decisions, and confirm again. Don't move to Phase 3
until the user agrees.

## Phase 3: Decide the shape: one issue or several

**One issue** when the whole feature fits one reviewable pull request and one
working session, and one set of acceptance criteria covers it.

**Several issues** otherwise. Slice the work vertically, as **tracer bullets**:

- Each issue cuts a narrow but complete path through every layer it needs (data,
  logic, interface, tests, docs), so that once merged it is demoable or verifiable
  on its own. Don't split by layer ("DB issue", "API issue", "UI issue"): none of
  those can be checked alone.
- Each issue fits one pull request and one fresh agent session.
- Put a refactor that makes the feature easy first, as its own issue ("make the
  change easy, then make the easy change").
- A wide mechanical change (renaming a shared type or a column used everywhere)
  can't land as one slice. Sequence it as expand, migrate in batches, contract.
- Leave out what wasn't decided. A follow-up that isn't needed now goes in the
  *Out of scope* list, not into an issue.

### Dependencies

With several issues, write down the dependency graph explicitly. Every issue gets
a **blocked by** list: the issues that must be merged before work on it can start.
"None" is an answer too, and it means the issue can start right away.

- An edge means "can't start, or can't be merged, without it": it needs code, a
  schema, an interface or a decision that the other issue delivers. Ordering by
  taste, or "it would be nicer first", is not an edge.
- Too few edges and someone starts an issue that can't be finished. Too many and
  work that could run in parallel waits. Check each edge both ways.
- No cycles. If two issues need each other, the split is wrong: merge them or
  pull the shared part into its own issue that blocks both.
- These edges are published as GitHub's native issue dependencies (the
  *Relationships* field: blocked by / blocking), not just as text in the body.

### Grouping with milestones

Group the issues with GitHub **milestones**, not a parent issue. Don't create a
parent issue or sub-issues.

- **One issue:** no milestone.
- **Two or more issues:** one milestone named `<Feature>`, for example `Export`.
  Its description holds the shared context: the goal, the decisions that apply to
  the whole feature, and what is out of scope. Each issue repeats only the
  decisions that apply to it.
- **More than about six issues, or work that falls naturally into stages:** one
  milestone per phase of development, named `<Feature>: N - <phase>`, for example
  `Export: 1 - CSV core`. Each phase milestone's description says what the phase
  delivers, followed by the full shared goal, decisions and out of scope. Repeat
  that context in every phase instead of pointing back to phase 1, so an issue plus
  its milestone is enough to work from.
  - Each phase ends in something usable or demoable: a working core first, then the
    extensions, then the polish. A phase is not a layer ("backend", "frontend").
  - Phases are ordered. An issue may be blocked by issues in its own phase or
    earlier phases, never later ones. If it is, move one of them.

Use the milestone description template in
[issue-templates.md](issue-templates.md). Reuse a matching milestone that already
exists instead of making a duplicate. Look in open and closed ones:
`gh api --paginate 'repos/{owner}/{repo}/milestones?state=all' --jq '.[] | [.number, .state, .title, .html_url] | @tsv'`.
A closed milestone has to be reopened before issues can be added to it. Set due
dates only if the user gives them.

If the work is far too large to plan in one session, with major decisions that
need research or prototypes first, say so, and propose planning only the first,
clear part now.

## Phase 4: Draft and review with the user

Draft every issue into `$NOTES/issues/`, numbered in dependency order (blockers
first), and every milestone description into `$NOTES/milestones/<slug>.md`.
Use the repo's issue template if there is one. Otherwise use the templates
in [issue-templates.md](issue-templates.md) (in this skill's folder).

Before showing the drafts, check them yourself:

- Every decision from `decisions.md` is in some issue, or is listed as out of scope.
- Every acceptance criterion is observable and checkable, not "works well" or "is fast".
- Each issue makes sense to someone who reads only that issue and its milestone.
- No two issues overlap, and together they cover the whole feature.
- No exact file paths, line numbers or code. They go stale. Name modules and
  behavior instead. Exception: a type, schema or interface shape the user decided on.
- Each milestone description has the goal, the shared decisions and what is out of
  scope (and, for a phase, what the phase delivers).
- The dependency graph has no cycles, and no issue depends on a later milestone.

**Ask** for approval. First print, as text, the breakdown grouped by milestone if
there are any, then the milestone descriptions and the full issue bodies:

```
Milestone "Export: 1 - CSV core" (new): export one table to CSV from the CLI
  1. <title>  (blocked by: none)       <one line on what it delivers>
  2. <title>  (blocked by: 1)          ...
Milestone "Export: 2 - Formats" (existing #4): ...
  3. <title>  (blocked by: 2)          ...

Can start now: 1
```

Then ask through one dialog with these questions:

- **The plan:** "Publish as drafted" (recommended when you see no problem) and up
  to three kinds of change that fit this plan, for example the granularity (merge,
  split or drop issues), the blocking edges, the milestones or phases, or the
  wording. Leave out the ones that don't apply, such as phases when there is one
  milestone, so there are never more than 4 options.
- **The labels:** a multi-select question with up to 4 fitting existing labels
  (`gh label list`) as options; the user can type others or "none" through
  *Other*. If fewer than 2 existing labels fit, offer "No labels" and
  "Create <name>" instead. Create a new label only if the user wants it.
- **Reused milestones**, only if one is closed or its description differs from
  the one you drafted: whether to reopen it and replace its description.

Apply the changes, print what changed, and ask again until the user approves.

## Phase 5: Publish

Create the issues with `gh`, in dependency order, so every blocker exists before
the issues it blocks:

1. With two or more issues, create the missing milestones first, each with the
   description you drafted:
   `gh api repos/{owner}/{repo}/milestones -f title="<title>" -F description=@$NOTES/milestones/<slug>.md --jq .html_url`.
   Keep the URL it prints for the report. Reopen or update a reused milestone if
   the user agreed:
   `gh api --method PATCH repos/{owner}/{repo}/milestones/<number> -f state=open -F description=@$NOTES/milestones/<slug>.md`.
2. Create each issue: `gh issue create --title ... --body-file <draft>
   --blocked-by <n,n> --milestone "<title>"` plus `--label` / `--type` as agreed.
   Leave out `--milestone` for a single issue. Use the real numbers returned by
   earlier creates. Never write a placeholder like `#<n>`; GitHub links it to an
   unrelated issue.
3. **Check the dependencies landed.** For every issue with blockers, compare
   `gh issue view <n> --json blockedBy --jq '[.blockedBy.nodes[].number]'` with the
   approved graph. Add a missing edge with `gh issue edit <n> --add-blocked-by <m>`
   and remove a wrong one with `--remove-blocked-by`.
4. If `gh` can't set dependencies (old `gh`), use the REST API:
   `gh api --method POST repos/{owner}/{repo}/issues/<n>/dependencies/blocked_by -F issue_id=<blocker database id>`,
   where the database id is `gh api repos/{owner}/{repo}/issues/<m> --jq .id`, not
   the issue number. Only if the repo has no dependencies at all (some GitHub
   Enterprise versions) fall back to a `Blocked by: #<n>` line at the top of the
   body, and tell the user.
5. If the requirements came from an existing issue, link the new issues to it with
   a comment listing them (`gh issue comment <issue> --body-file ...`). Don't close
   it or rewrite its body unless the user asks.

If a create fails partway, stop, report what was created, and fix forward. Never
create duplicates by retrying blindly; check with `gh issue list` first.

## Finish

Report briefly:

- The milestones created or reused, with their links, if any.
- Each issue as `#<n> <title>` with its link, grouped by milestone if there are
  any, in dependency order, marked with what blocks it, and which ones can start
  now.
- Whether every dependency was set as a native GitHub dependency, or which ones
  fell back to text.
- The assumptions recorded in the issues.
- What was ruled out of scope.
- The next step: run the implement-issue skill on an issue that nothing blocks (in
  Claude Code, `/implement-issue <n>`).
