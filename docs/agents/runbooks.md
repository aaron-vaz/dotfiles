# Runbooks

Numbered steps for the tasks that repeat. Rules and reasons live in the linked docs; this file only sequences them. Never run `bin/up` in any of these: it pulls the repo and upgrades the whole machine with `sudo` (see [install.md](install.md)).

## Add an Arch package

1. Confirm the package is in an official repo. The AUR does not belong in `arch/arch_packages`. A hit prints its repo (`core`, `extra` or `multilib`); no output means no such package:

   ```sh
   curl -s 'https://archlinux.org/packages/search/json/?name=<package>' | grep -o '"repo": "[a-z-]*"'
   ```

2. Add the name to `arch/arch_packages` on its own line, in alphabetical order. Comments (`#`) and blank lines are allowed.
3. Do not add `rust`: it conflicts with `rustup`, which is on the list. `arch/install.sh` already leaves `rustup` out when `rust` is installed (see [arch/AGENTS.md](../../arch/AGENTS.md)).
4. Verify. On an Arch machine:

   ```sh
   ./install --only arch --no-update
   ```

   Anywhere else, run the installer against a stub `pacman` and `sudo`, as [testing.md](testing.md) describes. The stub prints the list that pacman would receive; the new name must be in it:

   ```sh
   tmp=$(mktemp -d); mkdir "$tmp/bin" "$tmp/home"
   printf '#!/bin/sh\n[ "$1" = -Qq ] && exit 1\necho "pacman $*"; cat\n' > "$tmp/bin/pacman"
   printf '#!/bin/sh\nexec "$@"\n' > "$tmp/bin/sudo"
   chmod +x "$tmp/bin/pacman" "$tmp/bin/sudo"
   HOME=$tmp/home PATH=$tmp/bin:$PATH ./install --only arch --no-update
   ```

5. Run `sh arch/test-pacman-install.sh`: it covers the installers with and without Omarchy against stubs.
6. Commit as `feat(arch): ...`, staging only `arch/arch_packages`.

Pitfalls: one name that is not in an official repo makes `pacman -S` fail for the whole list. On Omarchy the install stops with "run 'omarchy update', then rerun this installer" when a package it would touch is behind the package database: run `omarchy update` in a terminal, then `./install --only arch --no-update` again. Do not work around it with `OMARCHY_ALLOW_DIRECT_PACMAN=1`.

## Add a macOS CLI tool

1. Confirm the formula exists: `brew info <formula>`.
2. Add `brew "<formula>"` to `homebrew/Brewfile`, in alphabetical order.
3. Apply it:

   ```sh
   ./install --only homebrew --no-update
   ```

4. Verify: `brew bundle check --file=homebrew/Brewfile` prints that the dependencies are satisfied.

`up` only updates what is installed and never installs, so a new Brewfile line reaches a machine only through `./install` (see [modules.md](modules.md)). If the tool also belongs on Arch, add it to `arch/arch_packages` too.

## Add a macOS GUI app

1. Confirm the cask exists: `brew info --cask <cask>`.
2. Add the line `cask "<cask>"` to `homebrew/Brewfile.apps`, in alphabetical order. Keep the exact form: `homebrew/install.sh` reads names with a `sed` pattern that matches only lines of the form `cask "name"`, so a trailing comment hides the line from the picker.
3. Install it on this machine. Apps are per machine: the picker (or `DOTFILES_CASKS`) writes the choice to the untracked `~/.Brewfile`, and `homebrew/install.sh` asks only when `~/.Brewfile` does not exist. So a new cask does not appear for a machine that already has one. Either add the same `cask "<cask>"` line to `~/.Brewfile` and run the install, or delete `~/.Brewfile` and answer again:

   ```sh
   ./install --only homebrew --no-update                          # picker, needs a terminal
   DOTFILES_CASKS=all ./install --only homebrew --no-update       # every cask in Brewfile.apps
   DOTFILES_CASKS=none ./install --only homebrew --no-update      # no apps
   DOTFILES_CASKS=firefox,maccy ./install --only homebrew --no-update   # these only
   ```

4. Verify: `brew list --cask <cask>`, and `grep <cask> ~/.Brewfile`.

Pitfalls: with no `DOTFILES_CASKS` and no terminal, `homebrew/install.sh` skips the apps and writes no `~/.Brewfile`. A name not in `Brewfile.apps` is rejected with `unknown cask`. Do not run this on Linux: the apps part runs only on macOS.

## Add a module

Rules for what `install.sh`, `update.sh` and the zsh files must do are in [modules.md](modules.md). The steps:

