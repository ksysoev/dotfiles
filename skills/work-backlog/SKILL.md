---
name: work-backlog
description: Work through a repo's GitHub issue backlog, or one milestone of it, in a loop. Each issue runs /implement-issue in its own new background Claude Code session and git worktree, one at a time or several in parallel, in dependency order. The coordinator triages `needs-triage` issues (worker follow-ups and filed ones) with a read-only subagent, merges each PR once it passes the merge gate (checks green, no conflicts, not a draft, no changes requested) and sends failures back to the worker, so blocked issues start when their blockers merge. Use when the user asks to work, burn down or implement a backlog, a milestone, or "all open issues".
argument-hint: "[owner/repo] [--milestone <title>] [--parallel <n>] [--rounds <n>] [--update-every <min>] [--idle-exit <min>] [--permission-mode <mode>] [--no-merge]"
disable-model-invocation: true
compatibility: Requires Claude Code. It drives the claude CLI and Claude Code background sessions (claude agents, claude logs, claude rm).
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/*) Bash(gh issue view *) Bash(gh issue list *) Bash(gh pr list *) Bash(gh pr view *) Bash(gh pr checks *) Bash(gh run view *) Bash(gh repo view *) Bash(gh api repos/*/milestones*) Bash(claude agents *) Bash(claude logs *) Bash(claude rm *) Bash(git rev-parse *) Bash(git remote *) Bash(git worktree list *) Bash(git status *) Agent Read SendMessage ListAgents AskUserQuestion PushNotification
---

# Work a GitHub backlog in a loop

Arguments: `$ARGUMENTS`

Parse them:
- **repo**: an `owner/repo` or GitHub URL. Optional: by default, use the repo of the
  current directory.
- **`--milestone <title>`**: only issues in that milestone. Also accept a number, or
  a bare title that clearly names a milestone. Without it, take the whole open backlog.
- **`--parallel <n>`**: how many issues run at once. Default `1`, which means
  sequential. Never go above `5` unless the user insists: each session is a full
  `/implement-issue` run with its own subagents, and they share your rate limits.
  A worker whose PR waits for CI or the merge frees its slot. One sent back to fix
  its PR works again, so for that fix the run can go above `<n>`.
- **`--rounds <n>`**: passed through to `/implement-issue` as its review rounds.
  Default: none, so each run picks its own.
- **`--update-every <min>`**: how often to post the status table when nothing else
  happens. Default `10`. Whole minutes from `5` to `30`. Outside that range, stop and
  tell the user the valid range. Don't clamp it.
- **`--idle-exit <min>`**: how long to keep watching for new issues once the queue
  has drained, before going to Finish. Default `0`: finish right away, as without it.
  Whole minutes from `0` to `720` (12 hours). Check it now, before anything else, with
  `${CLAUDE_SKILL_DIR}/scripts/idle.sh - check <min>` (`check` ignores the state
  directory): on exit 2, stop and tell the user its message (the valid range). Don't
  clamp it. See **Stop** in Phase 3.
- **`--permission-mode <mode>`**: the permission mode of each worker session. Default
  `auto`. One of `auto`, `manual`, `acceptEdits`, `dontAsk`. Anything else (including
  `bypassPermissions` and `plan`), stop and tell the user the valid values. Don't
  pick one for them.
- **`--no-merge`**: never merge. Workers' PRs stay open for the user to merge, and
  blocked issues wait for that. Without it, you merge each PR through `merge.sh`.

You are the **orchestrator**. You never implement anything yourself. Each issue is
done by `/implement-issue` in its own background session (`claude --bg --worktree`):
a fresh context, its own worktree and branch, its own subagents. You choose what
runs next, start sessions, watch them, and keep the user informed. Your context has
to last for the whole backlog, so keep every step short. Scripts print one line per
issue or event. Never read session logs in full.

Scripts live in `${CLAUDE_SKILL_DIR}/scripts/`:

