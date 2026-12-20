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

## Install mnemosyne on a new machine

The same on every machine (Mac, Omarchy, work laptop): mnemosyne goes next to the dotfiles checkout and `~/.agents` is never touched. Never run `bin/up`. Background: [install.md](install.md), "Where mnemosyne is cloned".

1. Optional proof that `~/.agents` stays untouched: `ls -lA ~/.agents > /tmp/agents.before` (skip when it does not exist).
2. Name the private KB store. The installer reads its git URL from this file and, without it, skips the private store with a warning. Mnemosyne's `docs/runbooks.md`, "Set up a new machine" (the repo sits next to this one), covers the rest:

   ```sh
   mkdir -p ~/.config/mnemosyne
   echo '<private-store-git-url>' > ~/.config/mnemosyne/private-url
   ```

3. Trust each git server in use (Mnemosyne's and the private store's): run `ssh -T git@<git-host>` once in a terminal, and compare the host key fingerprint with `ssh-keygen -F <git-host> -l` on a machine that already connects before you answer `yes`. The installer may have no terminal for the prompt, and an unknown host fails with `Host key verification failed`.
4. Install the module:

   ```sh
   ./install --only mnemosyne --no-update
   ```

   A path of your own instead: `MNEMOSYNE_DIR=/abs/path ./install --only mnemosyne --no-update` (absolute, outside this repo).
5. Verify: the output says `cloning mnemosyne to <parent of dotfiles>/mnemosyne` (or `updating mnemosyne at`) and ends with `mnemosyne installed`. `cat ~/.config/mnemosyne/root` prints that clone. `ls -lA ~/.agents | diff - /tmp/agents.before` prints nothing.
6. Updates: `up` fast-forwards the clone the alias file names. By hand: `git -C "$(head -n 1 ~/.config/mnemosyne/root)" pull --ff-only`.
7. Test the logic, not the machine: `bash mnemosyne/test-install.sh`.

Pitfalls: a plain directory already at the clone path is left alone with a warning: move it or set `MNEMOSYNE_DIR`. A machine whose install still comes from `~/.agents` is migrated by the same command: see the next runbook.

## Migrate a machine from ~/.agents

For a machine whose mnemosyne install comes from a clone at `~/.agents` (the old default), or from any clone that is not the one next to dotfiles. Never run `bin/up`.

1. Run the same command as a new machine: `./install --only mnemosyne --no-update`. The module sees the previous root (the alias file, else a clone at `~/.agents`) and runs `<clone>/install.sh --adopt` on the new clone.
2. Verify: the output has `migrated from <old> to <clone>` and ends with `mnemosyne installed`. `cat ~/.config/mnemosyne/root` and `readlink ~/.config/mnemosyne/home` print the new clone. `readlink ~/.claude/CLAUDE.md` points into it. The private KB store (`kb/private`) is now in the new clone.
3. A second `./install --only mnemosyne --no-update` runs a plain install and prints no `migrated` line.
4. The old clone is untouched and unused. Delete it yourself after you check it holds nothing you need; the installer never does.

Pitfalls: a `~/.agents` in the old dotfiles layout (the KB inside it, no `.git`) is not migrated by the module: follow Mnemosyne's runbook "Move an existing ~/.agents install to the new location" (`cutover.sh`).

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

## Add an Omarchy setting

Hyprland setting (Lua):

1. Read Omarchy's defaults in `/usr/share/omarchy/default/hypr/` first. Never edit them.
2. Put one `.lua` file per setting in `omarchy/hypr/`. Use `o.rebind` for a key that Omarchy already binds. The link makes the file live at once, so no reinstall is needed.
3. Validate. `hyprctl reload` prints `ok`, and `hyprctl configerrors` must print nothing:

   ```sh
   hyprctl reload && hyprctl configerrors
   ```

4. Commit as `feat(omarchy): ...`, staging only that file.

On a new machine, or after `omarchy refresh hyprland` drops the loader, run:

```sh
./install --only omarchy --no-update
```

Shell setting (`shell.json`, for example the idle times):

1. Find the key in Omarchy's defaults, `$OMARCHY_PATH/config/omarchy/shell.json`. Never edit that file.
2. Put one JSON fragment per setting in `omarchy/shell/`, holding only that key and nested like `shell.json`: `omarchy/shell/idle.json` is `{"idle": {"screensaver": 600, "lock": 1200}}`, pretty-printed with 2 spaces.
3. Apply it. The merge runs at install time, not live:

   ```sh
   ./install --only omarchy --no-update
   ```

