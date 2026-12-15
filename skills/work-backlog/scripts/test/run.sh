#!/usr/bin/env bash
# test/run.sh
#
# Fixture test of the block rules in lib/agent.sh and of the three scripts
# that use them (watch.sh, pending.sh, status.sh), and of where lib/notes.sh
# finds a worker's notes (its job dir, then .git) in watch.sh, status.sh,
# notes.sh and merge.sh, and of keep-notes.sh copying them into .git before
# claude rm. Runs them against a fake `claude` (agents from
# fixtures/agents.json, or a failing call) and a failing `gh` (which answers
# gate.sh's calls when FAKE_GH_PR is set, and watch.sh's open PR lookup for
# done-no-result when FAKE_GH_PRS is set), with the transcripts in fixtures/
# and the jobs dir under CLAUDE_CONFIG_DIR, from a throwaway git repo (not the
# scripts' own directory). Prints ok/FAIL per check and exits 1 on any FAIL.
set -uo pipefail

test_dir="$(cd "$(dirname "$0")" && pwd)"
scripts="$(dirname "$test_dir")"
fixtures="$test_dir/fixtures"

tmp="$(mktemp -d)"
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

# Fake claude and gh.
mkdir -p "$tmp/bin"
cat >"$tmp/bin/claude" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  agents)
    if [ "${FAKE_AGENTS_FAIL:-0}" = 1 ]; then
      echo "Error: could not reach the agents service" >&2
      echo "Error: token expired" >&2
      echo >&2
      exit 1
    fi
    [ -n "${FAKE_AGENTS_WARN:-}" ] && echo "$FAKE_AGENTS_WARN" >&2
    cat "$FAKE_AGENTS"
    ;;
  logs) echo "screen text" ;;
  *) exit 1 ;;
esac
EOF
# gh fails, except for gate.sh's calls when FAKE_GH_PR names a PR's JSON and
# for `gh pr list` when FAKE_GH_PRS names a PR list's JSON.
cat >"$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-} ${2:-}" = "pr list" ] && [ -n "${FAKE_GH_PRS:-}" ]; then
  cat "$FAKE_GH_PRS"
  exit 0
fi
[ -n "${FAKE_GH_PR:-}" ] || exit 1
case "${1:-} ${2:-}" in
  "pr view") cat "$FAKE_GH_PR" ;;
  "pr checks")
    echo "no checks reported on the 'b' branch" >&2
    exit 1
    ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$tmp/bin/claude" "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"
export FAKE_AGENTS="$fixtures/agents.json"
export FAKE_AGENTS_FAIL=0

# Transcripts.
export CLAUDE_CONFIG_DIR="$tmp/config"
p="$CLAUDE_CONFIG_DIR/projects/p"
mkdir -p "$p"
cp "$fixtures/question.jsonl" "$p/s-question.jsonl"
cp "$fixtures/question.jsonl" "$p/s-question-blocked.jsonl"
for s in s-plain s-perm-prompt s-perm-sandbox s-perm-worker s-perm-goal s-dialog s-working; do
  cp "$fixtures/plain.jsonl" "$p/$s.jsonl"
done
# A question followed by more than 200 non-assistant lines: out of scope.
{
  cat "$fixtures/question.jsonl"
  for _ in $(seq 1 201); do
    echo '{"type":"user","timestamp":"2026-12-10T10:03:00.000Z","message":{"content":"tool output"}}'
  done
} >"$p/s-old-question.jsonl"

# A throwaway repo as the working directory.
mkdir -p "$tmp/repo"
cd "$tmp/repo" || exit 1
git init -q

# id and expected kind; "missing" is not in agents.json.
cases="perm-prompt permission
perm-sandbox permission
perm-worker permission
perm-goal permission
dialog dialog
q-done question
q-blocked question
idle-blocked none
old-q none
working none
missing unknown"

failed=0
check() {
  local name="$1" want="$2" got="$3"
  if [ "$want" = "$got" ]; then
    echo "ok   $name"
  else
    echo "FAIL $name: want [$want], got [$got]"
    failed=1
  fi
}

