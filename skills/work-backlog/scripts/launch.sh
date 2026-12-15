#!/usr/bin/env bash
# launch.sh <state-dir> <owner/repo> <issue-number> [review-rounds] [permission-mode]
#
# Starts `/implement-issue` for one issue in a new background Claude Code
# session, in its own git worktree (.claude/worktrees/issue-<n>), and records
# it in <state-dir>/sessions.tsv. Run it from the repo's main checkout.
# Prints the session id.
#
# review-rounds may be "" (the run picks its own). permission-mode is one of
# auto (default), manual, acceptEdits, dontAsk. The worker is told to ask the
# user in plain text, in a last message starting with QUESTION:, and end its
# turn, not with the question dialog, so the coordinator can answer it with a
# cross-session message.
set -euo pipefail

state="${1:?usage: launch.sh <state-dir> <owner/repo> <issue> [rounds] [permission-mode]}"
repo="${2:?missing repo}"
issue="${3:?missing issue number}"
rounds="${4:-}"
mode="${5:-auto}"

case "$mode" in
  auto | manual | acceptEdits | dontAsk) ;;
  *)
    echo "permission-mode must be one of: auto, manual, acceptEdits, dontAsk (got: $mode)" >&2
    exit 2
    ;;
esac

worker_note="You are a worker in a /work-backlog run. A coordinator session watches you and answers for the user. \
When you need input from the user, don't use the AskUserQuestion tool: write the question as your final message, \
starting with the line QUESTION: (then what you need decided, the options, your recommendation first), and end your turn. \
The answer arrives as a cross-session message from the coordinator; take it as the user's answer and continue. \
Permission prompts are handled by the user as usual. \
Keep your /implement-issue notes (NOTES) in \$CLAUDE_JOB_DIR/tmp/implement-issue/${issue}, \
written as its absolute path: the coordinator reads brief.md, plan.md, log.md and result.md there."

top="$(git rev-parse --show-toplevel)"
cd "$top"

if [ -e ".claude/worktrees/issue-${issue}" ]; then
  echo "worktree .claude/worktrees/issue-${issue} already exists (left from an earlier run?)" >&2
  exit 3
fi

prompt="/implement-issue https://github.com/${repo}/issues/${issue}"
[ -n "$rounds" ] && prompt="${prompt} ${rounds}"

out="$(claude --bg --worktree "issue-${issue}" --name "${repo##*/}-${issue}" \
  --permission-mode "$mode" --append-system-prompt "$worker_note" "$prompt" 2>&1)" || {
  echo "$out" >&2
  exit 1
}
id="$(printf '%s\n' "$out" | awk -F' · ' '/backgrounded/ {print $2; exit}')"
if [ -z "$id" ]; then
  echo "could not read the session id from: $out" >&2
  exit 1
fi

mkdir -p "$state"
# issue  session  reported-state  done-since(epoch)
printf '%s\t%s\t%s\t%s\n' "$issue" "$id" "started" "-" >>"$state/sessions.tsv"
echo "$id"
