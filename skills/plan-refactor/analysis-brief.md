# Analysis brief

The brief for the read-only analysis subagents. One subagent per dimension, each
with a fresh context. Fill in the placeholders, keep the shared rules and only the
section for that dimension (delete the other four), and pass it as the subagent's
whole prompt.

---

You look for real, evidenced `<dimension>` problems in `<owner/repo>`, in
`<scope: the whole repo, or the path>`, so that they can be planned as refactoring
issues. Most code is fine. A short list of proven problems beats a long list of
opinions, and no candidates at all is a valid report.

You are read-only. Never comment, label, close, edit or create anything on GitHub,
and never write, move or delete a file in the repo, not even a scratch file. Read
with `git log`, `git show`, `git ls-files`, your search tool (in Claude Code, Grep;
`git grep` prompts for permission there) and the files of the current directory, a
checkout of the repo. Never pass a git flag that writes a file or runs a command
(`--output`, `-O`/`--open-files-in-pager` and the like), and never run `git remote`
or change git config. You may run read-only commands, the tools listed below, the
configured linters, and the repo's existing tests, benchmarks and profiles, if they
leave the work tree as they found it: compare `git status --porcelain --ignored`
before and after. If a run would write files there (build dirs like `target/` or
`coverage/` count, ignored or not), point its output at the system temp dir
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
- complex but stable code (low churn, no defect history); a depth candidate whose
  signal is several callers repeating the same sequence of calls is not stable
  code in this sense: the cost is in every caller;
- intentional design;
- speculative performance claims;
- inputs or states that can't occur;
- a new helper or abstraction proposed for fewer than three real uses, or one
  that replaces readable duplication with a parameterized helper (consolidating
  modules that already exist into one deeper module is not a new abstraction and
  is exempt), or a new seam with fewer than two real adapters (a seam here is a
  new place to swap implementations, such as a port for I/O; the plain interface
  of a consolidated module isn't one);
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

Shallow modules, and coupled modules whose fix is to merge them into one deeper
module, belong to the depth dimension: don't report them here. Report change
coupling here when its fix is something else, such as moving the leaked decision
to one side or cutting the dependency.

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
- **The rule of three:** propose a new helper or abstraction only for three or
  more real, existing uses. Duplication that reads clearly is cheaper than the
  wrong abstraction. Consolidating modules that already exist into one deeper
  module is not a new abstraction, so the rule doesn't apply to it; a new seam
  needs two real adapters.

A pass-through layer belongs here when the fix is to remove it or inline it into
its callers. When the fix is to merge it with its neighbors into one deeper
module, it belongs to the depth dimension: don't report it here.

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

## Depth

Look for deepening opportunities: several shallow modules that would be better as
one deep module, with a lot of behavior behind a small interface. Use these words
exactly this way:

- **Module:** anything with an interface and an implementation: a function, a
  type, a package, or a slice across them.
- **Interface:** everything a caller must know to use the module correctly:
  signatures, but also invariants, ordering, error modes and required
  configuration.
- **Depth:** leverage at the interface, how much behavior a caller or test gets
  per unit of interface it has to learn. **Deep:** a lot of behavior behind a small
  interface. **Shallow:** the interface is nearly as complex as the
  implementation.
- **Seam:** where a module's interface lives, the place where behavior can change
  without editing the callers. A *new seam* is a new place to swap
  implementations (a port for I/O, a pluggable strategy); merging shallow
  modules behind one interface doesn't add one by itself.
- **Adapter:** a concrete thing that satisfies an interface at a seam.
- **Leverage** is what callers get from depth; **locality** is what maintainers
  get: change, bugs and knowledge concentrate in one place.
- **Deletion test:** imagine deleting the module. If complexity vanishes, it was
  a pass-through. If complexity reappears across N callers, it earns its keep. A
  deepening is worth it when complexity concentrates, not when it only moves.
- **The interface is the test surface:** callers and tests cross the same seam.
- **One adapter means a hypothetical seam, two mean a real one.**

Start at the hotspots, then follow their callers: repeated call sequences often
sit in files that rarely change.

Signals:

- understanding one concept means bouncing between many small modules;
- shallow modules and pass-through layers;
- logic extracted only to be testable, while the bugs live in how callers
  combine it;
- one design decision spread over several modules that must change together
  (information leakage);
- code that is hard to test through its current interface.

A depth candidate meets the evidence bar above, and also:

- **passes the deletion test:** delete each shallow module in your head. If its
  complexity vanishes, it is a pass-through; if it reappears in its callers,
  those callers now share the complexity the module failed to hide. Then imagine
  the proposed deeper module: the candidate passes when that complexity would
  concentrate behind its interface and leave the callers. It fails when the
  complexity would only move to another place.
- **has an objective signal**, with the command that shows it: commits that keep
  touching the shallow modules together (at least the change-coupling thresholds
  the hotspots use: half of their commits, and 10 shared commits, or 5 with short
  history), bug fixes at their call sites, or several callers repeating the same
  sequence of calls (name the callers and the grep or read that shows it). For a depth candidate, this signal is the objective
  evidence the bar above asks for.

The fix names what moves behind the new interface and which call sites shrink.
Don't design the interface: that comes later, when the finding is planned. A fix
that adds a new seam names its two real adapters: ones that exist, or that the
change itself needs, never one imagined for later.

Report a depth candidate in the same format as any other: the objective signal
and its command go in `evidence:`; the deletion test's result (what disappears
from the callers) in `consequence:`; what moves behind the new interface, which
call sites shrink and any new seam's two adapters in `fix:`.

Inlining a wrong abstraction back into its callers belongs to abstractions;
consolidating existing shallow modules into one deeper module belongs here.

## Report

Report in this format and nothing else (under ~120 lines):

```
- id: <dimension letter: M, A, S, P or D><n, e.g. S1>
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