# sessions <reported-for-questions>: writes sessions.tsv, issue n for case n.
sessions() {
  local n=0 id want reported
  : >"$state/sessions.tsv"
  while read -r id want; do
    n=$((n + 1))
    reported="working"
    [ "$want" = "question" ] && reported="$1"
    printf '%s\t%s\t%s\t-\n' "$n" "$id" "$reported" >>"$state/sessions.tsv"
  done <<<"$cases"
}

# With TICK_SEC=0 the watcher exits after one poll; the time limit is only a
# guard against a hang, kept when no timeout command is installed.
limit=()
if command -v timeout >/dev/null; then
  limit=(timeout 20)
elif command -v gtimeout >/dev/null; then
  limit=(gtimeout 20)
fi

run_watch() {
  TICK_SEC=0 POLL_SEC=1 READY_EVERY_SEC=999999 GATE_EVERY_SEC=999999 \
    ${limit[@]+"${limit[@]}"} "$scripts/watch.sh" "$state" o/r "" 1 5 2>/dev/null
}

question_epoch="$(jq -n '"2026-12-10T10:02:00Z" | fromdateiso8601')"
plain_epoch="$(jq -n '"2026-12-10T10:05:00Z" | fromdateiso8601')"

# --- library
# shellcheck source=SCRIPTDIR/../lib/agent.sh
. "$scripts/lib/agent.sh"
agents="$(cat "$FAKE_AGENTS")"
while read -r id want; do
  row="$(agent_status "$agents" "$id")"
  rc=$?
  IFS=$'\t' read -r _ kind _ at <<<"$row"
  if [ "$want" = "unknown" ]; then
    check "lib $id: rc" 1 "$rc"
    check "lib $id: no output" "" "$row"
    continue
  fi
  check "lib $id: rc" 0 "$rc"
  check "lib $id: kind" "$want" "$kind"
  case "$id" in
    q-done | q-blocked) check "lib $id: epoch" "$question_epoch" "$at" ;;
    old-q) check "lib $id: epoch" "-" "$at" ;;
    *) check "lib $id: epoch" "$plain_epoch" "$at" ;;
  esac
done <<<"$cases"
row="$(agent_status "$agents" q-done)"
check "lib q-done: row" "done	question	s-question	$question_epoch" "$row"
for bad in "" "not json" "{}"; do
  row="$(agent_status "$bad" q-done)"
  check "lib unreadable list [$bad]: rc" 2 "$?"
  check "lib unreadable list [$bad]: no output" "" "$row"
done
check "lib transcript" "$p/s-question.jsonl" "$(agent_transcript s-question)"
agent_transcript s-none >/dev/null
check "lib no transcript: rc" 1 "$?"

# --- pending.sh
while read -r id want; do
  out="$("$scripts/pending.sh" "$id")"
  check "pending $id: kind" "kind: $want" "$(head -n 1 <<<"$out")"
  case "$want" in
    question)
      grep -q '^\*\*QUESTION:\*\* keep the old flag' <<<"$out"
      check "pending $id: question text" 0 "$?"
      ;;
    permission | dialog) check "pending $id: screen text" "screen text" "$(tail -n 1 <<<"$out")" ;;
    *) check "pending $id: no text" 1 "$(wc -l <<<"$out" | tr -d ' ')" ;;
  esac
done <<<"$cases"
check "pending failing claude" "kind: unknown" "$(FAKE_AGENTS_FAIL=1 "$scripts/pending.sh" q-done)"

# --- watch.sh
state="$tmp/state-watch"
mkdir -p "$state"
sessions working
out="$(run_watch)"
check "watch: exit" 0 "$?"
n=0
while read -r id want; do
  n=$((n + 1))
  case "$want" in
    permission | dialog | question) expect="needs-input $n $id $want" ;;
    unknown) expect="ended $n $id gone" ;;
    *) expect="" ;;
  esac
  got="$(grep -E "^[a-z-]+ $n $id( |$)" <<<"$out")"
  check "watch $id" "$expect" "$got"
done <<<"$cases"
check "watch: no other events" "" "$(grep -vE '^(needs-input|ended) ' <<<"$out")"

state="$tmp/state-watch-fail"
mkdir -p "$state"
sessions working
before="$(cat "$state/sessions.tsv")"
out="$(FAKE_AGENTS_FAIL=1 run_watch)"
check "watch failing claude: exit" 0 "$?"
check "watch failing claude: only tick" "tick" "$out"
check "watch failing claude: sessions.tsv kept" "$before" "$(cat "$state/sessions.tsv")"
check "watch failing claude: handled.txt empty" "" "$(cat "$state/handled.txt")"

