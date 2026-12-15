---
name: plan-refactor
description: Find real, evidenced code-health problems and plan them into contract-safe GitHub issues. Ranks the repo (or a path) by hotspots, runs read-only analysis subagents in parallel for maintainability, abstractions, stability, performance and depth (shallow modules that would be better as one deep module), keeps only the findings an independent verifier subagent confirms, lets the user pick, designs the interface of each picked depth finding with parallel design subagents for the user to choose from, and plans the picked ones with the plan-feature skill's rules into issues labelled `refactor` that keep the public contract. Use when the user asks to find refactorings, tech debt or code-health problems, or to plan a refactor.
argument-hint: "[path] [--focus maintainability,abstractions,stability,performance,depth]"
disable-model-invocation: true
allowed-tools: Bash(gh issue view *) Bash(gh issue list *) Bash(gh label list *) Bash(gh repo view *) Bash(git status *) Bash(git log *) Bash(git show *) Bash(git ls-files *) Bash(git remote -v) Bash(git rev-parse *) Agent Read Grep Glob AskUserQuestion
---

# Plan refactorings from the state of the code

Arguments: `$ARGUMENTS` (Claude Code fills this in; in another agent, take them from
the message that started this skill)

The plan-feature skill starts from requirements. This skill starts from the code: it
finds the problems that cost the project something today, proves each one, and
plans the ones the user picks into GitHub issues that the implement-issue skill and
work-backlog (Claude Code only) can pick up cold. Asked ad hoc, an agent pads its
list with style nits, guessed speedups and abstractions nobody needs. Here every
finding needs evidence, and an independent verifier tries to refute it first.

It is plan-feature with the code's state as input. Its rules apply here and are
not repeated: read [plan-feature](../plan-feature/SKILL.md) and its
[issue templates](../plan-feature/issue-templates.md) (in the plan-feature skill's
folder, next to this one) before Phase 1: its ground rules and dialog rules apply
from the start. This file says only what differs. Like plan-feature, it plans and
doesn't build: write no code and change no files in the work tree.

## Ground rules

- plan-feature's ground rules all hold: facts are your job and decisions the
  user's, the repo's conventions come first, no silent assumptions, the project's
  words, every Ask goes through the dialog (the question tool, in Claude Code
  `AskUserQuestion`, or plain text where the agent has none), and subagents run
  inline where the agent has none.
- **Nothing is written to GitHub or the work tree without approval of the full
  drafts**: every issue, milestone and label.
- **Analysis and verification are read-only.** The subagents only read, and so do
  you until the drafts are approved, except for the notes in `$NOTES` (inside
  `.git`). In Claude Code, `allowed-tools` pre-approves only reads, so each write,
  and each tool install, goes through the user's normal permission flow.
- **Git reads stay reads.** Never pass `--output`, `-O`/`--open-files-in-pager` or
  any other flag that writes a file or runs a command, and never run `git remote`
  (beyond `-v`) or `git config` changes. Search code with the agent's search tool
  (in Claude Code, Grep; `git grep` isn't pre-approved there, so it prompts). The
  briefs say the same.
- **Use the file tools.** Read and search with the agent's file tools (in Claude
  Code, Read, Grep and Glob), not `cat`, `grep` or shell loops: in Claude Code those
  prompt, and the reads don't need to. Writing the notes prompts once per file;
  that is expected.
- **The public contract is fixed.** No drafted issue breaks it. A fix that would is
  planned as expand-contract, or reported as *needs a breaking change* with no issue.
- **No quota.** Zero findings is a valid result. Never pad the list, and never show
  near-misses.

Keep notes in
`NOTES="$(git rev-parse --git-common-dir)/plan-refactor/<run id, e.g. 2026-12-05-1430>"`
(inside `.git`, never committed): `scope.md` (arguments, exclusions, existing
issues), `contract.md`, `hotspots.md`, `candidates/<dimension>.md` (the analysts'
reports), `verify/<id>.md` (the verdicts), `findings.md` (the confirmed ones),
`designs/<id>-<frame, minimal, flexible, common-caller, ports-adapters or
hybrid>.md` (a depth finding's interface designs), `decisions.md` (as in
plan-feature), and the drafts in `issues/NN-<slug>.md` and
`milestones/<slug>.md`. They survive context compaction and let you publish with
`--body-file`.

