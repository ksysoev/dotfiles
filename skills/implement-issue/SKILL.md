---
name: implement-issue
description: Take a GitHub issue from requirements to a green pull request. Analyzes the issue, plans, implements on a feature branch, runs review-and-fix rounds, checks the feature by hand, opens a PR and fixes CI until it passes. Use when the user gives a GitHub issue URL or number and asks to implement, build or ship it.
argument-hint: <issue-url-or-number> [review-rounds]
arguments: [issue, rounds]
disable-model-invocation: true
allowed-tools: Bash(gh issue view *) Bash(gh pr view *) Bash(gh pr checks *) Bash(timeout -k 10s * gh pr checks *) Bash(gtimeout -k 10s * gh pr checks *) Bash(gh run view *) Bash(gh run list *) Bash(gh issue create *) Bash(gh label list *) Bash(gh label create *) Bash(git status *) Bash(git diff *) Bash(git log *) Bash(git fetch *) Bash(git rev-parse *)
---

# Implement a GitHub issue end to end

Issue: `$issue`. Review rounds: `$rounds` (if it is empty, pick it yourself from
the size of the change; see "Choosing the number of review rounds"). Claude Code
fills both in; in another agent, take them from the message that started this skill.

You own this issue until there is an open, green pull request for it. Work through
the phases in order and keep a todo list with one item per phase. Don't stop
between phases to ask permission. Stop only at the checkpoints marked **Ask**, or
when you are blocked.

## Ground rules

- **The repo's instructions come first.** This skill says *what* to do. The project
  says *how*: build, test, lint, format, commit style, branch naming and how to run
  the app. That lives in `CLAUDE.md`, `AGENTS.md`, `CONTRIBUTING.md`, `.github/`
  (PR template, CI workflows), task runner files (`Makefile`, `justfile`,
  `package.json` scripts...) and recent commits. Where the repo says nothing, copy
  what the existing code and git history already do.
- **The issue defines the scope.** Anything the issue doesn't ask for is out of scope:
  refactors, renames, unrelated fixes. If it is a real problem, write it down in
  `follow-ups.md` instead; Phase 7 files it as a GitHub issue.
- **Evidence over assertion.** Never say something works without running the check
  that proves it. Report failures with their output.
- **Never** merge the PR, force-push to the default branch, skip hooks (`--no-verify`)
  or disable, delete or weaken a test or check to get green. If a check looks wrong,
  say why and **Ask**.
- **Don't destroy local work.** If the working tree has changes you didn't make,
  **Ask** before you stash, reset or switch branches.

## Time limits on blocking commands

A hung command stalls the session, and under work-backlog nobody is watching.
So every command that may block runs under an explicit time limit, in the main
context and in every subagent: project checks (build, test, lint, format), local
reproductions and scratch runs, apps, servers and tmux sessions started for manual
testing, and the Phase 8 CI wait.

- **Wrapper:** `timeout -k 10s <limit> <cmd>`, e.g. `timeout -k 10s 10m make test`.
  If `timeout` is missing, use `gtimeout` (GNU coreutils). If neither exists, use the
  shell tool's own timeout (in Claude Code, the Bash tool's `timeout` parameter, 10
  min at most, foreground only) and note that in `log.md`. Then nothing bounds a
  background run: keep runs in the foreground, and replace the CI `--watch` with a
  `gh pr checks <pr>` call every few minutes until the CI wait limit.
- **The agent's command timeout:** in Claude Code, the Bash tool caps foreground
  commands at 10 min. For a limit up to about 8 min, run in the foreground with
  the tool's timeout a little above the limit (e.g. limit + 1 min), so the wrapper
  fires first. For a longer limit
  (a 10 min suite, the CI wait), run the wrapped command with `run_in_background`:
  the wrapper bounds it and you are notified when it exits. Wait for that
  notification and take the exit code from it; don't report or move on while the
  check is still running, and don't edit the files it is checking meanwhile. The
  wrapper also kills
  the process it started, which the Bash tool's timeout does not. In another
  agent, use its own way to run a command in the background and be told when it
  exits. If it has none, keep runs in the foreground within its command timeout,
  split a long suite into parts that fit, and poll CI with `gh pr checks <pr>` as
  above. A step that can't be split to fit is not run: report it as "not run:
  exceeds the command timeout".
- **Exit codes:** 124 (or 137, after the `-k` kill) means "timed out". Any other
  non-zero code is a normal failure. In a pipeline, `$?` is the last command's
  code, so cut output with `(set -o pipefail; timeout ... <cmd> 2>&1 | tail -20);
  echo "exit=$?"` (works in bash and zsh).