| Script | Does |
|---|---|
| `backlog.sh <repo> [milestone]` | Open issues in work order, one line each: `number  status  detail  title  labels`. Status is `ready`, `blocked` (open blockers listed), `has-pr`, `assigned` (to someone else), `tracking` (epic or parent), `skipped` (a label like `question` or `wontfix`), `needs-triage` (you triage it, see **Triage**) or `needs-review` (waits for the user), neither ever started (detail: `follow-up of #n`, blockers, or `-`). Blockers come from GitHub's native dependencies and from `Blocked by:` / `## Dependencies` text in the body. |
| `issues.sh [--seed\|--full] <state> <repo> <milestone>` | Notices issues added, changed or removed in scope, against what the run has seen (`issues.tsv`), one line each: `new <n> <status> <detail>`, `changed <n> <status> <detail>`, `gone <n>` (unstarted) or `gone <n> <id>` (its worker is still active). Silent for issues the run started or set aside otherwise. A cheap check of open issue numbers and labels runs first; the full backlog query only when it changed. `--seed` prints the `backlog.sh` lines and seeds `issues.tsv` if it doesn't exist yet (a resume keeps it). The watcher runs it every 5 minutes; you run it with `--seed` at the start, and with `--full` after a worker filed follow-ups (see **Triage**). |
| `launch.sh <state> <repo> <issue> [rounds] [permission-mode]` | Starts `/implement-issue` for the issue in background session `<repo>-<n>`, worktree `.claude/worktrees/issue-<n>`, in the given permission mode (default `auto`), and records it in `sessions.tsv`. Prints the session id. Rounds may be `""`. The worker is told to ask questions in plain text, in a last message with a line starting with `QUESTION:`, and end its turn, never with the question dialog, so you can answer it with a message. |
| `watch.sh <state> <repo> <milestone> <parallel> <update-every>` | Waits silently, then prints events and exits: `finished` (the worker's `result.md` appeared in its notes directory, see `notes.sh`), `needs-input <n> <id> permission\|question\|dialog` (again for a new block: after an answer, or a second prompt after one approved in `claude attach`), `still-blocked` (still blocked 10 minutes after an answer), `ended`, `stalled`, `done-no-result <n> <id> <pr>` (idle with no `result.md` while open PR `<pr>` closes the issue: at once, once per idle spell, which then gets no `stalled`; the PR is looked up at most once a minute per worker, kept in `pr-lookups.tsv`, and a failed lookup gives no event), `ready`, `new`, `changed` and `gone` (from `issues.sh`, checked every 5 minutes even when every slot is busy), `gate <n> <id> <pr> <verdict>` (a waiting or held PR's gate verdict changed, checked every minute), `idle-exit` (the `--idle-exit` timer ran out, with no other event), or `tick` when `<update-every>` minutes pass with no other event. A poll where `claude agents` fails gives the workers no event from their agent state (no `ended`, `needs-input` or `stalled`; `finished` still comes from `result.md`); it tries again on the next poll. When the call has failed on every poll for 5 minutes (`AGENTS_FAIL_MIN`), it prints `agents-unreadable <minutes> <error>` (the last line of its stderr), once per failure streak; the streak is kept in `agents-unreadable` in the state directory, and the first poll that reads the list again clears it, with no event. See the header of the script. |
| `idle.sh <state> check <min>\|start <min>\|stop\|left` | The `--idle-exit` timer, kept in `idle.until` so it outlives each watcher. `check` validates an `--idle-exit` value (0 to 720), silent when valid. `start` starts it for `<min>` minutes and prints `idle started <m>`, or, when it already runs, keeps its deadline and prints `idle running <m>` (minutes left); `stop` clears it; `left` prints the minutes left (exit 1 when none runs). Exit 2 with the valid range for a bad `<min>`. |
| `pending.sh <id>` | What a blocked worker waits for: `kind: question\|dialog\|permission\|none\|unknown`, then up to 40 lines of text: the question (last message of the transcript; a long one keeps its start and end), or the prompt on its screen. A worker that ended its turn (`claude agents` shows blocked with no `waitingFor`, or done) counts as a question only when its last message has a `QUESTION:` line; otherwise its turn just ended and it is idle. |
| `notes.sh <n> <id>` | Prints the directory of worker `<id>`'s notes for issue `<n>` (`brief.md`, `plan.md`, `log.md`, `result.md`): the first of `<jobs>/<id>/tmp/implement-issue/<n>/`, `<jobs>/<id>/tmp/notes/` and `<git-common-dir>/implement-issue/<n>/` that has files, else the first, where the worker writes (`<jobs>` is `${CLAUDE_CONFIG_DIR:-~/.claude}/jobs`). A worker in a background worktree session can't write to `.git`, so notes there are from an earlier attempt, or, after `claude rm`, the copy `keep-notes.sh` made: `.git` is looked at only once the job dir `<jobs>/<id>/` is gone; without `<id>` (or `-`) only `<git-common-dir>/implement-issue/<n>/` is looked at. `watch.sh`, `status.sh` and `merge.sh` resolve it the same way (`scripts/lib/notes.sh`). Never build the path yourself. |
| `keep-notes.sh <n> <id>` | Run it right before every `claude rm <id>`: `claude rm` deletes the worker's job dir, notes included. Copies its notes directory (as `notes.sh` finds it) into `<git-common-dir>/implement-issue/<n>/` and prints one line: `kept <n> <dir>` (already there, nothing copied), `copied <n> <dest> from <src>`, `none <n> -` (no notes), or `keep-failed <n> <reason>` (exit 1, nothing changed in `.git`). A worker with files in both job-dir locations (`tmp/implement-issue/<n>/` and `tmp/notes/`) is refused with `keep-failed <n> notes split between <dir1> and <dir2>`: copying only one would lose the other at `claude rm`, so the worker stays until the user merges them by hand and runs it again. An earlier attempt's notes already in `.git` are not deleted: they are renamed to `<git-common-dir>/implement-issue/<n>.prev-<timestamp>/`, unchanged. Safe to repeat. |
| `answer.sh <state> <n> <id> coordinator\|user` | Records in `answers.tsv` that an answer to the question on stdin was sent to the worker, by you or relayed from the user. Run it after every answer you send, with the question in a quoted heredoc (see **Answering a question**). |
| `status.sh [--if-changed] <state> <repo> <milestone>` | The status table: one row per worker in `sessions.tsv` (issue, title, session, phase and last activity from its notes directory (see `notes.sh`) and transcript, PR / CI with its merge state from `prs.tsv`: `waiting for CI`, `waiting for review`, `blocked by GitHub`, `gate unknown`, `held: draft`, `sent back n/2`, `merge failed`, `gave up (<kind>)`, `merged`, blocked on), then a `queue:` line (ready, blocked, waiting for merge, needs triage, needs review, added this run). Writes the same text to `status.md`. With `--if-changed`, prints nothing if nothing but last activity changed since the last table. |
| `triage.sh <state> <repo> <n> accept\|review` or `… <n> duplicate <m>` | Applies one triage verdict to an open `needs-triage` issue and prints `accepted <n>`, `duplicate <n> <m>` or `review <n>`. accept: comments the reason, removes `needs-triage`. duplicate: comments the new detail on #m if any, comments the reason, closes the issue as a duplicate of open #m. review: comments the question, swaps `needs-triage` for `needs-review` (creating the label if missing). The text comes on stdin in a quoted heredoc; for duplicate, the lines after a `DETAIL:` line are the detail for #m. Refuses (exit 2, nothing changed) any other action, an issue that isn't open or lacks `needs-triage`, and a closed #m. Exit 1: a `gh` step failed, the message says which. Records each verdict in `triage.tsv`. Your only way to edit an issue. |
| `gate.sh <repo> <pr>` | Read-only merge gate of a PR, one line: `pass <sha>`, `pending ci\|review\|mergeable\|blocked …`, `red <checks>`, `conflict <base>`, `behind <base>`, `changes-requested`, `draft`, `merged`, `closed` or `unknown <reason>`. Counts required checks, or all checks when none are required; a PR with no checks waits while its base branch has some (CI not started), for up to 15 minutes. Without review rules, a reviewer's latest review requesting changes counts. |
| `merge.sh <state> <repo> <milestone> <n> <id> <pr>` | Runs the gate and acts on it, records it in `prs.tsv`, prints one line: `merged <n> <pr> <method> unblocks #a,#b\|-` (merged at the gated commit, remote branch deleted; `?` when the backlog can't be read; `- unblocks ?` when someone else merged it), `merge-failed`, `waiting` (`waiting <n> <pr> queued`: accepted into a merge queue or auto-merge, not merged yet; never asked to merge again, the watcher reports when it merges or fails), `held`, `fix <n> <pr> <kind> <k>/2 <file>` (details for the worker in `<file>`, in its notes directory (see `notes.sh`); its `result.md` there is moved aside so the watcher sees it working again; `behind` uses no attempt), `gave-up <n> <pr> <kind> <summary>` (after 2 fixes) or `gave-up <n> <pr> closed -`, or `unknown` (recorded as waiting, retried by the watcher). The only way you merge. Run it for one PR at a time: it locks `prs.tsv` while reading and writing its row. |

`watch.sh`, `pending.sh` and `status.sh` decide what a worker is blocked on with the rules in `scripts/lib/agent.sh`; `watch.sh`, `status.sh`, `merge.sh`, `notes.sh` and `keep-notes.sh` find its notes with `scripts/lib/notes.sh`. `scripts/test/run.sh` is their fixture test (sample `claude agents` output, transcripts and notes, a fake `claude` and `gh`); run it after changing any of them.

## Phase 1: Set up

1. **Repo and checkout.** Run `gh repo view [<repo>] --json nameWithOwner,defaultBranchRef,hasIssuesEnabled`.
   The background sessions run in a local checkout of that repo, and the orchestrator
   runs from its main checkout (not from inside a worktree).
   - No repo given: use the current directory's repo. If it isn't a GitHub repo, stop
     and say so.
   - Repo given: if `git remote -v` here points to it, use this checkout. Otherwise
     **Ask** for the path of a local clone, or offer `gh repo clone <repo>`.
     Then `cd` into it.
2. **Milestone.** If one was given, check it exists (`gh api repos/<repo>/milestones?state=all`
   or `gh issue list --milestone`). If it doesn't, list the open milestones and **Ask**.
3. **State directory**, inside `.git` and never committed:
   `STATE="$(git rev-parse --path-format=absolute --git-common-dir)/work-backlog/<repo-slug>[-<milestone-slug>]"`.
   - `sessions.tsv`: one row per started issue (written by the scripts, read it but don't edit it).
   - `handled.txt`: issues never to start again in this run, one number per line.
   - `log.md`: one line per event and decision, written by you.
   - `status.md`: the last status table. Tell the user its path once at the start, so
     they can open it from another terminal.
   - `answers.tsv`: one row per answer sent to a worker (written by `answer.sh`, read it but don't edit it).
   - `prs.tsv`: merge state per PR (written by `merge.sh`, read it but don't edit it).
   - `triage.tsv`: one row per triage verdict applied, `<n> <epoch> <accept|duplicate|review> <m or -> <reason or question>` (written by `triage.sh`, read it but don't edit it).
   - `status.sig`, `titles.tsv`: written by `status.sh`. Don't touch them.
   - `idle.until`: the `--idle-exit` deadline, written by `idle.sh`. Don't touch it.
   - `agents-unreadable`: when the current `claude agents` failure streak began, written by `watch.sh`. Don't touch it.
   - `pr-lookups.tsv`: when `watch.sh` last looked up each idle worker's open PR (for `done-no-result`). Don't touch it.
   - `issues.tsv`, `issues.sig`, `backlog.tsv`: the issues the run has seen, when
     it last checked, and the last backlog read, written by `issues.sh`. Don't
     touch them.
   If `STATE` already exists, this is a **resume**: compare `sessions.tsv` with
   `claude agents --json --all` and with what's on GitHub. Keep sessions that are
   still running. Treat issues that now have a PR as done; in merge mode, run `merge.sh`
   for each finished `pr-open` worker with no `prs.tsv` row whose session still exists
   in `claude agents --json --all`. A PR whose session is gone (from an earlier
   `--no-merge` run, say) is the user's: list those once. Run `idle.sh "$STATE" stop`
   (the `--idle-exit` wait of an earlier run never carries over), tell the user what
   you picked up, then run `status.sh` and post its table.
4. **Preflight.** `claude agents --json` works, `gh auth status` is fine, and the
   `implement-issue` skill exists (`~/.claude/skills/implement-issue` or the
   project's `.claude/skills/`). If it is missing, stop.
5. **Billing check.** Sessions should use the user's subscription, not API billing.
   - Run `claude auth status`. Expect `authMethod: claude.ai`, or a subscription
     `CLAUDE_CODE_OAUTH_TOKEN`.
   - If `ANTHROPIC_API_KEY` is set in the environment (`[ -n "${ANTHROPIC_API_KEY:-}" ]`),
     or an `apiKeyHelper` is configured, background sessions would bill that key
     instead. **Ask** before starting.
   - If `loginExpiresAt` falls within the next ~2 days, warn the user. Sessions stop
     making progress when the login expires.
   - Remind the user once that all sessions and their subagents share the plan's
     5-hour and weekly limits, and point them to `/usage`. Never pass `--bare`: it
     ignores the subscription login.

## Phase 2: Build the queue and start

1. Run `issues.sh --seed "$STATE" <repo> "<milestone or empty>"` (it prints the
   `backlog.sh` lines and remembers them, so the watcher announces only what changes
   after) and show the user the queue, compact:
   - the counts per status;
   - the `ready` issues in the order they will start, and how many run at once;
   - `blocked` issues with their blockers, so the waves are visible;
   - what waits for triage (`needs-triage`, triaged next) or for a person (`needs-review`), never started as it is;
   - what is excluded and why (`has-pr`, `assigned`, `tracking`, `skipped`).
2. Watch for problems that would make the loop do the wrong thing, and **Ask** only
   if you find one: a dependency cycle (blocked issues with nothing ready that leads to
   them), or `ready` issues whose text says they are blocked in a way the script
   didn't catch. Otherwise don't wait for approval. Start right away.
3. Start the first `min(parallel, ready)` issues, in queue order, with
   `launch.sh "$STATE" <repo> <n> "<rounds or empty>" <permission-mode>`.
   For each one, log `started #n session <id>` and tell the user once:
   `claude attach <id>` to look in, `claude agents` to see them all.
   - If `launch.sh` exits 3 (the worktree from an earlier run is still there), look
     at it. Check `git -C .claude/worktrees/issue-<n> status` and whether its branch
     was pushed. If it holds work, don't touch it: add the issue to `handled.txt` and
     report it. If it is clean and pushed, `git worktree remove` it and launch again.
4. Post the `status.sh` output once. Then start the watcher in the background:
   `${CLAUDE_SKILL_DIR}/scripts/watch.sh "$STATE" <repo> "<milestone or empty>" <parallel> <update-every>`
   (Bash with `run_in_background`). It exits on the first event, so you get exactly
   one notification per batch of events. Don't poll it and don't sleep.
5. Triage the `needs-triage` issues of step 1 that aren't in `handled.txt`, as one
   batch (see **Triage**). On a resume, the same for those still labeled so. The
   watcher keeps running meanwhile; the accepted ones reach it as `changed` and
   `ready` events.
6. With `--idle-exit`, decide right away as at the end of a Phase 3 batch (**Keep
   looping** / **Stop**): when nothing could start, the wait starts now, not at the
   first `tick`.

## Phase 3: The loop

On each watcher notification, handle every event line, then start the watcher again.
Run exactly one watcher at a time.

| Event | What to do |
|---|---|
| `finished <n> <id> status: pr-open <url> ...` | Log it. Tell the user in one line: `#n → <url> (ci=…)`. Read the second line of the worker's `result.md` (`<notes>/result.md`, `<notes>` being what `notes.sh <n> <id>` prints; `Read` with a limit of 2 lines): if it is `follow-ups: #a,#b`, the worker filed follow-up issues. Run `issues.sh --full "$STATE" <repo> "<milestone>"` and handle its lines with this batch, so the ones in scope are triaged now (it exits 2 while GitHub's search lags: then they arrive as `new` events later). With `--no-merge`: check the PR exists (`gh pr view <url> --json state,headRefName`), then run `keep-notes.sh <n> <id>` and, unless it prints `keep-failed`, `claude rm <id>` (it removes the worktree; the branch is pushed). On `keep-failed`, tell the user in one line (`#n: notes not kept (<reason>), worker <id> left in place`), don't remove the worker, and carry on. Otherwise run `merge.sh "$STATE" <repo> "<milestone>" <n> <id> <pr-number>` and handle its line, below. |
| merge.sh: `merged <n> <pr> … unblocks …` | Run `keep-notes.sh <n> <id>`, then `claude rm <id>` unless it printed `keep-failed`: then tell the user in one line (`#n: notes not kept (<reason>), worker <id> left in place`) and don't remove the worker; the rest of this step (the merge report and the watcher restart) still happens. Tell the user `#n merged → unblocks #a, #b` (`unblocks nothing` for `-`; for `?`, take what it unblocked from the next `ready` event). A trailing `(issue still open)` means the PR didn't close the issue: say so, the issues it blocks stay blocked until the user closes it. Restart the watcher: its first poll re-checks the backlog. |
| merge.sh: `waiting` / `held` | Nothing to the worker. The status table shows it, and the watcher reports a `gate` event when it changes. |
| merge.sh: `fix <n> <pr> <kind> <k>/2 <file>` | `SendMessage` to the worker (`<url>` is `https://github.com/<repo>/pull/<pr>`): "PR <url> failed the merge gate (<kind>, attempt k/2; for `behind`: the base branch moved on, no attempt used). Details: <file>. Fix it, push (no force-push), wait for CI, then write result.md again as your last step." Same delivery rules as an answer. Log it, tell the user one line. |
| merge.sh: `gave-up <n> <pr> <kind> <summary>` | Tell the user the PR and the reason, send a `PushNotification`, add `<n>` to `handled.txt`. Keep the session and the worktree. |
| merge.sh: `merge-failed` / `unknown` | Tell the user the line and leave the PR open (`unknown … prs.tsv is locked`: another `merge.sh` still runs; run it again after). The watcher tries again when the verdict changes, or every 10 minutes while the gate passes. |
| `gate <n> <id> <pr> <verdict>` | Run `merge.sh` for that PR and handle its line. Several in one batch: one after the other, never in parallel. |
| `finished <n> <id> status: stopped|failed <reason>` | Log it, add `<n>` to `handled.txt`, keep the worktree, and tell the user the reason and `claude attach <id>`. Don't retry on your own. |
| `needs-input <n> <id> permission` | A permission prompt. **Never answer it.** Run `pending.sh <id>` for what is asked, and take why from the worker's notes (tail of `log.md` or `plan.md` in the directory `notes.sh <n> <id>` prints). Tell the user in one line: `#n needs permission: <what> (<why>) — claude attach <id>`, and send a `PushNotification`. The slot stays busy. |
| `needs-input <n> <id> question` | The worker asked in plain text (a `QUESTION:` message) and ended its turn. Run `pending.sh <id>`. If `answers.tsv` already has this question (same meaning) for this session, don't answer again: escalate as for `still-blocked`. Otherwise answer it, see **Answering a question** below. |
| `needs-input <n> <id> dialog` | The worker used the question dialog anyway, which a message can't answer. Run `pending.sh <id>` and prepare the answer the same way as for a question (asking the user if it is theirs to decide), then tell the user: `#n is waiting in a dialog: claude attach <id>; suggested answer: …`, and send a `PushNotification`. |
| `still-blocked <n> <id>` | An answer was sent, but the worker is still blocked 10 minutes later. Don't answer again. Tell the user: `#n still stuck on "<question>" after my answer: claude attach <id>`, and send a `PushNotification`. |
| `ended <n> <id> <state>` | It crashed or was stopped with no result. Log it, add `<n>` to `handled.txt`, keep the worktree, and report it. |
| `stalled <n> <id>` | Idle for a long time with no result. Look at the tail of `claude logs <id>` (`| tail -40`) and at `log.md` in the directory `notes.sh <n> <id>` prints. If it is waiting for CI, leave it alone. Otherwise tell the user to attach. |
| `done-no-result <n> <id> <pr>` | The worker is idle with no `result.md`, but open PR `<pr>` closes the issue. Tell the user in one line: `#n done without result.md, PR #<pr> — claude attach <id>`, and send a `PushNotification`. Don't merge (only a `finished` result does), and the slot stays busy. If the worker writes `result.md` later, `finished` comes as usual. |
| `ready <n> ...` | A slot is free and these issues can start: `launch.sh` each one, in the order given, with the same rounds and permission mode. Then `idle.sh "$STATE" stop`: a started issue ends the `--idle-exit` wait, and the next one starts in full once the queue drains again. |
| `new <n> <status> <detail>` | An issue appeared in scope. Tell the user in one line, `#n added → <status>`, with the detail when it says something: `#31 added → ready`, `#32 added → needs triage (follow-up of #27)`, `#34 added → blocked by #31`. A ready one starts through a later `ready` event when a slot is free. A `needs-triage` one joins this batch's triage (see **Triage**). `needs-review` is never started. |
| `changed <n> <status> <detail>` | Its status changed (a label removed by hand, a blocker closed). One line: `#33 now ready`, `#33 now blocked by #31`, `#33 now needs review`. A ready one starts through `ready` as usual, also one whose `needs-review` the user removed. Now `needs-triage`: it joins this batch's triage. An issue you triaged comes back as `changed` (ready, blocked, needs-review) or `gone` (a duplicate): when that is the outcome `triage.tsv` records for it, say nothing. |
| `gone <n>` | Closed or moved out of the scope before any worker started it. One line, `#n closed or left the milestone: dropped from the queue`. It is no longer in the backlog, so nothing else to do. Say nothing for an issue `triage.tsv` records as a duplicate: you already told the user. |
| `gone <n> <id>` | The same for an issue a worker is on. Leave the worker alone and tell the user: `#n was closed or left the milestone; its worker keeps running (claude attach <id>)`. |
| `agents-unreadable <minutes> <error>` | `claude agents` has failed on every poll for `<minutes>` minutes, so no worker's state can be read: no `needs-input`, `stalled` or `ended` comes until it works again (`finished` still does). Tell the user in one line: `can't read the workers' states for <minutes> min: <error>`, and send a `PushNotification`. Don't touch the workers, and keep watching: the event comes once per failure streak, and nothing is printed when the call works again. |
| `idle-exit` | The `--idle-exit` timer ran out. Check **Stop** again: if it still holds, log `idle-exit: no new work for <min> min` and go to Finish. If it doesn't (an accepted issue is about to start, say), run `idle.sh "$STATE" stop` and keep looping. |
| `tick` | Nothing happened for `<update-every>` minutes. Run `status.sh --if-changed`. If it prints nothing, say nothing (or one short line like `no change`). Otherwise post the table. |

**Answering a question.** Gather the context: the question, `brief.md` and `plan.md`
in the worker's notes (the directory `notes.sh <n> <id>` prints), `gh issue view <n> --json title,body,comments,milestone` (the
milestone description too), and the code the question names (read it in the worker's
worktree, `.claude/worktrees/issue-<n>`). Then:
- **The context settles it clearly**: first record the answer, **before** sending it
  (the watcher compares the worker's next steps with this time). Pass the question in
  a quoted heredoc so its text is never run by the shell, with an end marker that
  doesn't occur in the question (pick a random suffix and check):
  ```
  answer.sh "$STATE" <n> <id> coordinator <<'Q_END_7f3a'
  <the question>
  Q_END_7f3a
  ```
  Then `SendMessage` to the worker (session `<repo-name>-<n>`, as `ListAgents` shows
  it) with the answer and one line of why. Log `answered #n: Q: … A: … why: …`, and
  tell the user `#n asked "…" → answered: …`.
- **A real product or design decision that nothing settles**: one `AskUserQuestion`,
  with the recommended option first, labelled `(Recommended)`. The question must stand
  on its own: the issue number and what the worker is doing. Record the chosen answer
  the same way, with `user` instead of `coordinator`, then relay it with `SendMessage`,
  and log it.
- When in doubt between the two, ask the user. Never guess an answer that changes
  what users see or do.
- Messages only get through when you and the worker can exchange them: a worker in
  another permission mode than yours may hold them for its user's approval. If
  `SendMessage` reports the message was held or refused (a delivery notice), tell the
  user to `claude attach <id>` and give them the answer to paste.

**Triage.** Every `needs-triage` issue in scope gets a verdict, whether a worker
filed it as a follow-up or a person did. Triage runs once at the start or resume
(Phase 2), on `new` and `changed` events with status `needs-triage`, and on a
`finished` result with follow-ups. The issues of one batch are triaged together,
so they are compared with each other too. Skip issues in `handled.txt`. An issue
that already has a verdict comes back only when someone labels it `needs-triage`
again or reopens it: triage it again.
1. **Verdicts.** Start one read-only subagent (`Agent`, type `Explore`, a fresh
   context) for the batch, with [triage-brief.md](triage-brief.md) filled in as its
   whole prompt: the repo, the scope, this checkout's path and the batch (`<n>
   <detail>` per issue, as the event or `backlog.sh` gave it). It returns, per issue,
   `accept` with a reason, `duplicate <m>` with a reason and any new detail for #m,
   or `review` with a question for the user and a reason. Don't second-guess it
   unless it contradicts itself (a duplicate of a batch issue it marks duplicate or
   review, an unknown #m): then make that one `review`.
2. **Apply** each verdict with `triage.sh`, accepts and reviews first, then
   duplicates (so an original from the same batch is already accepted). Pass the
   text in a quoted heredoc, like an answer, with an end marker that doesn't occur
   in it:
   ```
   triage.sh "$STATE" <repo> <n> accept <<'T_END_c41d'
   <reason>
   T_END_c41d
   triage.sh "$STATE" <repo> <n> duplicate <m> <<'T_END_c41d'
   <reason>
   DETAIL:
   <the new detail for #m; leave out the DETAIL: line when there is none>
   T_END_c41d
   triage.sh "$STATE" <repo> <n> review <<'T_END_c41d'
   <question>

   Why: <reason>
   T_END_c41d
   ```
   Exit 2 (refused): for a duplicate whose #m is closed, apply it as `review`
   instead, asking whether the closed #m really covers it. Otherwise the issue
   changed meanwhile (someone removed the label or closed it): log the line and
   drop that verdict. Exit 1: a `gh` step failed and the issue may be left half
   done (commented, still `needs-triage`). Tell the user the issue and the step,
   and don't retry it on your own.
3. **Log** each verdict in `log.md`: `triage #n: accept|duplicate of #m|review —
   <reason or question>`.
4. **Tell the user** one line per verdict: `#31 accepted → ready` (or `→ blocked by
   #a`, from the detail), `#34 duplicate of #12, closed`, and for a review
   `#32 needs review: "<question>"` plus a `PushNotification`. A review happens once
   per issue (`triage.sh` swaps the label), so the user hears of it once.

An accepted issue routes like any other: the watcher's next backlog read reports it
`changed` and, when it's ready and a slot is free, `ready`, so it starts in this
run. When the user removes `needs-review` by hand, it routes the same way. Triage
never sets type or area labels, never picks a milestone, and never closes an issue
for not fitting the project's goals: only the user does that.

After the events, triage the batch's `needs-triage` issues (see **Triage**). With
`--idle-exit`, then decide whether to keep going (below) and run the `idle.sh` call
it asks for before posting anything, so the table shows the wait only when it runs.
After a batch with any event other than `tick`, post the one-line message for each
event, then the `status.sh` output (the table, with the queue line under it). Build the
status from `status.sh` only, never from logs.

After handling the events, decide whether to keep going:
- **Keep looping** while any session is active, or any issue is `ready`, or any PR
  of this run is waiting, held or sent back (`prs.tsv`), or any `blocked` issue waits only
  on issues that have an open PR from this run, or an issue accepted in `triage.tsv`
  hasn't started yet and `issues.tsv` shows it `ready`, or `blocked` only on issues
  of this run (not `gone`, `assigned`, `has-pr` or `skipped`), or a worker's
  `follow-ups:` line names an issue that `issues.tsv` doesn't have yet (the search
  index lags), for at most 15 minutes after that worker finished. Decide on these
  from `triage.tsv` and `issues.tsv` after the watcher's next check, not from a
  status table read before the triage. Merging those PRs is what unblocks
  the next wave. The watcher re-checks the backlog every 5 minutes, so newly
  unblocked issues show up as `ready` on their own.
- When the only thing left needs the user, say so once, with the PRs and what each
  one unblocks: with `--no-merge`, the PRs to merge; otherwise, PRs waiting for a
  review (`waiting for review`) or blocked by GitHub, held and given-up PRs that
  blocked issues wait on, and the issues triage sent to `needs-review` in this run
  (`triage.tsv`), each with its question, and that `/review-issues` (in another
  session) goes through them with the user. Don't repeat it on every event. Keep
  watching: a PR the user approves or marks ready is still merged, and an issue whose
  `needs-review` the user (or `/review-issues`) removes is started. If the user stops
  the run, the PRs still waiting stay open for them, and running `/work-backlog` again
  picks up the reviewed issues.
- **Stop** when no session is active, nothing is `ready`, and nothing blocked can
  ever unblock from this run (its blockers failed, are excluded, or are outside the
  queue and not moving). Then:
  - With `--idle-exit 0` (the default), go to Finish.
  - Otherwise don't finish yet: run `idle.sh "$STATE" start <idle-exit>` and keep the
    watcher running. When it prints `idle started <m>` (a new wait), log `idle:
    watching for new issues for <m> min` and tell the user `queue empty · watching
    for new issues (<m> min left)`. On `idle running <m>` (the wait goes on), say
    nothing more about it: the status table shows the minutes left. Issues that
    appear meanwhile come as `new` / `changed` events and are handled as usual: one
    that becomes `ready` starts through a `ready` event, which stops the timer, so
    the full wait starts again once that work drains. A new issue that waits for
    triage, or one triage sends to `needs-review`, doesn't stop the timer. Ticks
    follow the usual `tick` rule. When the timer runs out, the watcher prints
    `idle-exit`.
  - Whenever a batch ends with Stop no longer holding (triage accepted an issue
    that waits to start, say), run `idle.sh "$STATE" stop` too, so the status table
    doesn't show the wait while there is work.

Rules:
- Merge only through `merge.sh`, which merges only after the gate passes, and never
  with `--no-merge`. **Never** close or edit an issue, push, or force-push, with one
  exception: apply triage verdicts through `triage.sh`, and only through it (no
  `gh issue edit`, `close`, `comment` or `gh label` of your own). Never close an issue
  for not fitting the project: that is a `review` verdict, and the user decides. The
  sessions open and fix the PRs.
- **Never** answer or approve a permission prompt, not by message and not by
  terminal keys. The user does it in `claude attach <id>`.
- Answer a given question for a given worker at most once. If it asks again, or
  stays stuck after the answer, escalate to the user.
- Never start an issue that `backlog.sh` doesn't report as `ready`, and never start
  one twice in a run. `sessions.tsv` and `handled.txt` are the record.
- Parallel sessions can touch the same files. If two `ready` issues clearly overlap
  (same module, both refactor the same thing), start them one after the other even
  when `parallel` allows more, and say why.
- If the user tells you something mid-run ("skip #12", "stop after this wave",
  "parallel 3"), apply it: `handled.txt` for skips, the watcher's `parallel` argument
  for the slot count (restart the watcher, with the same `<update-every>`).
- Keep messages to the user to one line per event, followed by the status table. The
  full story is in `log.md` and in each issue's `result.md`.

## Finish

When the loop stops, or the user stops it, report:
- a table of the issues: `#n | title | PR or reason | CI | merge state`;
- the PRs you merged; the PRs you gave up on, each with its reason; held PRs (drafts);
- the triaged issues from `triage.tsv`, by outcome: accepted (and whether they were
  started), duplicates (`#n → #m`, closed), waiting for review (each with its
  question, then one line: `/review-issues` goes through them with you);
- what still waits and on which merges;
- with `--idle-exit`: how long the run watched after the queue drained, and the
  issues that started while it watched (from `log.md`), or that it ended with no
  new work;
- which issues failed or stopped, each with `claude attach <id>` and where its notes are (`notes.sh <n> <id>`);
  the notes of removed workers are in `<git-common-dir>/implement-issue/<n>/` (copied by
  `keep-notes.sh`; an earlier attempt's are next to them in `<n>.prev-<timestamp>/`, kept
  for the user to look at or delete); list the workers left in place after a `keep-failed`,
  with where their notes still are;
- worktrees left behind on purpose (`git worktree list`).

If the user stops the run, don't stop the sessions that are still working unless
they ask (`claude stop <id>`). Running `/work-backlog` again with the same arguments
resumes from `STATE`.
