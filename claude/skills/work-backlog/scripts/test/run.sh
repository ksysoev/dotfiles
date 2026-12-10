#!/usr/bin/env bash
# test/run.sh
#
# Fixture test of the block rules in lib/agent.sh and of the three scripts
# that use them (watch.sh, pending.sh, status.sh). Runs them against a fake
# `claude` (agents from fixtures/agents.json, or a failing call) and a failing
# `gh`, with the transcripts in fixtures/, from a throwaway git repo (not the
# scripts' own directory). Prints ok/FAIL per check and exits 1 on any FAIL.
set -uo pipefail

test_dir="$(cd "$(dirname "$0")" && pwd)"
scripts="$(dirname "$test_dir")"
fixtures="$test_dir/fixtures"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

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
printf '#!/usr/bin/env bash\nexit 1\n' >"$tmp/bin/gh"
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

if [ "$failed" -ne 0 ]; then
  echo "FAILED"
  exit 1
fi
echo "all passed"