1. Create `<tool>/` at the repo root. Use the tool's name.
2. Add `<tool>/install.sh` with a `#!/bin/sh` shebang (`#!/usr/bin/env bash` if it needs bash) and `chmod +x <tool>/install.sh`. `install` runs it with `bash -e` from the repo root, with `$DOTFILES` set. Make it idempotent and quiet on an unsupported platform.
3. Optional: `<tool>/update.sh`. `bin/up` sources it in zsh. It updates and never installs, and it must not `exit`.
4. Optional zsh files: `path.zsh`, `<name>.zsh` or `completion.zsh` (when each loads: [modules.md](modules.md)). Guard any command with `command -v`.
5. Check that the installer finds it, and the syntax:

   ```sh
   ./install --list | grep -x <tool>
   sh -n <tool>/install.sh        # bash -n for a bash script
   zsh -n <tool>/*.zsh
   ```

6. Test the install against stubs and a temporary `HOME`, never against the real machine: [testing.md](testing.md). Run it twice to prove it is idempotent:

   ```sh
   ./install --only <tool> --no-update
   ```

7. Commit as `feat(<tool>): ...`, staging only the new files.

Pitfall: `homebrew` always runs first and the rest run alphabetically. A module that needs another one's output must sort after it (see "Module order" in [install.md](install.md)). A directory with only `update.sh` is updated by `up` but is not listed by `./install --list`.

## Set up a new machine

1. Install `git`. On a fresh machine there is no SSH key, so clone over https, anywhere you like. `.zshrc` finds the repo through its own symlink; the fallback is `~/Code/shell/dotfiles`:

   ```sh
   git clone <https-url-of-this-repo> ~/Code/shell/dotfiles
   cd ~/Code/shell/dotfiles
   ```

2. Set the answers for the prompts first. The ones that exist (the git ones are in `git/install.sh`, the others in the module named):

   | Variable | Effect |
   |----------|--------|
   | `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL` | write `git/gitconfig.local.symlink` without asking; with no terminal and no values, `git/install.sh` fails |
   | `DOTFILES_CASKS` | macOS apps: `all`, `none` or `name,name` |
   | `DOTFILES_CHSH=no` | Linux: print the `chsh` command instead of running it (it asks for a password) |
   | `DOTFILES_DOCKER=no` | Linux: skip the docker daemon and group setup |
   | `DOTFILES_EXTENSIONS_DIR` | move `~/.dotfiles.d`; set it in `~/.zshenv` ([extensions.md](extensions.md)) |

3. Install. A person picks modules in fzf; an agent names them. Add `--no-update` unless a full machine upgrade is wanted:

   ```sh
   ./install                                   # fzf picker, all selected
   ./install -y --no-update                    # every module, no prompt
   ./install --skip arch,vscode --no-update    # all but these
   ```

   The git identity ends up in `git/gitconfig.local.symlink` (gitignored, linked to `~/.gitconfig.local`). To change it later, edit that file. The template is `git/gitconfig.local.symlink.example`.
4. Put machine-specific shell settings (exports, tokens, aliases) in `~/.localrc`. `.zshrc` sources it last and the repo never tracks it. Never put them in a module: the repo is public.
5. Extensions (work tools and such) are separate clones in `~/.dotfiles.d/<extension>`:

   ```sh
   git clone <url> ~/.dotfiles.d/<extension>
   ./install --only <extension>/<module> --no-update
   ```

6. Open a new terminal. Verify: `echo $DOTFILES` prints the repo path, and `./install --list` lists the modules.

Linux and Omarchy:

- Linux logs in with bash. `zsh/install.sh` runs `chsh -s` only with a terminal; otherwise it prints the command. Log out and in afterwards.
- `arch` runs before `docker`. The docker module needs sudo and a running systemd, and the group applies after the next login ([modules.md](modules.md)).
- `linux/omarchy.zsh` ports Omarchy's bash environment into zsh, and does nothing without Omarchy.
- `tmux/install.sh` moves an Omarchy `~/.config/tmux/tmux.conf` aside as `tmux.conf.pre-dotfiles`, because it loads after `~/.tmux.conf` and overrides it.
- On Omarchy, `up` runs `omarchy-update` instead of a direct `pacman -Syu`, which Omarchy's pacman hook aborts. It needs a terminal.
- On Omarchy, the installers (`arch`, `gh`) check first whether the install would upgrade an installed package, which the same hook aborts, and stop with a message to run `omarchy update` ([arch/AGENTS.md](../../arch/AGENTS.md)).

## Change the docker module

Rules and skips are in [modules.md](modules.md) ("Services and groups") and [docker/AGENTS.md](../../docker/AGENTS.md).
