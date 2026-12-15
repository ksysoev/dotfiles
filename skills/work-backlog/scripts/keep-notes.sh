#!/usr/bin/env bash
# keep-notes.sh <issue> <session>
#
# Run it before `claude rm <session>`: that deletes the worker's job dir
# (<jobs>/<session>/), and with it any notes the worker kept there. Copies
# the worker's notes directory, as notes_dir in lib/notes.sh resolves it (the
# job dir first, then .git), into <git-common-dir>/implement-issue/<issue>/,
# where later readers expect them, and prints one line:
#
#   kept <issue> <dir>            the notes are already there: nothing copied
#   copied <issue> <dest> from <src>
#                                 copied from the job dir (every file,
#                                 result.<k>.md and merge-fix-*.md included)
#                                 and checked; the source is left as it is
#   none <issue> -                the worker left no notes: nothing to keep
#   keep-failed <issue> <reason>  exit 1: the copy failed and nothing was
#                                 changed in .git (unless <reason> says where
#                                 an earlier attempt's notes were left);
#                                 don't remove the worker, or its notes are
#                                 lost
#   keep-failed <issue> notes split between <dir1> and <dir2>
#                                 exit 1: both job-dir locations
#                                 (tmp/implement-issue/<issue>/ and
#                                 tmp/notes/) have files; nothing is copied
#                                 and .git is unchanged. Merge them by hand
#                                 into one and run it again
#
# An earlier attempt's notes already in .git (from a worker removed before
# the issue was launched again) are not deleted: once the copy is checked,
# that directory is renamed to <issue>.prev-<UTC timestamp>[-<k>]/ next to
# it, unchanged, and the copy takes its place. notes_dir never reads it.
#
# Safe to repeat: after a copy the .git directory matches the job dir (or,
# once the job dir is gone, is what notes_dir finds), so a second run prints
# `kept`. The copy goes to a temporary directory next to the destination and
# is renamed into place only once it matches the source, so a failed run
# leaves no partial notes in .git. Run it from the coordinator's checkout
# (not isolated: it can write to .git).
set -uo pipefail

issue="${1:?usage: keep-notes.sh <issue> <session>}"
id="${2:?missing session id}"

here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib/notes.sh
. "$here/lib/notes.sh"

if ! src="$(notes_dir "$issue" "$id")"; then
  echo "keep-failed $issue not in a git repo"
  exit 1
fi
dest="$_notes_common/implement-issue/$issue"

# has_files <dir>: true if <dir> holds at least one file.
has_files() {
  [ -n "$(find "$1" -type f -print -quit 2>/dev/null)" ]
}

# Notes split between the two job-dir locations: copying only the one
# notes_dir finds would lose the other at claude rm, so refuse instead and
# leave both, and .git, as they are.
split=()
while IFS= read -r d; do
  has_files "$d" && split+=("$d")
done < <(notes_job_dirs "$issue" "$id")
if [ "${#split[@]}" -eq 2 ]; then
  echo "keep-failed $issue notes split between ${split[0]} and ${split[1]}"
  exit 1
fi

if ! has_files "$src"; then
  echo "none $issue -"
  exit 0
fi
if [ "$src" = "$dest" ]; then
  echo "kept $issue $dest"
  exit 0
fi
# Copied by an earlier run: the job dir is left as it is, so it is found
# first again.
if has_files "$dest" && diff -rq "$src" "$dest" >/dev/null 2>&1; then
  echo "kept $issue $dest"
  exit 0
fi

tmp=""
# fail <reason>: removes the temporary copy and reports the failure.
fail() {
  [ -n "$tmp" ] && rm -rf "$tmp"
  echo "keep-failed $issue $1"
  exit 1
}

mkdir -p "$_notes_common/implement-issue" 2>/dev/null ||
  fail "cannot create $_notes_common/implement-issue"
tmp="$(mktemp -d "$_notes_common/implement-issue/.keep-$issue.XXXXXX" 2>/dev/null)" ||
  fail "cannot write to $_notes_common/implement-issue"
chmod 755 "$tmp" 2>/dev/null
cp -Rp "$src/." "$tmp/" 2>/dev/null || fail "cannot copy $src"
diff -rq "$src" "$tmp" >/dev/null 2>&1 || fail "the copy of $src differs from it"
# Set dest aside, and put it back if the copy can't take its place: an
# earlier attempt's notes are kept as a .prev-<timestamp> sibling, an empty
# dir is removed once the copy is in place.
old=""
prev=""
if [ -e "$dest" ]; then
  if has_files "$dest"; then
    base="$dest.prev-$(date -u +%Y%m%dT%H%M%SZ)"
    old="$base"
    k=1
    while [ -e "$old" ]; do
      k=$((k + 1))
      old="$base-$k"
    done
    prev="$old"
  else
    old="$tmp.old"
  fi
  mv "$dest" "$old" 2>/dev/null || fail "cannot move $dest aside"
fi
if ! mv "$tmp" "$dest" 2>/dev/null; then
  if [ -n "$prev" ] && ! mv "$prev" "$dest" 2>/dev/null; then
    fail "cannot move the copy to $dest; the earlier notes are left in $prev"
  fi
  [ -n "$old" ] && [ -z "$prev" ] && mv "$old" "$dest" 2>/dev/null
  fail "cannot move the copy to $dest"
fi
[ -n "$old" ] && [ -z "$prev" ] && rm -rf "$old"
echo "copied $issue $dest from $src"