Create `NOTES` (`mkdir -p <absolute notes path>`) before any other step. If that
fails (the sandbox refuses it, or the user declines the write), stop there and tell
the user, in one message, that the notes can't be kept in this session and why. In
Codex, whose sandbox keeps `.git` read-only, point them to the dotfiles README's Codex
note ("Codex: make the notes dir writable", at the end of its Skills section). Never
write the notes anywhere else.

## Phase 1: Scope

1. **Arguments.** An optional path or package, and `--focus` with a comma list of
   dimensions: `maintainability`, `abstractions`, `stability`, `performance`,
   `depth`, or their short names `maint`, `abstr`, `stab`, `perf`, `depth`.
   Default: the whole repo and all five. Resolve a package or module name to its
   directory first (a Go import path, a dotted Python module, a crate). The path
   must hold tracked files (`git ls-files <path>`); if it doesn't, or a dimension
   name is unknown, say so with the valid names and stop.
2. **Repo.** `gh repo view --json nameWithOwner,hasIssuesEnabled`. A fork, a repo
   that isn't the user's, or disabled issues: **Ask** where to file, as in
   plan-feature Phase 1. With no GitHub remote, **Ask** too: never search the
   user's account for a repo to file in.
3. **Exclusions.** Leave out of every count and every analysis:
   - generated files: a `Code generated ... DO NOT EDIT` header (or the
     ecosystem's equivalent), or `linguist-generated` in `.gitattributes`;
   - vendored code: `vendor/`, `node_modules/`, `third_party/`, and
     `linguist-vendored` paths;
   - lock files (`go.sum`, `package-lock.json`, `yarn.lock`, `pnpm-lock.yaml`,
     `Cargo.lock`, `poetry.lock` and the like);
   - bulk-reformat commits: the ones in `.git-blame-ignore-revs`, commits whose
     message says format, gofmt, prettier, black, lint or reformat, and commits
     that touch many files with mostly whitespace changes (`git log --shortstat`
     against `git log -w --shortstat`).

   Write them to `scope.md`, the bulk-reformat commits as a list of full SHAs.
4. **Existing work.** `gh label list --search refactor`, then, if the label exists,
   `gh issue list --state open --label refactor --limit 1000 --json number,title,body`,
   and `gh issue list --state open --limit 1000 --json number,title,labels` for
   overlaps under other labels. Save both lists to `scope.md`: findings they already
   cover are rejected as duplicates.

## Phase 2: Tools and hotspots

Detect the ecosystems from their manifest files (`go.mod`, `Cargo.toml`,
`package.json`, `pyproject.toml`, `pom.xml`, `build.gradle`, `*.csproj`). Then check
which tools are on `PATH` (`command -v`) or already set up in the repo:

- a complexity counter: `scc`, `gocyclo` or `gocognit`, `lizard`, `radon`;
- the contract checker: Go apidiff or gorelease, Rust cargo-semver-checks or
  cargo-public-api, TS API Extractor, Java japicmp or revapi, Python griffe, .NET
  ApiCompat;
- the dimension tools: the race detector, vet or the configured linters, a cycle
  detector.

If nothing useful is missing, skip the dialog. Otherwise **Ask** once, before the
analysis, in one dialog of at most 4 multi-select questions, split by kind
(complexity, contract check, dimension tools) or by ecosystem. Each question has at
most 3 tools plus a "Skip, use the fallbacks" option; when more are missing, offer
the most useful. Each tool option has its exact install command in the description
(for example `go install golang.org/x/exp/cmd/apidiff@latest`, `brew install scc`,
`cargo install cargo-semver-checks`, `pipx install griffe`). Install only global or
user-level tools: never edit the repo's manifests or lock files. Each install goes
through the normal permission flow.

On a decline, or a failed install, fall back: git history plus lines of code or
indentation for complexity. The issues then name the missing contract checker as
their gate, with a manual gate until it exists (for example, a diff of the exported
symbol list before and after). Note the tools and fallbacks in `scope.md`.

**Hotspots.** Now that the tools are settled, over the last 12 months, inside the
path when there is one:

- change frequency: `git log --since=12.months --format='--%H' --name-only --
  <path>`, counted per file;
- complexity: the complexity tool's number when there is one, otherwise lines of
  code (`git ls-files` and the files) or indentation depth;
- hotspot score: change frequency × complexity;
- bug-fix density: `git log --since=12.months -i -E
  --grep='(^|[^[:alnum:]])(fix(es|ed)?|bug|regression|revert)([^[:alnum:]]|$)'
  --format='--%H' --name-only -- <path>` (whole words, so not "prefix" or
  "debug"), counted per file. When the repo has a bug label (`gh label list`), add
  the commits that reference a closed bug issue: list them with `gh issue list
  --state closed --label bug --limit 1000 --json number`, then count the commits
  whose message has `#<n>` for one of those numbers. Without a bug label, only the
  message grep counts;
- change coupling: from the change-frequency output, the pairs of files that
  changed together in at least 50% of their commits (shared commits over the
  average of the two counts), with at least 10 shared commits. Coupling across
  modules matters most.

Every count skips the bulk-reformat commits: drop each `--<SHA>` block whose SHA is
in `scope.md`'s list, and the excluded files. Counting needs a pipe (`| sort | uniq
-c`) or reading the output yourself. A pipe isn't pre-approved, so it costs a
permission prompt; that's fine, it only reads. With short history (under about 100
commits in the window, or a repo younger than 12 months), use the whole history and
lower the coupling minimum to 5 shared commits; note it in `scope.md`. Write the
top 15 to 30 files, ranked, with their numbers, to `hotspots.md`.

## Phase 3: Public contract

Before any analysis, write down what callers can depend on, in `contract.md`:

- the exported API of the package or library;
- CLI flags and exit codes, config keys, environment variables, file and wire
  formats, and error types;
- observable behavior (Hyrum's law): output formats, ordering, defaults.

Read it from the repo: the exported symbols, `--help` text, README, `docs/`, and
the published schemas. End with the contract gate: the checker command from
Phase 2, or the manual check. Do it yourself in a small repo; in a large one, start
one read-only subagent for it (in Claude Code, `Explore`). The analysts and
verifiers get `contract.md`.

In Claude Code, in Phases 4 and 5 and in Phase 7's design step, start each
`Explore` subagent with `model` set to your own model: Explore can default to a
smaller one, and the verdicts and designs need the strongest reasoning. Elsewhere,
if the agent lets you pick a subagent's model, pick the strongest.

## Phase 4: Analyze

1. Start one read-only subagent (in Claude Code, `Explore`) per dimension in
   focus, all in parallel (at most 5, one per dimension), each with a fresh context
   and the brief in [analysis-brief.md](analysis-brief.md) (in this skill's
   folder) as its whole prompt. Fill in the placeholders: `<owner/repo>`, the
   dimension, the scope, `hotspots.md`, `contract.md`, the exclusions, the tools
   available, the existing issues, and the time limits. Keep the shared rules and
   that dimension's section only.
2. Save each report to `$NOTES/candidates/<dimension>.md` as it arrives. A report
   that breaks the format, or says it changed something, is a failed analysis: run
   it again once, then report the dimension as not covered.
3. Give every candidate an id by dimension: `M1`, `A1`, `S1`, `P1`, `D1` and so on.

Without subagents, analyze inline one dimension at a time from its brief, and save
each report before you start the next. The briefs' read-only rule covers the work
tree; saving the reports and verdicts to `$NOTES` is still your job.

## Phase 5: Verify

1. Start one verifier per candidate: a read-only subagent (in Claude Code,
   `Explore`) with a fresh context, at most 4 at a time, in batches, with the brief
   in [verify-brief.md](verify-brief.md) (in this skill's folder) as its whole
   prompt. Fill in `<owner/repo>` and the candidate's fields only: id, title,
   location, excerpt, evidence, consequence, fix, contract gate, breaking, size,
   measured and tests around it; plus `contract.md` and the existing issues. Never
   pass the analyst's reasoning, its `covered:` or `dropped:` lists, or other
   candidates.
2. Save each verdict to `$NOTES/verify/<id>.md`. A candidate survives only as
   `confirmed` with a confidence of 80 or more. Anything else is rejected, with its
   reason. A failed verification (broken format, says it changed something) counts
   as rejected, reason `unverified`, never as confirmed.
3. Merge confirmed findings that share a location or root cause across dimensions
   into one: keep the first id, the strongest evidence of each and both dimension
   names, and note the merge.
4. Apply every correction the verifier returns (fix, contract gate, size,
   breaking, measured, tests around it): its value wins over the analyst's. Write
   the survivors to `findings.md`. A confirmed finding with `breaking: yes` is
   *needs a breaking change*.

Without subagents, keep the verifier independent another way. If the agent can,
run each verification in a fresh session given only verify-brief.md, filled in
for that candidate, plus `contract.md` and the existing issues, as in step 1.
Otherwise verify inline: finish Phase 4 and save every report
first. Then take one candidate at a time, from verify-brief.md filled
with only that candidate's fields. Re-read the code at its location from scratch;
don't reopen `candidates/`, the analyst's reasoning or other verdicts. Try to
refute it before you confirm it. Save `verify/<id>.md` before you start the next.
Mark each inline verdict `inline` in its `verify/<id>.md`, and say in the final report
that verification ran inline, without a separate context.

## Phase 6: Overview and pick

Rank the findings by benefit against cost. Print one line each, then the rejected
count with its main reasons:

```
S1 stability       store/save.go  WriteFile error ignored; 9 bug-fix commits in 12 months   S
M2 maintainability api/handler    top hotspot, coupled with store/ in 14 of 18 commits     M
D1 depth           config/*.go    4 shallow loaders, changed together in 9 of 11 commits   M
P1 performance     index.Build    O(n²) over input lines; needs benchmark                  M
A3 abstractions    render.Opts    needs a breaking change: exported struct field           -

Rejected: 11 (5 style or lint-covered, 3 complex but stable, 2 speculative performance, 1 duplicate of #40)
```

Mark *needs benchmark* and *needs a breaking change*. A *needs a breaking change*
finding can't be picked: it goes only to the final report.

**Ask** which findings to plan, with multi-select questions: split the whole list
of pickable findings, in rank order, into dialogs of at most 4 questions, each
question with 2 to 4 options. Balance them across all the dialogs, never 1 alone:
17 findings are 4+4+4+3, then 2 in a follow-up dialog. With exactly one pickable
finding, ask one single-select question: "Plan <id>" or "Don't plan". Each
option's description holds the evidence line and the size. If every question
comes back with nothing selected, or the user says none, none are picked.

Zero findings, none pickable, or none picked: say so plainly, skip the dialog (or
the rest of it) and Phase 7, file nothing, and go to Finish.

## Phase 7: Plan

Plan the picked findings with plan-feature Phases 2 to 5, with these
differences:

- **Design the interface of each picked depth finding first.** A depth finding (a
  `D<n>` id, or a merged finding that names depth) is the only kind that gets
  this step; when none is picked, skip it and start no design subagent. Take the
  picked depth findings one at a time, before grilling and slicing, so
  implement-issue builds a decided interface instead of inventing one:
  1. **Frame** the problem for the user in a few lines, and save it to
     `$NOTES/designs/<id>-frame.md`: what the deep module must hide, the
     constraints its interface must meet (the public contract from `contract.md`,
     and the callers it must serve), and the dependencies behind the seam. Say
     whether any of them cross a seam: I/O, network or external services.
  2. **Design it twice, or more.** Start read-only subagents in parallel, each
     with a fresh context and the brief in
     [design-brief.md](design-brief.md) (in this skill's folder) as its whole
     prompt. Fill in `<owner/repo>`, the finding's fields from `findings.md`, the
     frame and `contract.md`, and keep one constraint section per subagent:
     *minimize the interface*, *maximize flexibility* and *optimize for the most
     common caller*, plus *ports and adapters* only when the frame says a
     dependency crosses a seam. That makes 3 subagents, or 4. Save each report to
     `$NOTES/designs/<id>-<slug>.md`, the slug `minimal`, `flexible`,
     `common-caller` or `ports-adapters`. A report that breaks the format, or
     says it changed something, is a failed design: run it again once, then go on
     without it and say so. With fewer than two designs left there is nothing to
     compare: show the one left, if any, and **Ask** in one single-select question
     whether to plan it (only when there is one), to plan the finding without a
     designed interface (the fix as the verifier left it), or to leave the
     finding out. Then skip to step 5.

     Without subagents, write the designs inline one constraint at a time, each
     saved before the next, without rereading the other designs while you write
     one. The failure rules above still apply to each.
  3. **Show** every design to the user, one after another: its interface, its
     usage example, what it hides, its dependencies and its trade-offs. Then
     compare them by depth (leverage per unit of interface), locality (where
     change and bugs concentrate) and seam placement, and give an opinionated
     recommendation: one design, or a hybrid when parts of several combine well
     (say which part comes from which). Never recommend a design with `breaking:
     expand-contract` or `yes` over one that keeps the contract, and say plainly
     which designs change it. Write a hybrid in the design report format, with
     `design: hybrid` and the strictest `breaking:` value of the designs it
     borrows from, to `$NOTES/designs/<id>-hybrid.md` before you ask.
  4. **Ask** which design to plan, in one single-select question: the
     recommended design (or the hybrid) first, marked (Recommended), then the
     others, each option's description its one-line trade-off and its
     `breaking:` value. With 4 designs and a hybrid, leave out the weakest design,
     but never the only one with `breaking: no`; the user can still name it.
  5. **Record** the choice in `decisions.md`: the design and its file, or
     *without a designed interface*, or *left out*, with the reason. A finding
     left out gets no issue.

  A chosen design's interface shape and the call sites it replaces go into the
  finding's issue (see *Templates*); a finding planned without a designed
  interface is drafted like any other finding. A chosen design with `breaking:
  expand-contract` follows *Breaking fixes* below, and grilling asks whether to
  take that path. A chosen design with `breaking: yes` has no non-breaking path:
  **Ask** whether to pick a design that keeps the contract (only if one is
  left), to plan the verifier's fix without a designed interface, or to leave
  the finding out; left out this way, it goes to Finish as *needs a breaking
  change*, with no issue.
  The rest of this list applies to depth findings as to the others:
  characterization tests first, structural and behavioral changes split, and the
  contract gate in every issue.

- **Grill** only on choices still open, for example which of two fixes, or whether
  to take an expand-contract path. Never on the evidence: the verifier settled it.
  If the user declines the expand-contract path, the finding goes to Finish as
  *needs a breaking change*, with no issue.
- **Slicing:**
  - When the code to change is risky and poorly tested (`tests around it: poor` or
    `none`), characterization tests that pin the current behavior come first, as
    their own issue. It natively blocks the refactor issue.
  - Structural and behavioral changes go in separate issues.
  - Each issue keeps the tests green, fits one reviewable PR, and names its
    contract gate (the checker command, or the manual check) in its acceptance
    criteria.
- **Breaking fixes** are planned as a parallel change (`breaking:
  expand-contract`), like plan-feature's expand-migrate-contract without the
  contract step: add the new API alongside the old one, deprecate the old one,
  migrate the internal callers, and keep the behavior. Removing the old API is out
  of scope. With no non-breaking path, the finding goes to the final
  report as *needs a breaking change* and gets no issue.
- ***Needs benchmark***: the issue's first step adds the benchmark, and its
  acceptance criteria state the improvement to show (for example "`BenchmarkBuild`
  at 10k lines drops by at least half").
- **Milestones:** a finding that needs several issues gets a `Refactor: <theme>`
  milestone, with native blocked-by edges. Findings that each fit one issue get
  none.
- **Templates:** plan-feature's *Single issue* and *Child issue* templates. The
  *Problem* section (or *What to build*'s opening) carries the evidence: the
  location, the excerpt with the commit it was read at, the history numbers or tool
  output, and the consequence. This replaces plan-feature's "no file paths or
  code" check for the evidence only; the solution and criteria still name modules
  and behavior. When the user chose a design for a depth finding, its *Solution*
  (or *What to build*) also holds that interface shape, from its design file in `decisions.md` (types,
  signatures, invariants, ordering and error modes), and the call sites it
  replaces, by path and function, each with what it shrinks to. The interface
  shape is plan-feature's exception for a shape the user decided on; the call
  sites are exempt from its "no file paths" check like the evidence.
- **Labels:** every issue gets `refactor`. If the repo lacks it, the labels
  question offers "Create `refactor`" (Recommended), whatever plan-feature's
  "fewer than 2 fit" rule says, and the printed drafts say it will be created.
  After approval, create it first:
  `gh label create refactor --color c5def5 --description "Code-health work planned by plan-refactor"`.
- **Approval and publishing** exactly as in plan-feature Phases 4 and 5.

## Finish

Report briefly:

- The issues and milestones created, with links, in dependency order, and which
  issues can start now; or that nothing was filed.
- The findings left out as *needs a breaking change*, each with its evidence line.
- The coverage: the dimensions (and any not covered), the hotspots analyzed, the
  tools and fallbacks used, and the rejected count with its main reasons.
- The next step: work-backlog to work the new issues (in Claude Code,
  `/work-backlog`), or the implement-issue skill on one that nothing blocks (in
  Claude Code, `/implement-issue <n>`).