- **Limits:** each command's limit is in `brief.md`, next to the command. The
  Explorer proposes them; without a better hint, use 10 min for a full test suite or
  build, and a few minutes for a single test or lint.
- **On a timeout:** report it as a failure, "timed out after <limit>", never as a
  pass or "still running". Narrow it down (run verbose, or package by package, file
  by file) to find the hanging test or step, then fix the cause. Raise the limit
  only once, and only if the output shows the run was progressing steadily (slow,
  not stuck); write the new limit and the reason in `log.md`. Never skip, weaken or
  delete a test to get past a timeout. The one exception is the Phase 8 CI wait:
  its timeout means CI is still running, and Phase 8 says what to do.

## Context strategy: coordinate, delegate the noisy work

This workflow is long. Keep the main context for what only it can do: talking
to the user, decisions about scope and design, and the gates between phases.
Hand self-contained, noisy steps to subagents, and take back only short
reports. The brief for each subagent is in [subagent-briefs.md](subagent-briefs.md).
Read that file the first time you delegate. This skill's files are in its folder
(in Claude Code, `${CLAUDE_SKILL_DIR}`; elsewhere, the folder this SKILL.md was
loaded from); use its absolute path wherever a brief says `<skill dir>`.

| Step | Where it runs | Why |
|---|---|---|
| Talking to the user, scope and design decisions, triage verdicts | main | needs the user and the whole picture |
| Code exploration | read-only subagent (in Claude Code, `Explore`) | many file reads, small summary |
| Implementation and fixes | implementer subagent | edits plus check output; result is a diff |
| Review | `code-review` skill or reviewer subagent | a fresh context is the point |
| Checking review findings | read-only subagent | reading code to confirm or refute claims |
| Manual verification | tester subagent | tmux captures and app logs are very verbose |
| CI failure diagnosis | subagent | CI logs are long |
| git, filing follow-ups, `gh pr create`, quick status checks | main | small output, needs the decisions |

Rules for delegating:
- **Pass notes through files, not through long prompts.** Keep the shared state in a
  notes directory outside the work tree, `NOTES`. Where it is depends on the session:
  - **Background worktree session with a job dir** (Claude Code only; e.g. one
    started by `claude --bg --worktree`, as work-backlog does): `$CLAUDE_JOB_DIR` is
    set and you are in a linked worktree. `NOTES` is
    `$CLAUDE_JOB_DIR/tmp/implement-issue/<issue-number>`. Worktree isolation refuses
    writes to the main checkout, its `.git` included, so the notes can't go there.
    work-backlog looks for them in this place.
  - **Otherwise** (the main checkout, or no `$CLAUDE_JOB_DIR`): `NOTES` is
    `<git-common-dir>/implement-issue/<issue-number>`. It is inside `.git`, so it is
    never committed. This is the only place for a session without a job dir. If
    creating this directory or writing a notes file in it is refused (e.g. an
    isolated `claude --worktree` session without `--bg`), stop before any other work
    and tell the user, in one message, that notes can't be kept in this session and
    to run implement-issue from the main checkout, or, in Claude Code, as a
    background worktree session (`claude --bg --worktree`), which has a job dir.
    In Codex, whose sandbox keeps `.git` read-only in the main checkout too, point
    them instead to the dotfiles README's Codex note ("Codex: make the notes dir
    writable", at the end of its Skills section). Never write the notes anywhere
    else.

  To tell them apart, run plain, separate commands: `echo "$CLAUDE_JOB_DIR"` (empty
  means no job dir; if it is empty but the system prompt names a job dir, use that
  absolute path), `git rev-parse --path-format=absolute --git-dir` and
  `git rev-parse --path-format=absolute --git-common-dir` (they differ in a linked
  worktree). Then write the resulting absolute path into every command and tool call
  that uses `NOTES`. Claude Code's worktree isolation refuses `$(git rev-parse …)`
  inside a compound command and `cd <notes> && cat > file <<EOF`: create the
  directory with a plain `mkdir -p` and write the notes files with the file-writing
  tools (in Claude Code, Write and Edit). Hand subagents the absolute paths, not the
  content.
  - `brief.md`: issue link, goal, acceptance criteria, out of scope, assumptions, and
    the repo's exact build/test/lint/run commands, each with its time limit (see
    "Time limits on blocking commands").
  - `plan.md`: the implementation plan.
  - `log.md`: what each phase did, one short entry per phase or review round:
    findings and verdicts, manual checks and what you saw, CI fixes. Start each entry
    with the phase it belongs to (`Phase 4: implement`, `Review round 2`, `Manual
    verification`, `PR`, `CI`), as a heading or a `- ` line: work-backlog reads the
    phase from the last entry.
  - `follow-ups.md`: real out-of-scope problems found along the way, one `##` entry
    each: a title naming the concern, the problem, where it is (module or function)
    and why it is out of scope. Only real problems: not speculative ideas, and not
    what the issue deliberately leaves out. Phase 7 files each entry as an issue.