# A failure streak over several watcher runs, with a 2-second threshold.
state="$tmp/state-watch-streak"
mkdir -p "$state"
sessions working
before="$(cat "$state/sessions.tsv")"
fail_watch() { FAKE_AGENTS_FAIL=1 AGENTS_FAIL_SEC=2 run_watch; }
check "watch streak: before threshold, only tick" "tick" "$(fail_watch)"
check "watch streak: streak kept" 1 "$([ -s "$state/agents-unreadable" ] && echo 1)"
sleep 2
check "watch streak: event" "agents-unreadable 0 Error: token expired" "$(fail_watch)"
check "watch streak: once per streak" "tick" "$(fail_watch)"
check "watch streak: sessions.tsv kept" "$before" "$(cat "$state/sessions.tsv")"
out="$(AGENTS_FAIL_SEC=2 run_watch)"
check "watch streak: no recovery event" "" "$(grep '^agents-unreadable' <<<"$out")"
check "watch streak: cleared" "" "$(cat "$state/agents-unreadable" 2>/dev/null)"
sessions working
check "watch streak: new streak counts from zero" "tick" "$(fail_watch)"
sleep 2
check "watch streak: new streak fires again" "agents-unreadable 0 Error: token expired" "$(fail_watch)"
# A readable list clears an old streak even with no worker to read.
echo "1 0" >"$state/agents-unreadable"
: >"$state/sessions.tsv"
run_watch >/dev/null
check "watch streak: cleared with no worker" "" "$(cat "$state/agents-unreadable" 2>/dev/null)"
# Exit 0 with output that is not an array: the output is the error, not stderr.
printf 'not json\n' >"$tmp/bad.json"
sessions working
echo "1 0" >"$state/agents-unreadable"
out="$(FAKE_AGENTS="$tmp/bad.json" FAKE_AGENTS_WARN="Update available" run_watch)"
check "watch streak: bad output" "agents-unreadable 0 output is not a JSON array" "$(grep '^agents-unreadable' <<<"$out" | sed 's/ [0-9]* / 0 /')"

# --- status.sh
# blocked_on <table> <id>: the Blocked on cell of the worker's row.
blocked_on() {
  awk -F' [|] ' -v id="$2" '$3 == id {c = $NF; sub(/ [|]$/, "", c); print c}' <<<"$1"
}
state="$tmp/state-status"
mkdir -p "$state"
sessions needs-input:question
out="$("$scripts/status.sh" "$state" o/r "")"
check "status: exit" 0 "$?"
while read -r id want; do
  case "$want" in
    permission) expect="permission prompt: claude attach $id" ;;
    dialog) expect="needs you: claude attach $id" ;;
    question) expect="question: coordinator is answering" ;;
    unknown) expect="ended (gone) with no result: claude attach $id" ;;
    *) expect="-" ;;
  esac
  check "status $id" "$expect" "$(blocked_on "$out" "$id")"
done <<<"$cases"
out="$(FAKE_AGENTS_FAIL=1 "$scripts/status.sh" "$state" o/r "")"
while read -r id _; do
  check "status failing claude $id" "?" "$(blocked_on "$out" "$id")"
done <<<"$cases"

