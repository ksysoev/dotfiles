#!/usr/bin/env bash
# pre-dotfiles hook for `mise bootstrap`.
#
# mise refuses to replace a real file with a [dotfiles] symlink, and its
# --force-dotfiles flag deletes the file without a backup. This hook moves
# anything that would block a symlink aside to <target>.bak.<timestamp>, so
# the dotfiles step can then link cleanly and nothing is lost.
#
# Symlinks are left alone: mise replaces a link that points elsewhere (or
# nowhere, like one into a folder the repo has moved) by itself, and a link
# holds no content. Backing one up would only leave a stale <target>.bak.*
# link behind, e.g. next to the skills in ~/.claude/skills.
set -euo pipefail

if ! command -v jq >/dev/null; then
  echo "backup-conflicts: jq not found (ships with macOS 15+)" >&2
  exit 1
fi

stamp="$(date +%Y%m%d-%H%M%S)"

# One line per symlink entry: its absolute target
mise dot status --json |
  jq -r --arg home "$HOME" '
    .files[]
    | select(.mode == "symlink")
    | .target | sub("^~"; $home)' |
  while IFS= read -r target; do
    # Nothing there yet, or a link (right or wrong) mise can replace: nothing to back up.
    [[ -e "$target" || -L "$target" ]] || continue
    [[ -L "$target" ]] && continue

    backup="$target.bak.$stamp"
    if [[ -e "$backup" || -L "$backup" ]]; then
      echo "backup-conflicts: refusing, $backup already exists" >&2
      exit 1
    fi
    mv -- "$target" "$backup"
    echo "backup   ${target/#$HOME/~} -> ${backup/#$HOME/~}"
  done
