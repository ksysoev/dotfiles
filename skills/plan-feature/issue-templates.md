# Issue templates

Use these only when the repo has no issue template of its own. Drop a section that
would be empty, except *Acceptance criteria*, which every issue needs.

Write for a reader who has not seen the conversation: an engineer or an agent
starting cold. Describe behavior from the user's side. Say what, not how; the
implementer reads the code and picks the how, unless the user settled it.

## Single issue (the whole feature fits one PR)

```markdown
## Problem

Who has the problem and why it matters, in two or three sentences.

## Solution

What changes for the user once this is done. The main flow, then the edge and
error cases that were decided.

## Acceptance criteria

- [ ] <an observable, checkable result: a command and its output, a response, a UI state>
- [ ] <the error and edge cases that were decided>
- [ ] Tests cover <the behavior>, next to the existing tests for <the closest feature>
- [ ] Docs updated: <where>, if user-facing behavior changes

## Decisions

- <decision>: <the choice made and, in a few words, why>

## Assumptions

- <what was assumed and not confirmed, so the implementer can question it>

## Out of scope

- <what this deliberately doesn't do, so nobody adds it>

## Context

Related issues, the closest existing feature to copy, and any constraint found in
the code. Name modules, not file paths.
```

## Milestone description (several issues)

The shared context for every issue in the milestone. With one milestone per phase,
start with the phase line and repeat the rest in full in every phase.

```markdown
Phase N of <Feature>: <what this phase delivers, from the user's side>.

## Goal

The problem and the desired result, in a few sentences.

## Decisions

- <decision>: <choice>, <why>

## Out of scope

- <ruled out, and why>
```

Leave out the phase line when the feature has a single milestone. Don't list the
issues: the milestone already shows them, so the list can't drift out of date.

## Child issue (one slice)

```markdown
## What to build

The end-to-end behavior this slice makes work, from the user's side. Not a list of
layers.

## Acceptance criteria

- [ ] <observable, checkable result>
- [ ] Tests cover <the behavior>

## Notes

Decisions, assumptions and constraints that apply to this slice only. The shared
ones live in the milestone description.
```

Don't list dependencies in the body: they live in GitHub's dependency field, so they
can't drift out of date. Add a `Blocked by: #<n>` line only when native
dependencies were not available.