4. Verify: `jq .idle ~/.config/omarchy/shell.json` prints the new values. A second install prints no `merging` line and leaves the file as it is.
5. Commit as `feat(omarchy): ...`, staging only the fragment.

Pitfall: machine-specific values (monitor connector names, per-host settings, and in `shell.json` the bar layout, plugins and dock pins) stay out of the repo, which is public. Keep them in `~/.config/hypr/`, an extension, or `shell.json` itself.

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

## Hand a brief to an agent on the remote Mac

`remote-session` copies a brief to the remote machine, makes a fresh git worktree of a repo there, starts an agent in tmux in it and tells you how to get in. It starts nothing headless and polls nothing: you stay present. Nothing is installed on the remote machine; `remote-session/remote.sh` and one adapter travel over ssh stdin.

1. Once per machine, put the settings in `~/.localrc` (untracked; the repo is public, so they never go in a tracked file):

   ```sh
   export REMOTE_SESSION_HOST=<user>@<host>
   export REMOTE_SESSION_REPO_BASE=<absolute path of the repo checkouts on the remote machine>
   export REMOTE_SESSION_HOST_FALLBACK=<user>@<ip>   # optional
   ```

   The remote machine has one address when it is plugged in (its `.local` name resolves to the wired address) and another on wifi (the name then still resolves to the dead wired address: "No route to host"), so set `REMOTE_SESSION_HOST` to the name and `REMOTE_SESSION_HOST_FALLBACK` to the wifi IP. Each invocation probes the name once (4 s), falls back only on a connect failure (timeout, no route, refused, unresolvable, host down; never on a host key or auth error), prints the fallback it chose to stderr and uses that one host for every ssh call. Both values must be `user@host` with only `A-Za-z0-9._-`.

   Unset, `remote-session` exits 2 and names the variable. Key auth must work without a prompt: `ssh -o BatchMode=yes $REMOTE_SESSION_HOST true`. A key with a passphrase needs `ssh-add` first.
2. Write the brief from the template below, in a file outside the repo.
3. Start:

   ```sh
   remote-session start --repo <repo-dir-name> --brief <file> [--slug <s>] [--base origin/main] [--agent tui|claude] [--agent-cmd 'CMD'] [--detach]
   ```

   stdout is the id (`<slug or repo>-<UTC yyyymmddHHMMSS>`); stderr is the access line. The remote side runs `git fetch origin` in the main checkout and nothing else there, then `git worktree add --no-track -b session/<id> $HOME/.remote-session/worktrees/<id> <base>`. The brief copy sits in `$HOME/.remote-session/briefs/<id>.md`, outside the repo. The tmux session is `rs-<id>`, started in the worktree under `caffeinate -i` when it exists.
4. Get in:
   - `claude` adapter (`--agent claude` or `REMOTE_SESSION_AGENT=claude`; `tui` is the default): the session is `claude remote-control --spawn=session --name <id> --permission-mode auto`. A new worktree is an untrusted folder: when the pane shows "Trust this folder?" the access line says so instead of a URL. Run `remote-session attach <id>`, answer it yourself (the script never does), and detach; the URL then shows in the pane. Open the printed URL, or the session in the Claude app, and paste the printed first-prompt line if the session does not start with a prompt. The client does not attach.
   - `tui` adapter (default): runs `REMOTE_SESSION_AGENT_CMD` (or `--agent-cmd`) with the first prompt as its final argument, then attaches your terminal unless `--detach`. Without an agent command `start` is refused on the client (exit 2, before any ssh) and leaves nothing behind. The tmux prefix and `d` detach and leave the agent running.
   - Any adapter: `remote-session attach <id>` attaches to the tmux session.
5. A follow-up brief goes to the session that is already open, not to a new worktree and not through hand-written ssh commands (`tui` adapter only):

   ```sh
   remote-session send <id> --brief <file> [--force]
   ```

   It copies the file to `$HOME/.remote-session/briefs/<id>-<UTC yyyymmddHHMMSS>.md` (the first brief stays, same permissions as `start`), then runs `tmux send-keys` on `rs-<id>`: `C-u` (clears a typed draft), one line naming the copied brief and saying that the session runs local commands, not ssh, then `Enter`. stdout is the remote brief path, stderr a short note. It refuses, exit 1 and a message, when the id is unknown, the tmux session is not running, the session runs the `claude` adapter, or the pane is not idle: idle means the last 8 non-blank lines of the visible pane hold an input prompt line (`>` or `❯`) and the visible pane shows no `esc to interrupt`, `Esc to cancel` or `Enter to confirm` marker and no numbered choice (`❯ 1.`) on a prompt line. `--force` skips only the idle check. A refused send leaves no copied brief, and a brief name or an id that exists is never overwritten (two sends in the same second: the second is refused, retry after a second). A session with no adapter record (started before `send` existed) counts as `claude` when its launcher `run/<id>.sh` runs `claude remote-control`; otherwise `send` refuses and says to write the adapter name into `$HOME/.remote-session/meta/<id>.adapter` on the remote machine, and `--force` does not skip that. The brief states the budget, the handoff and report paths and whether git writes are allowed; it says what to read, the session does the work. Read the report file afterwards: the tool sends nothing headless and polls nothing.

   A brief that needs a backend names it. The coordinating agent starts it on its machine, makes it reachable from the remote machine (for a simulator that means its own loopback, so a tunnel started from the coordinating machine), coordinates the test run, checks the server state itself afterwards and stops what it started.