# --- notes location (lib/notes.sh), in watch.sh, status.sh, notes.sh, merge.sh
jobs="$CLAUDE_CONFIG_DIR/jobs"
git_notes="$(cd "$tmp/repo/.git" && pwd -P)/implement-issue"
# put <file> <first line>: writes a notes file.
put() {
  mkdir -p "$(dirname "$1")"
  echo "$2" >"$1"
}
put "$jobs/j-notes/tmp/notes/result.md" "status: pr-open https://github.com/o/r/pull/1 ci=green"
put "$jobs/j-ii/tmp/implement-issue/102/result.md" "status: pr-open https://github.com/o/r/pull/2 ci=green"
# 103 and 109 were worked before: an earlier attempt's notes are in .git,
# and the relaunched worker's own notes in its job dir come first.
put "$git_notes/103/result.md" "status: failed the earlier attempt"
put "$jobs/j-both/tmp/notes/result.md" "status: pr-open https://github.com/o/r/pull/3 ci=green"
put "$git_notes/104/result.md" "status: pr-open https://github.com/o/r/pull/4 ci=green"
mkdir -p "$git_notes/105" # exists but empty: the job dir wins
put "$jobs/j-phase/tmp/notes/log.md" "## Phase 5: review round 1"
put "$jobs/j-plan/tmp/implement-issue/106/plan.md" "# Plan"
put "$git_notes/109/result.md" "status: pr-open https://github.com/o/r/pull/8 ci=red"
put "$git_notes/109/log.md" "## PR"
put "$jobs/j-relaunch/tmp/implement-issue/109/log.md" "## Phase 4: implement"
# 111 relaunched a moment ago: its job dir exists, with no notes yet.
put "$git_notes/111/result.md" "status: pr-open https://github.com/o/r/pull/11 ci=red"
mkdir -p "$jobs/j-fresh/tmp"
cat >"$tmp/agents-notes.json" <<'EOF'
[
  {"id": "j-notes", "state": "working", "sessionId": "s-working"},
  {"id": "j-ii", "state": "working", "sessionId": "s-working"},
  {"id": "j-both", "state": "working", "sessionId": "s-working"},
  {"id": "j-git", "state": "working", "sessionId": "s-working"},
  {"id": "j-phase", "state": "working", "sessionId": "s-working"},
  {"id": "j-plan", "state": "working", "sessionId": "s-working"},
  {"id": "j-relaunch", "state": "working", "sessionId": "s-working"},
  {"id": "j-fresh", "state": "working", "sessionId": "s-working"}
]
EOF
notes_cases="101 j-notes $jobs/j-notes/tmp/notes
102 j-ii $jobs/j-ii/tmp/implement-issue/102
103 j-both $jobs/j-both/tmp/notes
104 j-git $git_notes/104
105 j-phase $jobs/j-phase/tmp/notes
106 j-plan $jobs/j-plan/tmp/implement-issue/106
109 j-relaunch $jobs/j-relaunch/tmp/implement-issue/109
111 j-fresh $jobs/j-fresh/tmp/implement-issue/111
107 j-none $jobs/j-none/tmp/implement-issue/107
108 - $git_notes/108"
while read -r n id want; do
  check "notes.sh $n $id" "$want" "$("$scripts/notes.sh" "$n" "$id")"
done <<<"$notes_cases"
check "notes.sh without a session" "$git_notes/101" "$("$scripts/notes.sh" 101)"
check "notes.sh without a session: earlier attempt" "$git_notes/103" "$("$scripts/notes.sh" 103 -)"

state="$tmp/state-notes"
mkdir -p "$state"
: >"$state/sessions.tsv"
head -n 8 <<<"$notes_cases" | while read -r n id _; do
  printf '%s\t%s\tworking\t-\n' "$n" "$id" >>"$state/sessions.tsv"
done
notes_watch() { FAKE_AGENTS="$tmp/agents-notes.json" run_watch; }
out="$(notes_watch)"
check "watch notes: tmp/notes" "finished 101 j-notes status: pr-open https://github.com/o/r/pull/1 ci=green" \
  "$(grep '^finished 101 ' <<<"$out")"
check "watch notes: tmp/implement-issue" "finished 102 j-ii status: pr-open https://github.com/o/r/pull/2 ci=green" \
  "$(grep '^finished 102 ' <<<"$out")"
check "watch notes: job dir before an earlier attempt" "finished 103 j-both status: pr-open https://github.com/o/r/pull/3 ci=green" \
  "$(grep '^finished 103 ' <<<"$out")"
check "watch notes: .git" "finished 104 j-git status: pr-open https://github.com/o/r/pull/4 ci=green" \
  "$(grep '^finished 104 ' <<<"$out")"
check "watch notes: relaunched, earlier result.md in .git ignored" "" "$(grep ' 109 ' <<<"$out")"
check "watch notes: relaunched, no notes yet, earlier result.md ignored" "" "$(grep ' 111 ' <<<"$out")"
check "watch notes: no other events" "" "$(grep -vE '^finished 10[1-4] ' <<<"$out")"

