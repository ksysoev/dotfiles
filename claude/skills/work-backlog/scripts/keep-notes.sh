#!/usr/bin/env bash
# keep-notes.sh <issue> <session>
#
# Run it before `claude rm <session>`: that deletes the worker's job dir
# (<jobs>/<session>/), and with it any notes the worker kept there. Copies
# the worker's notes directory, as notes_dir in lib/notes.sh resolves it,
# into <git-common-dir>/implement-issue/<issue>/, where later readers expect
# them, and prints one line:
#
#   kept <issue> <dir>            the notes are already there: nothing copied
#   copied <issue> <dest> from <src>
#                                 copied from the job dir (every file,
#                                 result.<k>.md and merge-fix-*.md included)
#                                 and checked; the source is left as it is
#   none <issue> -                the worker left no notes: nothing to keep
#   keep-failed <issue> <reason>  exit 1: the copy failed and nothing was
#                                 changed in .git; don't remove the worker,
#                                 or its notes are lost
#
# Safe to repeat: after a copy the .git directory has files, so notes_dir
# finds it first and a second run prints `kept`. The copy goes to a temporary
# directory next to the destination and is renamed into place only once it
# matches the source, so a failed run leaves no partial notes in .git. Run it
# from the coordinator's checkout (not isolated: it can write to .git).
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

if [ -z "$(find "$src" -type f -print -quit 2>/dev/null)" ]; then
  echo "none $issue -"
  exit 0
fi
if [ "$src" = "$dest" ]; then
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
# notes_dir found no files in dest (at most an empty dir): set it aside, and
# put it back if the copy can't take its place.
old=""
if [ -e "$dest" ]; then
  old="$tmp.old"
  mv "$dest" "$old" 2>/dev/null || fail "cannot replace the empty $dest"
fi
if ! mv "$tmp" "$dest" 2>/dev/null; then
  [ -n "$old" ] && mv "$old" "$dest" 2>/dev/null
  fail "cannot move the copy to $dest"
fi
[ -n "$old" ] && rm -rf "$old"
echo "copied $issue $dest from $src"
