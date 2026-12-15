# shellcheck shell=bash
# lib/notes.sh: where a worker's notes are, sourced by watch.sh, status.sh,
# merge.sh, notes.sh and keep-notes.sh. No caller builds the path itself.
#
#   notes_dir <issue> <session-id>
#     Prints the worker's notes directory. With a session id, the first of
#
#       <jobs>/<session-id>/tmp/implement-issue/<issue>/
#       <jobs>/<session-id>/tmp/notes/
#       <git-common-dir>/implement-issue/<issue>/
#
#     that has files, else the first one, where the worker writes, so a
#     caller that creates files there (merge.sh) writes where the worker
#     looks. The last one is skipped while the job dir <jobs>/<session-id>/
#     exists: a worker in a background worktree session can't write to
#     <git-common-dir>, so anything there for its issue is from an earlier
#     attempt (copied there by keep-notes.sh), also before the relaunched
#     worker writes its first note. After `claude rm` the job dir is gone and
#     readers fall through to the copy in <git-common-dir>. An empty or "-"
#     session id looks only at <git-common-dir>/implement-issue/<issue>/ and
#     prints it either way. <jobs> is ${CLAUDE_CONFIG_DIR:-~/.claude}/jobs,
#     <session-id> the short id in sessions.tsv (claude agents' id). The git
#     common dir is of the current directory's repo (the coordinator's
#     checkout). Returns 1 with no output outside a git repo.
#
#   notes_job_dirs <issue> <session-id>
#     Prints the two job-dir locations above, one per line, in notes_dir's
#     order; nothing for an empty or "-" session id. keep-notes.sh uses it to
#     refuse a worker whose notes are split between them.

# Looked up once, when the library is sourced: callers run notes_dir in a
# command substitution, where a variable set inside would be lost.
_notes_common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"

notes_dir() {
  local issue="$1" id="${2:-}" jobs d
  [ -n "$_notes_common" ] || return 1
  jobs="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/jobs"
  local dirs=()
  case "$id" in
    '' | -) ;;
    *) dirs+=("$jobs/$id/tmp/implement-issue/$issue" "$jobs/$id/tmp/notes") ;;
  esac
  if [ "${#dirs[@]}" -eq 0 ] || [ ! -d "$jobs/$id" ]; then
    dirs+=("$_notes_common/implement-issue/$issue")
  fi
  for d in "${dirs[@]}"; do
    if [ -n "$(find "$d" -type f -print -quit 2>/dev/null)" ]; then
      echo "$d"
      return 0
    fi
  done
  echo "${dirs[0]}"
}

notes_job_dirs() {
  local issue="$1" id="${2:-}" jobs
  case "$id" in
    '' | -) return 0 ;;
  esac
  jobs="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/jobs"
  echo "$jobs/$id/tmp/implement-issue/$issue"
  echo "$jobs/$id/tmp/notes"
}