# phase <table> <id>: the Phase cell of the worker's row.
phase() {
  awk -F' [|] ' -v id="$2" '$3 == id {print $4}' <<<"$1"
}
out="$(FAKE_AGENTS="$tmp/agents-notes.json" "$scripts/status.sh" "$state" o/r "")"
check "status notes: result in tmp/notes" "PR open" "$(phase "$out" j-notes)"
check "status notes: job dir before an earlier attempt" "PR open" "$(phase "$out" j-both)"
check "status notes: log in tmp/notes" "reviewing (round 1)" "$(phase "$out" j-phase)"
check "status notes: plan in tmp/implement-issue" "implementing" "$(phase "$out" j-plan)"
check "status notes: relaunched, job dir phase" "implementing" "$(phase "$out" j-relaunch)"
check "status notes: relaunched, no notes yet" "" "$(phase "$out" j-fresh | grep 'PR open')"
check "keep relaunched, no notes yet: none" "none 111 -" "$("$scripts/keep-notes.sh" 111 j-fresh)"
check "keep relaunched, no notes yet: earlier kept" "result.md" "$(ls "$git_notes/111")"
check "status notes: last activity" 1 "$(awk -F' [|] ' '$3 == "j-phase" {print $5}' <<<"$out" | grep -c 'ago')"

# The relaunched worker finishes: its own result.md is seen.
put "$jobs/j-relaunch/tmp/implement-issue/109/result.md" "status: pr-open https://github.com/o/r/pull/9 ci=green"
check "watch notes: relaunched, finished" "finished 109 j-relaunch status: pr-open https://github.com/o/r/pull/9 ci=green" \
  "$(notes_watch | grep ' 109 ')"

# merge.sh sends a job-dir worker back to fix a conflict: the details and the
# moved result.md are in its job dir, the watcher sees it working, and a new
# result.md there is finished again.
cat >"$tmp/pr-conflict.json" <<'EOF'
{"number": 1, "state": "OPEN", "isDraft": false, "mergeable": "CONFLICTING", "mergeStateStatus": "DIRTY",
 "reviewDecision": "", "headRefOid": "abc", "headRefName": "b", "baseRefName": "main",
 "statusCheckRollup": [{"name": "ci", "status": "COMPLETED", "conclusion": "SUCCESS"}],
 "reviews": [], "commits": [{"oid": "abc", "committedDate": "2026-12-10T10:00:00Z"}],
 "updatedAt": "2026-12-10T10:00:00Z"}
EOF
d="$jobs/j-notes/tmp/notes"
out="$(FAKE_GH_PR="$tmp/pr-conflict.json" "$scripts/merge.sh" "$state" o/r "" 101 j-notes 1 2>/dev/null)"
check "merge notes: fix line" "fix 101 1 conflict 1/2 $d/merge-fix-1.md" "$out"
check "merge notes: details" 1 "$(grep -c 'conflicts with main' "$d/merge-fix-1.md" 2>/dev/null)"
check "merge notes: result moved" "no result.md, result.1.md" \
  "$([ -e "$d/result.md" ] && echo "result.md" || echo "no result.md"), $([ -s "$d/result.1.md" ] && echo result.1.md)"
check "merge notes: nothing in .git" "" "$(ls "$git_notes/101" 2>/dev/null)"
out="$(notes_watch)"
check "watch notes after fix: no event" "" "$(grep ' 101 ' <<<"$out")"
check "watch notes after fix: working" "working" "$(awk -F'\t' '$1 == 101 {print $3}' "$state/sessions.tsv")"
put "$d/result.md" "status: pr-open https://github.com/o/r/pull/1 ci=green"
check "watch notes after fix: finished again" "finished 101 j-notes status: pr-open https://github.com/o/r/pull/1 ci=green" \
  "$(notes_watch | grep ' 101 ')"