- **One writer at a time.** Only one subagent edits the working tree at a time.
  Read-only subagents may run in parallel.
- **Bounded reports.** Every brief asks for a short structured report (under ~40 lines):
  what changed, the commands run and their exit codes, problems. No raw logs or full diffs.
- **Check, don't trust.** After a subagent that edits code, look at `git status` and
  `git diff --stat` yourself, and run the project's checks under their limits with
  output cut to the result (e.g.
  `timeout -k 10s <limit> <check> >/dev/null 2>&1; echo "exit=$?"`, or the
  `pipefail` + `tail -20` form from "Time limits on blocking commands" when it
  fails; exit 124 or 137 means it timed out). A summary is not evidence; an exit
  code is.
- **Don't delegate what is cheap.** A one-line fix or a single command is faster done
  directly than briefed.
- **No subagents?** If the agent can't start subagents, run each step inline from
  its brief, one at a time, and keep only its short report in `log.md`. The review
  needs a fresh eye: review from `git diff origin/<default-branch>...HEAD`, `brief.md` and
  the repo's instructions only, as the Reviewer brief says, judging the code as written and not by the plan's
  intent. Check findings by reopening the code, not from memory.

## Phase 1: Start from a fresh default branch

1. `git status`. If the tree is dirty, **Ask** (see ground rules).
2. Find the default branch (`gh repo view --json defaultBranchRef -q .defaultBranchRef.name`),
   check it out and fast-forward it from the remote (`git pull --ff-only`).
   **In a linked worktree** (`git rev-parse --git-dir` differs from
   `git rev-parse --git-common-dir`, e.g. a session started by work-backlog),
   the default branch is usually checked out in the main checkout, so don't check it
   out. Run `git fetch origin <default-branch>` instead, and in Phase 4 create the
   feature branch from `origin/<default-branch>`.
