#!/usr/bin/env bash
# Set up a new Mac from this repo:
#
#   curl -fsSL https://raw.githubusercontent.com/ksysoev/dotfiles/main/bootstrap.sh | DOTFILES_PROFILE=home bash
#
# DOTFILES_PROFILE (home or work) picks the machine's profile and is saved, so
# later runs can leave it out. Without one given or saved, the script stops
# before changing anything.
#
# 1. Installs the Xcode Command Line Tools (git, compilers) without the GUI dialog
# 2. Installs mise
# 3. Runs `mise bootstrap -E <profile>`, which clones this repo to
#    ~/Documents/Dev/dotfiles and applies .config/mise/config.toml plus the
#    profile's config.<profile>.toml: packages, repos, dotfiles, macOS settings,
#    tools and the bootstrap task. With a terminal, it first asks for the
#    profile's [vars] that have no saved answer (the work git identity).
#
# Safe to run again. Extra arguments go to `mise bootstrap` (e.g. --dry-run).
set -euo pipefail

REPO_URL="${DOTFILES_REPO:-https://github.com/ksysoev/dotfiles.git}"
REPO_DIR="$HOME/Documents/Dev/dotfiles"
# Where `mise bootstrap --save-env` keeps the profile (~/.config/mise links into the repo).
SAVED_ENV_FILE="${MISE_CONFIG_DIR:-$HOME/.config/mise}/miserc.local.toml"

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

# $1 starts the message; the rest is the same as the guard hook in .config/mise/config.toml.
profile_error() {
  cat >&2 <<EOF
$1 (home or work). Run:
  curl -fsSL https://raw.githubusercontent.com/ksysoev/dotfiles/main/bootstrap.sh | DOTFILES_PROFILE=home bash
or, once mise is installed: mise bootstrap -E home --save-env
EOF
  exit 1
}

# Prints the environment saved in miserc.local.toml (mise writes env = ["home"]), if any.
# Only the first name is read; the guard hook rejects a list of several.
saved_profile() {
  [[ -f "$SAVED_ENV_FILE" ]] || return 0
  sed -n "s/^[[:space:]]*env[[:space:]]*=[[:space:]]*\[[[:space:]]*[\"']\([^\"']*\)[\"'].*/\1/p" "$SAVED_ENV_FILE" | head -n1
}

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "bootstrap.sh is for macOS" >&2
  exit 1
fi
# macOS 15+ ships /usr/bin/jq (used by the dotfiles backup hook).
if (($(sw_vers -productVersion | cut -d. -f1) < 15)); then
  echo "bootstrap.sh needs macOS 15 or later (found $(sw_vers -productVersion))" >&2
  exit 1
fi

# --- 0. Profile ----------------------------------------------------------------
# Checked first, so a missing or mistyped profile changes nothing.
save_env=()
if [[ -n "${DOTFILES_PROFILE:-}" ]]; then
  profile="$DOTFILES_PROFILE"
  save_env=(--save-env)
else
  profile="$(saved_profile)"
  [[ -n "$profile" ]] || profile_error "No dotfiles profile selected"
fi
case "$profile" in
  home | work) ;;
  *) profile_error "Unknown dotfiles profile '$profile'" ;;
esac

# --- 1. Xcode Command Line Tools ---------------------------------------------
if ! xcode-select -p >/dev/null 2>&1; then
  log "Installing Xcode Command Line Tools (needs sudo)"
  # This marker file makes softwareupdate list the CLT package.
  marker=/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress
  touch "$marker"
  trap 'rm -f "$marker"' EXIT # remove it even if a step below fails
  # macOS's own sort supports -V (version order).
  label="$(softwareupdate --list 2>/dev/null |
    sed -n 's/^\* Label: \(Command Line Tools.*\)$/\1/p' | sort -V | tail -n1)" || true
  if [[ -n "$label" ]]; then
    # On failure, fall through to the GUI installer below instead of exiting.
    sudo softwareupdate --install "$label" --verbose || true
  fi
  rm -f "$marker"
  trap - EXIT
  if ! xcode-select -p >/dev/null 2>&1; then
    # Fall back to the GUI installer and wait for it.
    xcode-select --install || true
    echo "Finish the Command Line Tools install in the dialog, then run this script again." >&2
    exit 1
  fi
fi

# --- 2. mise -----------------------------------------------------------------
export PATH="$HOME/.local/bin:$PATH"
if ! command -v mise >/dev/null; then
  log "Installing mise"
  curl -fsSL https://mise.run | sh
fi

# --- 3. mise bootstrap -------------------------------------------------------
log "Running mise bootstrap (profile: $profile)"
# Clones the repo on the first run and reuses the checkout afterwards. mise
# requires --from to match the checkout's origin exactly (SSH and HTTPS differ),
# so an existing checkout's own origin is used.
if [[ -d "$REPO_DIR/.git" ]]; then
  REPO_URL="$(git -C "$REPO_DIR" remote get-url origin)"
fi
# --prompt-vars asks once for the profile's [vars] (the work git identity). Under
# `curl | bash` stdin is this script, so mise reads answers from the terminal.
if { : </dev/tty; } 2>/dev/null; then
  mise bootstrap --yes --prompt-vars -E "$profile" ${save_env[@]+"${save_env[@]}"} \
    --from "$REPO_URL" --from-dir "$REPO_DIR" --config-dir .config/mise "$@" </dev/tty
else
  mise bootstrap --yes -E "$profile" ${save_env[@]+"${save_env[@]}"} \
    --from "$REPO_URL" --from-dir "$REPO_DIR" --config-dir .config/mise "$@"
fi
# The rendered identity has a [user] section only once every work var is set
# (no terminal, or an empty answer, leaves some unset).
if [[ "$profile" == work ]] && ! grep -qs '^\[user\]' "$HOME/.config/git-profile/identity"; then
  log "The work git identity isn't complete, so git can't commit yet. In a terminal, run:"
  echo "  mise vars prompt && mise bootstrap --only files"
fi

log "Done. Log out and back in so keyboard and other macOS settings take effect."