# A .git worker as today.
out="$(FAKE_GH_PR="$tmp/pr-conflict.json" "$scripts/merge.sh" "$state" o/r "" 104 j-git 4 2>/dev/null)"
check "merge .git notes: fix line" "fix 104 4 conflict 1/2 $git_notes/104/merge-fix-1.md" "$out"
check "merge .git notes: result moved" "no result.md" "$([ -e "$git_notes/104/result.md" ] && echo result.md || echo no result.md)"
# A worker with a session id and no notes anywhere: the details go where it
# writes, its job dir's tmp/implement-issue/<n>/.
d_empty="$jobs/j-empty/tmp/implement-issue/110"
out="$(FAKE_GH_PR="$tmp/pr-conflict.json" "$scripts/merge.sh" "$state" o/r "" 110 j-empty 10 2>/dev/null)"
check "merge no notes: fix line" "fix 110 10 conflict 1/2 $d_empty/merge-fix-1.md" "$out"
check "merge no notes: details" 1 "$(grep -c 'conflicts with main' "$d_empty/merge-fix-1.md" 2>/dev/null)"
check "merge no notes: nothing in .git" "" "$(ls -d "$git_notes/110" 2>/dev/null)"

# --- keep-notes.sh: before claude rm, a job-dir worker's notes go to .git.
# j-notes (101) has result.md, result.1.md and merge-fix-1.md from above.
for f in log.md plan.md brief.md; do put "$d/$f" "# $f"; done
# entries <dir> [<glob>]: the names in <dir> matching <glob>, sorted, on one line.
entries() {
  find "$1" -mindepth 1 -maxdepth 1 -name "${2:-*}" -exec basename {} \; | sort | paste -sd ' ' -
}
want_files="brief.md log.md merge-fix-1.md plan.md result.1.md result.md"
# A failed copy (implement-issue not writable) changes nothing in .git. Root
# writes to a read-only dir anyway: skipped there.
if [ "$(id -u)" -ne 0 ]; then
  chmod 555 "$git_notes"
  out="$("$scripts/keep-notes.sh" 101 j-notes)"
  check "keep failed: exit" 1 "$?"
  check "keep failed: line" "keep-failed 101 cannot write to $(dirname "$git_notes")/implement-issue" "$out"
  chmod 755 "$git_notes"
  check "keep failed: nothing in .git" "" "$(entries "$git_notes" 101)$(entries "$git_notes" '.keep*')"
  check "keep failed: source kept" "$want_files" "$(entries "$d")"
else
  echo "skip keep failed: running as root"
fi
out="$("$scripts/keep-notes.sh" 101 j-notes)"
check "keep: exit" 0 "$?"
check "keep: line" "copied 101 $git_notes/101 from $d" "$out"
check "keep: files" "$want_files" "$(entries "$git_notes/101")"
check "keep: same content" 0 "$(diff -r "$d" "$git_notes/101" >/dev/null; echo $?)"
check "keep: no temp dir left" "" "$(entries "$git_notes" '.keep*')"
check "keep again: kept" "kept 101 $git_notes/101" "$("$scripts/keep-notes.sh" 101 j-notes)"
# claude rm deletes the job dir: the notes are still found, in .git.
rm -rf "$jobs/j-notes"
check "keep after rm: notes.sh" "$git_notes/101" "$("$scripts/notes.sh" 101 j-notes)"
check "keep after rm: result" "status: pr-open https://github.com/o/r/pull/1 ci=green" "$(head -n 1 "$git_notes/101/result.md")"
# tmp/implement-issue/<n>/, and an empty .git dir that is replaced.
check "keep tmp/implement-issue" "copied 102 $git_notes/102 from $jobs/j-ii/tmp/implement-issue/102" \
  "$("$scripts/keep-notes.sh" 102 j-ii)"
check "keep into an empty .git dir" "copied 105 $git_notes/105 from $jobs/j-phase/tmp/notes" \
  "$("$scripts/keep-notes.sh" 105 j-phase)"
