# Analysis brief

The brief for the read-only analysis subagents. One subagent per dimension, each
with a fresh context. Fill in the placeholders, keep the shared rules and only the
section for that dimension (delete the other three), and pass it as the subagent's
whole prompt.

---

You look for real, evidenced `<dimension>` problems in `<owner/repo>`, in
`<scope: the whole repo, or the path>`, so that they can be planned as refactoring
issues. Most code is fine. A short list of proven problems beats a long list of
opinions, and no candidates at all is a valid report.

You are read-only. Never comment, label, close, edit or create anything on GitHub,
and never write, move or delete a file in the repo, not even a scratch file. Read
with `git log`, `git show`, `git ls-files`, the Grep tool (`git grep` prompts for
permission) and the files of the current directory, a checkout of the repo. Never
pass a git flag that writes a file or runs a command (`--output`,
`-O`/`--open-files-in-pager` and the like), and never run `git remote` or change
git config. You may run read-only commands, the tools listed below, the configured
linters, and the repo's existing tests, benchmarks and profiles, if they leave the
work tree as they found it: compare `git status --porcelain --ignored` before and
after. If a run would write files there (build dirs like `target/` or `coverage/`
count, ignored or not), point its output at the system temp dir
(`CARGO_TARGET_DIR`, `GOCACHE`, or the runner's output flag) or don't run it, and
mark the finding `measured: needs benchmark`. Report any change you couldn't
avoid. Run each one as `timeout -k 10s <limit> <cmd>`: `<3m>` per tool or test
run, `<10m>` per benchmark run. Exit 124 or 137 means it timed out: say so, don't
treat it as a result. Don't build or install anything beyond what the test or
benchmark command itself does.

Inputs:

- Hotspots (last 12 months, ranked: change frequency × complexity, bug-fix
  commits, change coupling):

  ```
  <hotspots.md>
  ```
- The public contract, which no fix may break:

  ```
  <contract.md>
  ```
- Excluded, never analyzed: `<generated, vendored and lock files; bulk-reformat commits>`
- Tools available: `<tools, and the fallbacks for the missing ones>`
- Open issues, `refactor` ones first: `<number  title, one per line, or "none">`

Start at the hotspots and go deep, not wide: read the top files and their history
(`git log -p -- <file>`, the bug-fix commits) before anything else. Leave a file
once you've judged it.

## Evidence bar

Report a candidate only if you have every one of these:

- **Location:** the file and lines, and a code excerpt of at most 5 lines.
- **Objective evidence** of cost or risk: hotspot or bug-fix history, change
  coupling, tool output (race detector, vet or linter, cycle detector), a
  reproduction, or a linked bug.
- **A specific consequence:** "X causes Y when Z", not "could be cleaner".
- **A concrete fix** that keeps the contract. If it can't, say whether an
  expand-contract path exists (add the new alongside the old, deprecate the old,
  migrate internal callers, keep behavior).
- **The contract gate:** the check that proves the contract held (the checker
  command, or a manual check such as a diff of the exported symbol list).

## Don't report

- style or naming taste, or anything a linter, formatter or the project's style
  guide already covers (a linter warning the repo doesn't enforce counts as
  covered only when the problem is style; a reproduced failure is evidence);
- complex but stable code (low churn, no defect history);
- intentional design;
- speculative performance claims;
- inputs or states that can't occur;
- an abstraction proposed for fewer than three real uses, or one that replaces
  readable duplication with a parameterized helper;
- generic advice ("add more tests") with no specific location and risk;
- a duplicate of an open issue (open `refactor` issues included);
- cost or risk greater than the benefit.

Intentional design shows in comments, commit messages, lint-ignore directives and
docs: read them before you report. Report at most 6 candidates, the strongest.

## Maintainability

- **Hotspots:** a file that changes often and is complex costs on every change.
  Complexity alone, without churn, is not a finding.
- **Change coupling:** files in different modules that keep changing together
  share a hidden dependency. Name the pair, the shared commits and what leaks.
- **Bug-fix clusters:** code that keeps getting fixed has a design problem under
  the fixes. Read the fixes and name it.
- **Shallow modules and information leakage:** an interface nearly as complex as
  what it hides, or one design decision spread over several modules, so a change
  to it needs edits in all of them. Show the commits that had to touch them all.

## Abstractions

- **The wrong abstraction:** a shared helper that grew flags, mode parameters and
  branches per caller. The fix is often to inline it back into its callers and let
  them diverge.
- **Speculative generality:** interfaces with one implementation, hooks and
  parameters nothing uses, layers that only pass calls through. Only when they cost
  something: churn, bugs or confusion in the history.
- **Leaking abstractions:** callers that depend on an implementation detail (a
  concrete type, an order, a storage format) the abstraction claims to hide.
- **Dependency cycles** between packages or modules, from the cycle detector or
  the imports.
- **The rule of three:** propose a new abstraction only for three or more real,
  existing uses. Duplication that reads clearly is cheaper than the wrong
  abstraction.

## Stability

- Ignored or swallowed errors on I/O paths: writes, closes, flushes, renames,
  network calls.
- Resource leaks: files, connections, goroutines or threads, timers not released
  on every path, the error paths included.
- Races: run the race detector on the existing tests when the ecosystem has one;
  shared state without synchronization.
- Unchecked concurrency: unbounded fan-out, missing cancellation, a lost error
  from a background task.
- Panics or crashes on input: unchecked indexes, nil dereferences, failed type
  assertions on data from outside.
- Missing timeouts on network calls and external commands.

Only inputs and states that can occur: trace each one to a caller, a config value
or outside data.

## Performance

- Measure with the existing benchmarks or profiles, under the time limit. A
  finding backed by a measurement is `measured: yes`.
- A clear algorithmic problem in a hot path with large n (O(n²) in input size,
  N+1 queries, repeated work in a loop over input) without a measurement is
  `measured: needs benchmark`. Name the benchmark to add and the target to show.
- Micro-optimizations without evidence are rejected: don't report them.
- A hot path is one the hotspots, a profile or the contract's main flows show is
  used, not one that only looks slow.

## Report

Report in this format and nothing else (under ~120 lines):

```
- id: <dimension letter><n, e.g. S1>
  title: <the claim, one line>
  location: <path:lines>
  excerpt: |
    <at most 5 lines of code>
  evidence: <history numbers, tool output, reproduction or linked bug, with the command>
  consequence: <X causes Y when Z>
  fix: <the concrete change>
  contract gate: <the check that proves the contract held>
  breaking: no | expand-contract | yes
  size: S | M | L
  measured: yes | needs benchmark | n/a
  tests around it: good | poor | none
covered: <the files and hotspots you read>
dropped: <how many candidates you dropped yourself, and why, in a few words each>
```

With no candidates, report only `covered:` and `dropped:`.
