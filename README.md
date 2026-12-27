# dotfiles

Configuration for my macOS dev machine, applied with
[`mise bootstrap`](https://mise.jdx.dev/bootstrap.html).
[`.config/mise/config.toml`](.config/mise/config.toml) declares what every machine gets, and
the [profile](#profiles) file adds the rest. Entries marked *(home)* are in
[`config.home.toml`](.config/mise/config.home.toml), so work machines don't get them:

| Section | What it manages |
|---|---|
| `[tools]` | Runtimes and CLI tools (go, node, python, java, groovy, starship, terraform, kubectl, aws-cli, claude, mmdflux; wsget *(home)*), pinned per machine in the gitignored `mise.lock` (`mise.home.lock` for the home ones) |
| `[bootstrap.packages]` | Homebrew formulae, taps and casks (mise installs them; no `brew` needed), including the 0xProto Nerd Font; hugo, imagemagick and img2pdf *(home)* |
| `[bootstrap.repos]` | Zsh plugins, as plain git checkouts in `~/.local/share/zsh/plugins` |
| `[dotfiles]` | Symlinks from `$HOME` into this repo (zsh, git, Neovim, starship, Ghostty, Claude Code settings), plus the `PATH` line in `~/.zprofile`; the git identity, the [skills](#skills) for every coding agent (`~/.agents/skills` and `~/.claude/skills`), the [Kiro CLI permissions](#kiro-cli-permissions) and [settings](#kiro-cli-settings), and the `~/.ssh/config` block *(home)* |
| `[vars]`, `[bootstrap.files]` | The [git identity](#git) *(work)*: asked for once, rendered into `~/.config/git-profile/` |
| `[bootstrap.mise_shell_activate]` | mise shims in `~/.zprofile` for login shells and GUI apps |
| `[bootstrap.macos.launchd.agents]` | Loads SSH keys from the macOS Keychain into the agent at login |
| `[bootstrap.settings.macos.*]` | Dock, Finder, key repeat, dark mode, hot corner, Caps Lock → Control |
| `[bootstrap.hooks]` | Checks the profile; backs up files that would block a symlink; syncs SSH keys with iCloud Drive *(home)* |
| `[tasks.bootstrap]` | Final step: Neovim plugins at their `lazy-lock.json` versions |

## Setting up a new Mac

Requires macOS 15 or later. Pick the [profile](#profiles), `home` or `work`:

```sh
curl -fsSL https://raw.githubusercontent.com/ksysoev/dotfiles/main/bootstrap.sh | DOTFILES_PROFILE=home bash
```

[`bootstrap.sh`](bootstrap.sh):
1. checks the profile, and stops before changing anything if none is given or saved,
   or if the name is unknown;
2. installs the Xcode Command Line Tools (asks for your password);
3. installs mise into `~/.local/bin`;
4. runs `mise bootstrap -E <profile> --save-env --prompt-vars --from <this repo>`. That clones
   the repo to `~/Documents/Dev/dotfiles`, links `~/.config/mise` to `.config/mise/`, saves the
   profile and applies everything in the table above plus the profile's own file. On a work
   machine it first asks for the [work git identity](#git).

Then **log out and back in** so the keyboard and other macOS settings take effect.

To see what would happen first, run the script with `--dry-run` (keep `DOTFILES_PROFILE`:
a dry run saves nothing). After a real run, running it again without `DOTFILES_PROFILE`
reuses the saved profile.

If a real file is already where a symlink should go (for example a `~/.zshrc` an
installer created), the hook moves it to `<name>.bak.<timestamp>` before linking.
Nothing is deleted. A symlink that points somewhere else is simply replaced.

## Profiles

Every machine runs under one profile: `home` for a personal Mac or `work` for a work Mac.
`config.toml` holds what every machine gets. The profile adds its own file on top:
[`config.home.toml`](.config/mise/config.home.toml) or
[`config.work.toml`](.config/mise/config.work.toml) (mise's `config.<env>.toml`, selected with `-E`).

The profile is saved per machine in `~/.config/mise/miserc.local.toml` (`env = ["home"]`), so
every mise command, `mise bootstrap --update` included, uses it without `-E`. That file is
gitignored. So are the lockfiles (`mise.lock` and the profile's `mise.<env>.lock`): each
machine pins its own versions and keeps them until `mise upgrade` is run there.

| Task | Command |
|---|---|
| Pick a profile on a new Mac | `curl -fsSL …/bootstrap.sh \| DOTFILES_PROFILE=work bash` (see [above](#setting-up-a-new-mac)) |
| Existing machine set up before profiles (one time) | `mise bootstrap -E home --save-env` |
| See which profile this machine uses | `mise config ls`: the list includes `config.home.toml` or `config.work.toml`. Every `mise bootstrap` run also prints `dotfiles profile: <name>` |
| Preview another profile without switching | `mise bootstrap -E work plan` |

To add something only one profile gets, put it in that profile's file, in the same section
`config.toml` would use (`[tools]`, `[bootstrap.packages]`, `[dotfiles]`, …), then run
`mise bootstrap`. Hooks add up: a profile's `[bootstrap.hooks.<phase>]` runs after the one in
`config.toml` instead of replacing it.

| Profile | What only it gets |
|---|---|
| `home` | The personal git identity; wsget; hugo, imagemagick, img2pdf; Kiro CLI and its [permissions file](#kiro-cli-permissions) and [settings](#kiro-cli-settings); the [skills](#skills) from `skills/`, linked into `~/.agents/skills` and `~/.claude/skills`; the SSH key sync hook and the `~/.ssh/config` block |
| `work` | The work git identity, from values asked for on the first bootstrap |

To switch a machine to the other profile, first remove what the old profile's files created,
then apply and save the new one:

```sh
mise bootstrap unapply home              # dotfiles, files and services of config.home.toml
mise bootstrap -E work --save-env
```

`unapply` doesn't remove packages or repositories; it prints how to clean those up.

Without exactly one profile, `home` or `work`, `mise bootstrap` and `mise bootstrap --update`
stop before changing anything, with the same message `bootstrap.sh` prints (`--update` pulls
the repo first). The check is a `pre-packages` hook, so it has limits:
- `mise bootstrap plan` and `mise bootstrap status` don't run hooks. They still work without a
  profile and show the base config only.
- A run that skips packages (for example `--only dotfiles`) skips the check too.
- It runs first only while packages are the first part the config applies. Parts mise runs
  earlier (`[bootstrap.accounts]`, `[bootstrap.plugins]`, `[bootstrap.files]` with
  `phase = "pre-packages"`) would apply before the check.

## Everyday use

All commands work from any directory.

| Command | What it does |
|---|---|
| `mise bootstrap plan` | Shows what applying would change |
| `mise bootstrap status --missing` | Drift check: lists every part, exits 1 if anything differs |
| `mise bootstrap` | Applies the config (safe to re-run) |
| `mise bootstrap --update` | Pulls this repo, then applies it |
| `mise bootstrap --only dotfiles,repos` | Applies only some parts |

### Updating mise itself

mise is installed in `~/.local/bin` by its own installer, not by Homebrew. Update it with
`mise self-update`.

### Changing tools

`~/.config/mise` is a symlink into this repo, so mise's own commands edit the tracked files:

```sh
mise use -g ripgrep@latest         # add a tool (writes config.toml + mise.lock)
mise outdated                      # updates within the configured ranges
mise outdated --bump               # include versions outside them (e.g. python 3.11 -> 3.15)
mise upgrade                       # upgrade and update mise.lock
```

`mise use -g` always writes the shared `config.toml`. For a home-only or work-only tool, add
the line to `[tools]` in `config.home.toml` or `config.work.toml` by hand, then run
`mise lock --global` to pin it in that profile's `mise.<env>.lock` on this machine.

Commit `.config/mise/` afterwards.

### Changing packages

Add or remove a `"brew:<formula>"` / `"brew-cask:<cask>"` line in `[bootstrap.packages]`
of `config.toml` (every machine) or of `config.home.toml` / `config.work.toml` (one profile),
then run `mise bootstrap --only packages`. Tap formulae use the full name
(`"brew:ksysoev/wsget/wsget"`).

- Removing a line does **not** uninstall the package. Run
  `mise bootstrap packages prune --manager brew --dry-run` to see unlisted packages.
- `mise bootstrap packages upgrade` upgrades them.

### Adding a dotfile

1. Put the file in the repo at the same path it has under `$HOME`.
2. Add it to `[dotfiles]` with a `~/` source path:
   `"~/.config/foo" = { source = "~/Documents/Dev/dotfiles/.config/foo" }`.
   Relative sources don't work here: they resolve against the `~/.config/mise`
   symlink and produce a link that points at itself.
3. Run `mise bootstrap --only dotfiles`.

### Git

Git reads `~/.config/git/`, which is a symlink to [`.config/git/`](.config/git/):

| File | Purpose |
|---|---|
| `config` | Everything but identity: SSH commit signing, the gh credential helper, the SSH `insteadOf` rewrite, LFS, pull and push. Includes the profile's identity file last |
| `ignore` | Global gitignore (git's default location, so there's no `core.excludesfile`) |
| `home/identity`, `home/allowed_signers` | The home profile's identity, linked into `~/.config/git-profile/` |

Name, email, signing key and allowed signers come from `~/.config/git-profile/`, outside the
repo, so nothing a profile writes there shows up in `git status`:

| File | Home | Work |
|---|---|---|
| `identity` | Symlink to `home/identity` | Rendered from mise `[vars]` (`[bootstrap.files]` in `config.work.toml`) |
| `allowed_signers` | Symlink to `home/allowed_signers` | Rendered from the same vars |

`config` sets `user.useConfigOnly` and no signing key. A machine without an identity (no file, or
work values not given yet) can't commit at all, rather than commit or sign as the wrong person.
`git config --show-origin --get user.email` shows which file the email comes from.
`~/.config/git` follows the checkout, so update an existing machine with `mise bootstrap --update`
(pull and apply in one go): after a plain `git pull` of a change like this one, git has no
identity until the next `mise bootstrap`.

On a work machine, `mise bootstrap --prompt-vars` asks once for the work name, email and SSH
signing public key (the line from `~/.ssh/<key>.pub`). `bootstrap.sh` passes the flag whenever it
has a terminal, `curl | bash` included. mise saves the answers in `$MISE_STATE_DIR/vars.toml`
(normally `~/.local/state/mise/`), never in this repo, and doesn't ask again. An empty answer
isn't saved. Until all three have a value, the identity file lists the missing ones instead. If bootstrap
ran without a terminal, or to set them later:

```sh
mise vars prompt                                  # ask for the ones not answered yet
mise vars work_git_email=me@example.com           # change one answer
mise vars unset work_git_signingkey               # forget one, so `mise vars prompt` asks again
mise bootstrap --only files                       # re-render ~/.config/git-profile/
```

`mise bootstrap -E work plan` lists the two work files and whether they would change. `mise vars`
shows the saved values.

Keep `~/.gitconfig` absent. If it exists, git reads it after this config and
`git config --global` writes to it instead of the repo.

### SSH keys

The key sync and the `~/.ssh/config` block below are home-only: they live in
`config.home.toml`, and a work machine gets neither. The `ssh-load-keychain` LaunchAgent is
shared, and so is the git config, which uses SSH for GitHub and signs commits with the
profile's key: on a work machine, set up a key and its `~/.ssh/config` entry by hand, and give its
public key as the [work signing key](#git). The private
keys aren't in this repo. They're backed up to **iCloud Drive → `Backups/ssh`**,
and every `mise bootstrap` syncs them with
[`bootstrap/ssh-keys.sh`](bootstrap/ssh-keys.sh), run as a `post-dotfiles` hook:

| State | What happens |
|---|---|
| Key only in iCloud (a new Mac) | Restored to `~/.ssh` with `600` permissions. Files stored only in the cloud are downloaded first. |
| Key only in `~/.ssh` | Backed up to iCloud, but only if it has a passphrase |
| In both, identical | Nothing |
| In both, different | Warning; neither copy is overwritten |

The keys are encrypted with their passphrases. The passphrases themselves live in the macOS
Keychain, not in the backup. On a new Mac, run this once after bootstrap, unless iCloud
Keychain has already synced the passphrases (bootstrap tells you if it's needed):

```sh
ssh-add --apple-use-keychain ~/.ssh/github_ed25519 ~/.ssh/digitalocean_ed25519
```

After that:
- the `Host *` block that mise manages in `~/.ssh/config` sets `UseKeychain` and lists both keys;
- the `dev.mise.ssh-load-keychain` LaunchAgent loads them into the agent at every login,
  so git can sign commits right away.

To add a key, put it in `~/.ssh` with a passphrase, then add its name to the hook in
`[bootstrap.hooks.post-dotfiles]` and to the `~/.ssh/config` block, both in `config.home.toml`.

Host-specific entries stay in the part of `~/.ssh/config` that mise doesn't manage, and out of
this repo. Until the keys are in place, git can't sign commits or reach GitHub over SSH.
That includes `mise bootstrap --update`, because the git config rewrites GitHub URLs to SSH.

### Claude Code

`~/.claude/settings.json`, `~/.claude/CLAUDE.md` and `~/.claude/themes/` are symlinks to [`claude/`](claude/).
The active theme is `custom:tokyonight-moon` ([`claude/themes/tokyonight-moon.json`](claude/themes/tokyonight-moon.json)),
the Tokyo Night Moon palette LazyVim uses by default. Pick another in `/theme`.
The folder isn't named `.claude/`, because Claude Code would also load that as this repo's
own project settings. Sessions, history, caches and plugins stay local in `~/.claude`.

The personal skills are in [`skills/`](#skills), not in this folder.

If Claude Code ever replaces a symlink with a regular file when it saves settings,
`mise bootstrap status --missing` reports it. Copy the file back into `claude/` and run
`mise bootstrap --only dotfiles`.

### Skills

Personal skills live in [`skills/`](skills/), one folder per skill. They work on GitHub
issues and PRs, so only the home profile links them (`[dotfiles]` in `config.home.toml`).
Each skill is linked on its own, never the whole folder: Claude Code reserves
`~/.claude/skills/synced/` for claude.ai, and other tools may add their own skills to
`~/.agents/skills/`.

| Directory | Read by | Linked skills |
|---|---|---|
| `~/.agents/skills/<name>` | Codex, opencode, Kiro CLI (3.7.1+), Copilot CLI (1.0.11+) | The four shared ones: `implement-issue`, `plan-feature`, `plan-refactor`, `review-issues` |
| `~/.claude/skills/<name>` | Claude Code, and opencode too | All five: the shared ones and `work-backlog` |

Both links of a shared skill point to the same folder in `skills/`. opencode reads both
directories, so it finds each shared skill twice, through two links to the same folder.
`work-backlog` is Claude Code only: it starts and manages background Claude Code sessions
(`claude agents`, `claude logs`, `claude rm`), and its frontmatter `compatibility` says so.

| Skill | Use |
|---|---|
| `/plan-feature <requirements \| file \| issue>` | Requirements → codebase research → grilling rounds → one issue, or several grouped under a milestone (one per phase for large features) with GitHub dependencies |
| `/plan-refactor [path] [--focus <dims>]` | Code state → hotspot-ranked, read-only analysis of maintainability, abstractions, stability, performance and depth (shallow modules to deepen) → an independent verifier per finding → you pick → for depth findings, parallel interface designs under different constraints to choose from → contract-safe issues labelled `refactor` |
| `/review-issues [repo] [issue] [--milestone <m>]` | Goes through `needs-review` issues with you: read-only checks first, then dialog rounds per issue until it is rewritten ready to implement, closed, split or deferred |
| `/implement-issue <issue> [rounds]` | GitHub issue → plan → branch → review/fix rounds → manual check → PR → green CI |
| `/work-backlog [repo] [--milestone <m>] [--parallel <n>]` | Loops over the open backlog (or a milestone) in dependency order: one `/implement-issue` per issue in its own background session and worktree, waiting for merges to unblock the next wave |

Every skill sets `disable-model-invocation: true`, so it runs only when asked for by name.
Claude Code, opencode and Copilot honor that key; Codex ignores it, so each shared skill also
has an `agents/openai.yaml` with `policy.allow_implicit_invocation: false`. Kiro CLI (3.10)
ignores it too and may pick a skill for a plain request.

Kiro can't be made manual-only. In Kiro V3, `/plan-feature` isn't a separate path: the model
loads the skill with the same tool call (capability `skill`, matched by skill name) as an
implicit load. A `skill` deny rule would remove the skill from the model's catalogue, so the
slash menu would still list `/plan-feature` but the skill would never load. Instead, the
[Kiro permissions file](#kiro-cli-permissions) allows the four shared skills by name, so
`/plan-feature` loads without a "requires approval" prompt. The price: a plain request may
also load a shared skill without asking. Other skills still go to the Approve for me
classifier.

| Agent | Invoke a skill |
|---|---|
| Claude Code, Kiro CLI, Copilot CLI | `/plan-feature` |
| Codex | `$plan-feature`, or pick it from `/skills` |
| opencode | `@plan-feature` |

- Kiro CLI auto-loads skills only for its default agent. A custom agent sees them only
  through `skill://` entries in its `resources`.
- If `COPILOT_HOME` is set, Copilot CLI stops reading `~/.agents/skills`.

To add a skill:
1. Add its folder under `skills/`, with a `SKILL.md`.
2. Link it under `[dotfiles]` in `config.home.toml` (or `config.work.toml`, or `config.toml`
   for every machine):
   - shared with every agent: two lines,
     `"~/.agents/skills/<name>" = { source = "~/Documents/Dev/dotfiles/skills/<name>" }` and
     the same for `"~/.claude/skills/<name>"`, plus an `agents/openai.yaml` like the others
     so Codex doesn't start it on its own;
   - Claude Code only: just the `~/.claude/skills/<name>` line, and a `compatibility` line in
     the frontmatter saying why.
3. Run `mise bootstrap --only dotfiles`.

Frontmatter rules, so every agent loads the skill:
- `name` equals the folder name: lowercase letters, digits and hyphens, at most 64 characters.
- `description` is at most 1024 characters.
- Claude Code only keys (`allowed-tools`, `argument-hint`, `arguments`,
  `disable-model-invocation`) can stay: the other agents tolerate them.

#### Codex: make the notes dir writable

The shared skills keep their notes in the repo's git common dir
(`<git-common-dir>/<skill>/`, e.g. `.git/plan-feature/`). Codex's default
workspace-write sandbox keeps `.git` read-only, also when a linked worktree's `.git` file
points to it, so a skill that can't create its notes dir there stops before doing any
work. Add each repo's git common dir (`git rev-parse --path-format=absolute
--git-common-dir`) to the one `writable_roots` list in `~/.codex/config.toml`:

```toml
[sandbox_workspace_write]
writable_roots = [
  "/Users/me/Documents/Dev/dotfiles/.git",
  "/Users/me/Documents/Dev/other-repo/.git",
]
```

Or approve the write when Codex asks for it, each session.

### Kiro CLI permissions

On the home profile, `~/.kiro/settings/permissions.yaml` is a symlink to
[`kiro/permissions.yaml`](kiro/permissions.yaml). The folder isn't named `.kiro/`, because Kiro
would also load that as this repo's own workspace config. The rules apply in every project:

| Group | What it covers |
|---|---|
| `policies: [approve-for-me]` | Approve for me everywhere: workspace reads and edits and read-only shell run freely, and a classifier judges anything no rule settles |
| Allow | Shell: `git`, `gh` (`gh pr merge` included), `go`, `golangci-lint`, `fieldalignment`, `make`, `mise`, `npm`, `npx`, `node`, `python`, and file and search tools (`ls`, `cat`, `rg`, `fd`, `jq`, `mkdir`, `cp`, `mv`, `sed`, …). Skills: the four shared ones |
| Ask | Force pushes, `gh release`/`repo delete`/`repo edit`, `terraform apply`/`destroy`, `kubectl apply`/`delete`, `aws … delete…`, and any write to `kiro/` in this repo (file tools, or a shell command naming `kiro/permissions.yaml` or `kiro/settings/`) |
| Deny | Reading or writing `.env`, `.env.*`, `*.pem`, `*.key`, `~/.ssh/**`, `~/.aws/**`; `sudo`; `rm -rf` of `/` or `~` |

Kiro picks the strictest effect across all rules and scopes (deny > ask > allow > evaluate),
and keeps its own fixed rules on top: it always asks before writes to `.git/**`, and always
refuses writes to `~/.kiro/settings/`. Shell patterns support only `*`, and Kiro checks each
part of a compound command (`&&`, `|`, `;`) on its own. The per-workspace files Kiro writes
under `~/.kiro/workspace-roots/` stay untracked.

To change a rule, edit `kiro/permissions.yaml` yourself (an agent is asked first), then start
a new Kiro session. `/permissions` shows whether Approve for me is active. A prompt answered
with "All workspaces" saves its rule to the user-level file. Through the link, that shows up
as a git diff here: keep it or revert it, and commit. If `mise bootstrap status --missing`
reports that the link became a regular file, copy it back into `kiro/` and run
`mise bootstrap --only dotfiles`.

### Kiro CLI settings

On the home profile, the keys in [`kiro/cli.json`](kiro/cli.json) (the default model and the
agent engine) are merged into `~/.kiro/settings/cli.json`. That file isn't a symlink, because
Kiro replaces a link with a regular file whenever it saves a setting. Other keys Kiro writes
there are left alone and stay untracked.

To change a managed key, edit `kiro/cli.json` and run `mise bootstrap --only dotfiles`. A value
changed with `kiro-cli settings` lasts only until the next bootstrap, unless you copy it into
`kiro/cli.json`.

### macOS settings

To find a value to add, change it in System Settings, then compare
`defaults read <domain>` (or `defaults -currentHost read -g`) before and after.

- The Caps Lock remap is stored per keyboard model. The built-in keyboard is
  `0-0-0`, and the external one is `<vendor>-<product>-0`.
- Values macOS stores as reals (Dock sizes, key repeat) must be written as floats, such as `44.0`.
  Otherwise `status` reports them as different.
- mise never deletes preferences, and never restarts Dock or Finder. Log out, or run
  `killall Dock Finder` after a change.

Update Neovim plugins inside nvim with `:Lazy update`, then commit `lazy-lock.json`.

## Troubleshooting

- **A tool resolves to the wrong version.** Run `type -a <tool>`. The mise copy should come
  first. Then run `mise doctor`.
- **`mise bootstrap` stops at dotfiles with "refusing to overwrite".** Something replaced a
  link after the backup hook ran. Move the file away and re-run. Don't use
  `--force-dotfiles`: it deletes the file without a backup.
- **The keyboard remap doesn't work after bootstrap.** Log out and back in, or unplug and
  replug the keyboard.
