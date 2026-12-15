#!/usr/bin/env bash
# notes.sh <issue> [<session>]
#
# Prints the directory of a worker's notes (brief.md, plan.md, log.md,
# result.md), as resolved by notes_dir in lib/notes.sh: the first of
# <jobs>/<session>/tmp/implement-issue/<issue>/, <jobs>/<session>/tmp/notes/
# and <git-common-dir>/implement-issue/<issue>/ (only once the job dir
# <jobs>/<session>/ is gone) that has files, else the first. Without a session only <git-common-dir>/implement-issue/<issue>/ is
# looked at. Run it from the coordinator's checkout. Exit 1 outside a git
# repo.
set -uo pipefail

issue="${1:?usage: notes.sh <issue> [<session>]}"
id="${2:-}"

here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib/notes.sh
. "$here/lib/notes.sh"
notes_dir "$issue" "$id"