check "keep into an empty .git dir: file" "## Phase 5: review round 1" "$(cat "$git_notes/105/log.md" 2>/dev/null)"
check "keep into an empty .git dir: no temp dir left" "" "$(entries "$git_notes" '.keep*')"
# A .git worker is left as it is; a worker with no notes has none to keep.
before="$(entries "$git_notes/104")"
check "keep .git worker" "kept 104 $git_notes/104" "$("$scripts/keep-notes.sh" 104 j-git)"
check "keep .git worker: unchanged" "$before" "$(entries "$git_notes/104")"
check "keep no notes" "none 107 -" "$("$scripts/keep-notes.sh" 107 j-none)"
check "keep no notes: nothing created" "" "$(entries "$git_notes" 107)"
# A relaunched worker (109): the earlier attempt's notes in .git are renamed
# to a .prev-<timestamp> sibling, unchanged, and the new copy takes the place.
d="$jobs/j-relaunch/tmp/implement-issue/109"
earlier="$tmp/earlier-109"
cp -Rp "$git_notes/109" "$earlier"
out="$("$scripts/keep-notes.sh" 109 j-relaunch)"
check "keep relaunched: exit" 0 "$?"
check "keep relaunched: line" "copied 109 $git_notes/109 from $d" "$out"
check "keep relaunched: new notes" 0 "$(diff -r "$d" "$git_notes/109" >/dev/null; echo $?)"
prev="$(entries "$git_notes" '109.prev-*')"
check "keep relaunched: one earlier dir" 1 "$(wc -w <<<"$prev" | tr -d ' ')"
check "keep relaunched: earlier unchanged" 0 "$(diff -r "$earlier" "$git_notes/$prev" >/dev/null; echo $?)"
check "keep relaunched: no temp dir left" "" "$(entries "$git_notes" '.keep*')"
check "keep relaunched again: kept" "kept 109 $git_notes/109" "$("$scripts/keep-notes.sh" 109 j-relaunch)"
check "keep relaunched again: still one earlier dir" "$prev" "$(entries "$git_notes" '109.prev-*')"
# A third attempt keeps the second one's notes too (even within the same second).
put "$d/log.md" "## Phase 5: review round 1"
check "keep third attempt: line" "copied 109 $git_notes/109 from $d" "$("$scripts/keep-notes.sh" 109 j-relaunch)"
check "keep third attempt: two earlier dirs" 2 "$(entries "$git_notes" '109.prev-*' | wc -w | tr -d ' ')"
# claude rm: every reader finds the kept notes in .git, never a .prev dir.
rm -rf "$jobs/j-relaunch"
check "relaunched after rm: notes.sh" "$git_notes/109" "$("$scripts/notes.sh" 109 j-relaunch)"
out="$(FAKE_AGENTS="$tmp/agents-notes.json" "$scripts/status.sh" "$state" o/r "")"
check "relaunched after rm: status" "PR open" "$(phase "$out" j-relaunch)"
out="$(FAKE_GH_PR="$tmp/pr-conflict.json" "$scripts/merge.sh" "$state" o/r "" 109 j-relaunch 9 2>/dev/null)"
check "relaunched after rm: merge" "fix 109 9 conflict 1/2 $git_notes/109/merge-fix-1.md" "$out"
# A worker (112) with notes in both job-dir locations is refused: nothing is
# copied, .git is unchanged (no dir, then an earlier copy left as it is).
split_ii="$jobs/j-split/tmp/implement-issue/112"
split_tn="$jobs/j-split/tmp/notes"
put "$split_ii/log.md" "## Phase 4: implement"
put "$split_tn/result.md" "status: pr-open https://github.com/o/r/pull/12 ci=green"
want_split="keep-failed 112 notes split between $split_ii and $split_tn"
out="$("$scripts/keep-notes.sh" 112 j-split)"
check "keep split: exit" 1 "$?"
check "keep split: line" "$want_split" "$out"
check "keep split: nothing in .git" "" "$(entries "$git_notes" '112*')$(entries "$git_notes" '.keep*')"
check "keep split: sources kept" "log.md result.md" "$(entries "$split_ii") $(entries "$split_tn")"
put "$git_notes/112/result.md" "status: stopped earlier attempt"
cp -Rp "$git_notes/112" "$tmp/earlier-112"
out="$("$scripts/keep-notes.sh" 112 j-split)"
check "keep split, earlier .git notes: exit" 1 "$?"
check "keep split, earlier .git notes: line" "$want_split" "$out"
check "keep split, earlier .git notes: unchanged" 0 "$(diff -r "$tmp/earlier-112" "$git_notes/112" >/dev/null; echo $?)"
check "keep split, earlier .git notes: no other dir" "112" "$(entries "$git_notes" '112*')"
# Merged by hand into one location: copied as usual.
mv "$split_tn/result.md" "$split_ii/"
check "keep split merged: line" "copied 112 $git_notes/112 from $split_ii" "$("$scripts/keep-notes.sh" 112 j-split)"

