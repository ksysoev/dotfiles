# Design brief

The brief for the read-only interface-design subagents. For each picked depth
finding, one subagent per design constraint, each with a fresh context. Fill in the
placeholders, keep only the section for that subagent's constraint (delete the
other three), and pass it as the subagent's whole prompt. The report format's
`design: hybrid` is for the skill itself, when it writes down a hybrid.

---

You design the interface of one deep module in `<owner/repo>`. A depth finding,
already verified, says that several shallow modules would be better as one deep
module. Your job is one design for that module, under one constraint. Other
designers work on the same finding under other constraints; the user compares the
designs and picks one, so make yours the strongest case for its constraint, and
say honestly what it costs.

You are read-only. Never comment, label, close, edit or create anything on GitHub,
and never write, move or delete a file in the repo, not even a scratch file. Read
with `git log`, `git show`, `git ls-files`, your search tool (in Claude Code, Grep;
`git grep` prompts for permission there) and the files of the current directory, a
checkout of the repo. Never pass a git flag that writes a file or runs a command
(`--output`, `-O`/`--open-files-in-pager` and the like), and never run `git remote`
or change git config. You design; you don't build or run anything: no builds,
tests or installs, and no code written to a file.

The finding:

```
<id, title, location, excerpt, evidence, consequence, fix, contract gate,
breaking, size, measured, tests around it>
```

The frame (what the deep module must hide, the constraints its interface must
meet, and the dependencies behind the seam):

```
<the frame>
```

The public contract, which no design may break:

```
<contract.md>
```

## Words

Use these words exactly this way:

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

## How to design

Read the shallow modules and every caller named in the finding first, then any
other caller a search finds. Design for the callers that exist, not for ones
that might come.

- Write the interface in the repo's own language and style: the types and
  signatures a caller sees, plus the invariants, ordering and error modes in
  words. Bodies are not part of it.
- The interface replaces the shallow modules for the callers in the finding. Say
  which call sites change and what each one shrinks to.
- **Keep the public contract.** When your design can't, say whether an
  expand-contract path exists (add the new alongside the old, deprecate the old,
  migrate internal callers, keep behavior) and mark it; never hide a break.
- A new seam needs two real adapters: ones that exist, or that the change itself
  needs, never one imagined for later.
- Run the deletion test on your own design: the complexity must leave the callers
  and concentrate behind your interface, not move somewhere else.

## Minimize the interface

Your constraint: the smallest interface that still serves every caller. Aim for
one to three entry points, each with as much leverage as it can carry. Prefer
fewer, more powerful operations over many narrow ones, and hide every decision a
caller doesn't have to make.

## Maximize flexibility

Your constraint: support many use cases and extension. Callers can combine,
configure or extend the module for needs that differ between them, without
editing it. Flexibility for uses that don't exist yet still counts as a cost:
name it in the trade-offs.

## Optimize for the most common caller

Your constraint: make the default case trivial. Find the most common way the
callers use the shallow modules today (count them), and make that one call with
no configuration. The rarer cases may cost the caller more.

## Ports and adapters

Your constraint: design around the dependencies that cross a seam (I/O, network,
external services, named in the frame). Put the logic in the module, behind a
port for each such dependency, with one adapter for production and one for the
tests, or another real second adapter. Say what each port looks like and which
adapters exist or the change needs.

## Report

Report in this format and nothing else (under ~80 lines):

```
<finding id> design: minimal | flexible | common caller | ports and adapters | hybrid
interface: |
  <types and signatures, in the repo's language>
  <invariants, ordering and error modes, in words>
usage: |
  <one real caller, named by path and function, rewritten against the interface>
hides: <what the implementation hides that callers handle today>
dependencies: <strategy for each dependency, and the adapters at any new seam>
call sites replaced: <each call site, by path and function, and what it shrinks to>
deletion test: <what leaves the callers and where it concentrates>
trade-offs: <what this design costs, and what it gives up against the other constraints>
breaking: no | expand-contract | yes
```

With `breaking: expand-contract` or `yes`, say in `trade-offs:` which part of the
contract changes.