3. If the issue lives in a different repo than the current directory, **Ask**.
4. Work out `NOTES` (see "Pass notes through files") and create it:
   `mkdir -p <absolute notes path>`. If that is refused, stop here, before any code
   is touched, as that rule says: tell the user to run from the main checkout or,
   in Claude Code, with `claude --bg --worktree` (in Codex, instead, to see the
   README's Codex note), and don't choose another directory.

## Phase 2: Understand the requirements

1. Read the whole issue, comments included, in the main context:
   `gh issue view <issue> --comments`. It is the source of truth and usually short.
   Open linked issues or PRs only when the issue depends on them.
2. Start a read-only exploration subagent (brief: *Explorer*). It finds the code
   the change touches, the closest existing feature to copy, its tests and docs,
   and the repo's commands for checking and running the project, each with a
   proposed time limit.
3. Write `brief.md`: goal (one or two sentences), acceptance criteria (concrete and
   checkable; mark the ones you inferred), out of scope, assumptions, open questions,
   and the check/run commands, each with its time limit (e.g.
   `` `make test` — 10m ``). A real problem that the exploration turned up outside
   the issue's scope goes into `follow-ups.md`.
4. **Ask** only when an open question would change the design or the user-facing
   behavior and neither the issue nor the code answers it. Ask everything in one go,
   each question with your recommended answer. For small ambiguities, pick the
   conventional option, record it as an assumption and keep going.

## Phase 3: Plan

Write `plan.md`: the files to change, the approach, how each acceptance criterion
will be proven (which tests, which manual check) and the risks. Make it concrete
enough that an implementer starting from zero can follow it without guessing.
Prefer the smallest change that meets the criteria and fits the existing design.
If the issue is too big for one reviewable PR, propose a split and **Ask**.
Real problems you notice while planning that the issue doesn't ask you to fix go
into `follow-ups.md`.

End the plan with the size of the change and the review rounds it gets (see below).

Show the plan to the user, then continue unless they stop you.

### Choosing the number of review rounds

If the user passed `rounds`, use it and skip this. Otherwise pick the budget from
how big and risky the change is:

| Size | Typical change | Max rounds |
|---|---|---|
| Small | Small bug fix or small feature: one area, a few files, roughly under ~150 changed lines, no new design | 1 |
| Medium | A feature or fix across several files or modules, or with a new design decision | 2 |
| Large | A big feature with a lot of code (roughly 500+ changed lines or many modules), or any change to risky code: concurrency, security, auth, persistence, migrations, public APIs | 3 |

- Never go above 3 unless the user asks.
- When in doubt between two sizes, pick the larger one. Rounds stop early anyway
  when they find nothing.
- Write the size, the budget and a one-line reason in `plan.md`.
- After Phase 4, check the real size with `git diff --stat origin/<default-branch>...HEAD`.
  If it turned out clearly bigger or smaller than planned, change the budget and
  note why in `log.md`.

## Phase 4: Implement

1. Create a feature branch from the updated default branch (`origin/<default-branch>`
   in a linked worktree), in the main context. Use
   the repo's naming convention; if there is none, use `<type>/<issue-number>-<slug>`,
   e.g. `feat/61-split-view`.
2. Start an implementer subagent (brief: *Implementer*) with `brief.md` and `plan.md`.
   It writes the code and tests, updates docs if the behavior changed, and runs
   the checks until they pass. It does not commit.
3. Check its work (see "Check, don't trust"). If it reported a deviation from the
   plan, decide whether it's acceptable. If the work is incomplete, start it again
   with the specific gap.
4. Commit in logical units with messages in the repo's style, mentioning the issue
   where the repo does that. Push (`git push -u origin <branch>`). Append to `log.md`.

## Phase 5: Review rounds

Repeat up to the round budget: `rounds` if the user gave it, otherwise the budget
from `plan.md` (see "Choosing the number of review rounds"). Stop early when a round
finds nothing that is both valid and in scope. If the last allowed round still finds
valid in-scope problems, fix them, but don't start another round on your own. Say in
the final report that the budget ran out.

1. **Review.** If a `code-review` skill or command is available, run it on the
   current changes. Otherwise start a reviewer subagent (brief: *Reviewer*).
   Every review diff uses `origin/<default-branch>` as its base: in a linked
   worktree the local default branch may be behind, and then its diff also shows
   upstream commits this branch never touched. If the `code-review` tool accepts a
   base, give it `origin/<default-branch>`. If it picks its own, keep only findings
   in files that `git diff --stat origin/<default-branch>...HEAD` lists.
2. **Check the findings.** Start a read-only subagent (brief: *Finding checker*)
   with the findings and `brief.md`. It opens the code, tests each claim, and
   suggests one of:
   - **Valid, in scope**: a real problem in code this branch adds or changes, or one
     that blocks an acceptance criterion. Fix it.
   - **Valid, out of scope**: real, but it was there before or the issue doesn't ask
     for it. Add it to `follow-ups.md`.
   - **Invalid**: wrong, already handled or speculative, with a one-line reason.
   If there are only one or two findings, check them yourself instead.
3. **Decide** in the main context. The checker suggests; you decide, using the scope
   in `brief.md`. Look at the code yourself only where a verdict seems doubtful.
   Record each finding and its verdict in `log.md`.
4. **Fix** the valid in-scope findings: write the fix list into `log.md` and start
   the implementer with it (brief: *Implementer*, fix mode). Ask for a regression
   test where it makes sense.
5. **Check, commit and push** the fixes, with messages that say what was fixed.

## Phase 6: Manual verification

Tests prove the code; now prove the feature. Start a tester subagent
(brief: *Manual tester*) with `brief.md`. It runs the real app the way a user would,
walks through every acceptance criterion and the important edge cases, and reports
pass or fail for each criterion with short evidence. If the project documents how
to run it (a `run` or `verify` skill, CLAUDE.md, README), the tester does that. If
not, [manual-testing.md](manual-testing.md) explains how to drive CLIs, TUIs,
editors and servers, including with tmux.

The tester reports and does not fix. For each failure: send it to the implementer,
check, commit, push, and test again. Record the results in `log.md`.

If the feature can't be run here (it needs credentials, hardware or a deployed
service), say so plainly and describe what a human should check.

## Phase 7: Open the pull request

1. Make sure the branch is pushed and up to date with the default branch. If the
   default branch has moved and it conflicts, rebase or merge as the repo prefers,
   then check again.
