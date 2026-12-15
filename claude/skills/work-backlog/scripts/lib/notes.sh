# shellcheck shell=bash
# lib/notes.sh: where a worker's notes are, sourced by watch.sh, status.sh,
# merge.sh and notes.sh. No caller builds the path itself.
#
#   notes_dir <issue> <session-id>
#     Prints the worker's notes directory: the first of
#
#       <git-common-dir>/implement-issue/<issue>/
#       <jobs>/<session-id>/tmp/implement-issue/<issue>/
#       <jobs>/<session-id>/tmp/notes/
#
#     that has files, else the first one, so a caller that creates files there
#     (merge.sh) writes where a worker without notes would. <jobs> is
#     ${CLAUDE_CONFIG_DIR:-~/.claude}/jobs, <session-id> the short id in
#     sessions.tsv (claude agents' id). A worker in a background worktree
#     session can't write to <git-common-dir>, so its notes are in its job's
#     scratch dir. The git common dir is of the current directory's repo (the
#     coordinator's checkout). An empty or "-" session id skips the job dirs.
#     Returns 1 with no output outside a git repo.

# Looked up once, when the library is sourced: callers run notes_dir in a
# command substitution, where a variable set inside would be lost.
_notes_common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"

notes_dir() {
  local issue="$1" id="${2:-}" jobs d
  [ -n "$_notes_common" ] || return 1
  jobs="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/jobs"
  local dirs=("$_notes_common/implement-issue/$issue")
  case "$id" in
    '' | -) ;;
    *) dirs+=("$jobs/$id/tmp/implement-issue/$issue" "$jobs/$id/tmp/notes") ;;
  esac
  for d in "${dirs[@]}"; do
    if [ -n "$(find "$d" -type f -print -quit 2>/dev/null)" ]; then
      echo "$d"
      return 0
    fi
  done
  echo "${dirs[0]}"
}