6. `remote-session list` shows the `rs-*` sessions and worktrees.
7. When the work is merged or abandoned: end the agent (`/exit`, or `tmux kill-session -t =rs-<id>` on the remote), then `remote-session clean <id>`. It refuses while the tmux session runs, while the worktree has changes or untracked files, and while the branch has commits that are on no remote branch (`git branch -r --contains`). Otherwise it removes the worktree and the local branch (never a remote-tracking branch) and prunes. The brief copy stays.
8. Test the tool itself: `bash remote-session/test.sh`.

Pitfalls: the remote non-interactive PATH lacks the package manager and `~/.local/bin`; `remote.sh` and the launcher export them. The remote login shell may be zsh, so every value that reaches ssh is validated first (repo name `[A-Za-z0-9_-]`, slug `[a-z0-9-]`, no dots or slashes) and the agent command travels base64-encoded. The remote script runs under bash 3.2. A fresh worktree path may show a workspace-trust dialog in the agent; answer it yourself, the tool never does. If the remote main checkout is dirty, nothing touches it: the worktree comes from the fetched `--base`.

### Add an adapter

An adapter is `remote-session/adapters/<name>.sh` (bash 3.2, shebang `#!/usr/bin/env bash` so CI lints it). The client puts the chosen adapter in front of `remote.sh` and sends both, so the adapter is sourced on the remote machine. It defines:

- `adapter_command`: prints one simple command line (no pipes or `;`) that runs the agent. The launcher `cd`s to the worktree and `exec`s it. Input: `RS_ID`, `RS_WORKTREE`, `RS_BRIEF` (brief path), `RS_PROMPT` (file holding the one-line first prompt), `RS_AGENT_CMD` (the `--agent-cmd` text, empty if none). Return non-zero with a message on stderr to refuse.
- `adapter_access`: prints how to get in after start (a URL, or an instruction). Receives the tmux session name (`rs-<id>`) as `$1`, so it can read the pane with `tmux capture-pane -p -J -t "=$1:"`.
- `ADAPTER_AUTO_ATTACH=1` when the client should attach after start (a plain terminal agent), else `0`.

Select it with `--agent <name>` or `REMOTE_SESSION_AGENT`. Add a case to `remote-session/test.sh`.

### Brief template

```markdown
# Brief: <short title>

## Goal
<One paragraph: what changes for the user, and what is out of scope.>

## Context and contract
- API: <paths, request and response DTOs, error codes; link to the API repo change>
- Shared client: <branch and commit SHA to build against>
- OpenSpec change: <change name>

## Screens, states, edge cases
<Per screen: entry points, loading, empty, error, offline, permission and feature-flag states, edge cases.>

## Copy keys
<Message keys with their text per locale.>

## Acceptance checks and how to verify in the simulator
<Numbered checks, each with the steps to run in the simulator and the expected result.>

## Backend
Either "None: use fixtures, previews and unit tests." or the backend the session tests against: base URL, the test accounts, the exact server state each acceptance check needs. The coordinating agent runs the backend on its own machine, tells the session where it is and verifies the results itself. The session starts no backend and asks the coordinating agent when the backend misbehaves.

## Screenshots (required for every Android or iOS UI change)
Capture each changed screen and state from the running app, in every locale the change touches. Look at every image before reporting. Save them under a named folder next to the report, full size, named <screen>-<locale>.png, and list the file names with one line on what each shows. Never fake a screenshot: say which screen cannot be reached and why.

## Constraints
- Work only in this worktree, on this branch. Do not touch other worktrees or the main checkout.
- Small commits. No push, PR or merge unless asked.

## Report back
- What was verified, and how (commands, simulator steps).
- Decisions the other platform must copy (names, states, copy, edge-case behaviour).
- The screenshot list.
- The backend state the checks ran against (if any).
```
