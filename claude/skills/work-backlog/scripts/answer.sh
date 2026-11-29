#!/usr/bin/env bash
# answer.sh <state-dir> <issue> <session> <coordinator|user> <<'EOF'
# <question>
# EOF
#
# Records that an answer to a worker's question was sent, by the coordinator
# or relayed from the user: appends one row to <state-dir>/answers.tsv,
#
#   <issue>  <session>  <epoch>  <by>  <question>
#
# The question is read from stdin, so its text never passes through the
# shell. It is stored on one line (newlines and tabs become spaces), trimmed
# and cut to 300 characters. watch.sh and status.sh read it. Prints nothing.
set -uo pipefail

state="${1:?usage: answer.sh <state-dir> <issue> <session> <coordinator|user> <question on stdin>}"
issue="${2:?missing issue number}"
id="${3:?missing session id}"
by="${4:?missing who answered (coordinator or user)}"
case "$by" in
  coordinator | user) ;;
  *)
    echo "who answered must be coordinator or user (got: $by)" >&2
    exit 2
    ;;
esac

question="$(tr '\n\t\r' '   ' | sed -e 's/^ *//' -e 's/ *$//')"
question="$(jq -Rr '.[0:300]' <<<"$question")"
if [ -z "$question" ]; then
  echo "missing question" >&2
  exit 2
fi

mkdir -p "$state"
printf '%s\t%s\t%s\t%s\t%s\n' "$issue" "$id" "$(date +%s)" "$by" "$question" >>"$state/answers.tsv"