2. **File the follow-ups.** The work is committed, the PR doesn't exist yet. If
   `follow-ups.md` is missing or empty, file nothing and go on. Skip entries that
   already have an issue number (filed by an earlier attempt). Otherwise, for the
   source issue `<n>`:
   - Get its milestone: `gh issue view <n> --json milestone -q '.milestone.title // ""'`.
     Empty means none.
   - Make sure the labels exist: `gh label list --limit 1000 --json name -q '.[].name'`,
     then for each of `follow-up` and `needs-triage` that's missing,
     `gh label create follow-up --color c5def5 --description "Found while working on another issue"`
     or `gh label create needs-triage --color fbca04 --description "Not triaged yet"`.
     An "already exists" error is fine: another worker created it first.
   - For each entry, write its body to `$NOTES/follow-up-<k>.md`:

     ```markdown
     <the problem>

     **Where:** <module or function>
     **Why it's out of scope:** <reason>

     Follow-up from #<n>

     <!-- follow-up-of: #<n> -->
     ```

     and file it: `gh issue create --title "<title naming the concern>" --body-file
     <notes-dir>/follow-up-<k>.md --label follow-up --label needs-triage`, plus
     `--milestone "<milestone>"` only when the source issue has one. Write the notes
     directory as its absolute path, not `$NOTES`: shell variables don't carry over
     between commands, and a `NOTES=...;` prefix makes the command need a permission
     prompt.
   - Note each new issue number next to its entry in `follow-ups.md`, and add a
     `- PR: follow-ups filed: #a, #b` line to `log.md`. If filing one fails, keep
     it as plain text in the PR's Follow-ups section and say so in the report.

   Don't search for duplicates: triage in work-backlog does that, and outside it
   the follow-ups wait in `needs-triage` for the user.
3. Open the PR with `gh pr create`, written from `brief.md`, `plan.md` and `log.md`.
   Fill the repo's PR template if there is one. Otherwise include:
   - **Summary**: what changed and why, in a few sentences.
   - `Closes #<issue>` (or the repo's linking convention).
   - **Implementation notes**: the approach and the assumptions you made.
   - **Testing**: the automated checks and manual steps, with what you saw.
   - **Review**: a short summary of the review rounds (how many ran out of the budget, and why that budget).
   - **Follow-ups**: the issues filed in step 2, one line each (`- #31: <title>`), so
     GitHub links them both ways, plus any entry that failed to file, as plain text.
     Leave the section out when `follow-ups.md` has no entries.
   Use a draft PR only if the repo or the user asks for one.

## Phase 8: Get CI green

1. Wait for the checks in the background, so the output stays out of the context
   until it finishes, under the CI wait limit:
   `timeout -k 10s <ci-limit> gh pr checks <pr> --watch`. The limit is the longest
   `timeout-minutes` in the repo's CI workflows (`.github/workflows/`) plus a margin
   of about 10 min, if every job sets one; otherwise 30 min. Every wait after a
   push uses the same limit.
   If the wait times out (exit 124 or 137), check once more with `gh pr checks <pr>`
   (no `--watch`; it exits 8 while checks are pending and 1 if any failed).
   If CI has finished, or any check has already failed, carry on with step 2 for the
   failures. Only if nothing has failed and checks are still running, stop waiting:
   finish with `ci=pending` on the `result.md` status line and say in the report
   that CI was still running when the limit ran out.
2. For each failed run, start a CI-fixer subagent (brief: *CI fixer*) with the run ID
   and `brief.md`. It reads the failed logs, finds the root cause, reproduces it
   locally if it can, and either fixes it (if the cause is in this branch) or reports
   it as unrelated, with evidence.
3. Check its fix, commit, push and wait again. For a failure that has nothing to do
   with this change, make sure the evidence is convincing. For a suspected flake,
   re-run once (`gh run rerun <run-id> --failed`); don't "fix" it in this PR.
4. After three fix attempts for the same failure, stop and **Ask**.

## Finish

Report to the user briefly:
- The PR link and its CI status.
- How each acceptance criterion is met and proven.
- The review budget chosen and why, then what the rounds found, fixed and rejected.
- What manual verification showed.
- Assumptions, the follow-up issues filed and anything you couldn't verify.

As the very last step, write the same report to `$NOTES/result.md`, whose first
line is exactly one of these, so a caller such as work-backlog can read the outcome:

- `status: pr-open <pr-url> ci=<green|red|pending>`
- `status: stopped <one-line reason>` (blocked, needs a decision, or split proposed)
- `status: failed <one-line reason>`

The second line lists the follow-up issues filed in Phase 7, as
`follow-ups: #31,#32`, or `follow-ups: -` when none were filed. Then the report.
A run that stops or fails before Phase 7 files nothing: list the entries of
`follow-ups.md` in the report instead, so they aren't lost.

Write it only once you are done. Don't write it while the background CI wait is
still running. `ci=pending` is only for a wait that ran out of its limit (Phase 8).

The notes directory can stay. It is local, never committed, and useful if the PR
needs more work later.