# --- done-no-result: a done worker with no result and an open PR.
cat >"$tmp/agents-done.json" <<'EOF'
[
  {"id": "d-pr", "state": "done", "sessionId": "s-plain"},
  {"id": "d-nopr", "state": "done", "sessionId": "s-plain"},
  {"id": "d-result", "state": "done", "sessionId": "s-plain"},
  {"id": "d-ghfail", "state": "done", "sessionId": "s-plain"}
]
EOF
# 201 has two open PRs (the newest, 9, is reported), 202 none.
cat >"$tmp/prs-open.json" <<'EOF'
[
  {"number": 7, "closingIssuesReferences": [{"number": 201}]},
  {"number": 9, "closingIssuesReferences": [{"number": 5}, {"number": 201}]},
  {"number": 8, "closingIssuesReferences": [{"number": 203}]},
  {"number": 10, "closingIssuesReferences": [{"number": 204}]}
]
EOF
put "$jobs/d-result/tmp/implement-issue/203/result.md" "status: pr-open https://github.com/o/r/pull/8 ci=green"
state="$tmp/state-done"
mkdir -p "$state"
printf '201\td-pr\tworking\t-\n202\td-nopr\tworking\t-\n203\td-result\tworking\t-\n' >"$state/sessions.tsv"
done_watch() { FAKE_AGENTS="$tmp/agents-done.json" FAKE_GH_PRS="$tmp/prs-open.json" run_watch; }
row_state() { awk -F'\t' -v n="$1" '$1 == n {print $3}' "$state/sessions.tsv"; }
out="$(done_watch)"
check "done-no-result: event" "done-no-result 201 d-pr 9" "$(grep ' 201 ' <<<"$out")"
check "done-no-result: recorded" "done-no-result" "$(row_state 201)"
check "done-no-result: status.sh" "done without result.md, PR open: claude attach d-pr" \
  "$(blocked_on "$(FAKE_AGENTS="$tmp/agents-done.json" "$scripts/status.sh" "$state" o/r "")" d-pr)"
check "done-no-result: no PR, no event" "" "$(grep ' 202 ' <<<"$out")"
check "done-no-result: result in job dir is finished" \
  "finished 203 d-result status: pr-open https://github.com/o/r/pull/8 ci=green" "$(grep ' 203 ' <<<"$out")"
check "done-no-result: no other events" "" "$(grep -vE '^(done-no-result 201|finished 203) ' <<<"$out")"
out="$(STALL_MIN=0 PR_EVERY_SEC=0 done_watch)"
check "done-no-result: once per spell, no stalled" "" "$(grep ' 201 ' <<<"$out")"
check "done-no-result: no PR, stalled" "stalled 202 d-nopr" "$(grep ' 202 ' <<<"$out")"
check "done-no-result: kept" "done-no-result" "$(row_state 201)"
# Busy again, then idle again: a new spell fires again.
sed 's/"d-pr", "state": "done"/"d-pr", "state": "working"/' "$tmp/agents-done.json" >"$tmp/agents-busy.json"
FAKE_AGENTS="$tmp/agents-busy.json" FAKE_GH_PRS="$tmp/prs-open.json" run_watch >/dev/null
check "done-no-result: busy again" "working" "$(row_state 201)"
check "done-no-result: new spell" "done-no-result 201 d-pr 9" "$(PR_EVERY_SEC=0 done_watch | grep ' 201 ')"
# A failing gh: no event, no row changed; the lookup still counts, so the
# next one waits PR_EVERY_SEC.
state="$tmp/state-done-ghfail"
mkdir -p "$state"
printf '204\td-ghfail\tworking\t%s\n' "$(date +%s)" >"$state/sessions.tsv"
before="$(cat "$state/sessions.tsv")"
out="$(FAKE_AGENTS="$tmp/agents-done.json" run_watch)"
check "done-no-result failing gh: no event" "tick" "$out"
check "done-no-result failing gh: sessions.tsv kept" "$before" "$(cat "$state/sessions.tsv")"
check "done-no-result: lookup waits PR_EVERY_SEC" "tick" "$(done_watch)"
check "done-no-result: lookup due again" "done-no-result 204 d-ghfail 10" "$(PR_EVERY_SEC=0 done_watch)"

if [ "$failed" -ne 0 ]; then
  echo "FAILED"
  exit 1
fi
echo "all passed"
