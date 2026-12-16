# The installer and updater

## Entry points

- `install` picks modules, runs each `<module>/install.sh`, then `bin/up`.
  Asks in fzf (installed first if missing) with every module selected,
  unless modules are chosen by flag or stdin is not a terminal.
- `bin/dot` is the same as `./install` and works from any directory.
- `bin/up` pulls this repo and runs every module's `update.sh`, including
  system package upgrades with `sudo`. When the pull brings in new commits it
  stops right after, without updating anything. See AGENTS.md: never run it
  unless asked.
- For agent-home, `bin/up` fast-forwards the clone (the one `~/.config/agent-home/root` names, else the one next to this repo; `agent-home/resolve.sh` finds it, never `~/.agents`), then runs its `install.sh`
  so new links and the leak-check hook appear (a failure only warns), then
  fast-forwards the private KB clone at `<clone>/kb/private` if one exists. A dirty
  tree is skipped with a message, each clone on its own, and a failed pull only warns.
- `~/.agents` is not agent-home's: Omarchy makes one for its `AGENTS.md` and skill links, a work
  laptop has its own files in it. The module and `bin/up` never write there.
  On every install and update, `agent-home/omarchy-links.sh <clone>` points harness links that
  Omarchy aimed at its own `~/.agents/AGENTS.md` at agent-home's files in the clone: Claude at
  `adapters/claude/CLAUDE.md`, opencode at `adapters/opencode/AGENTS.md`, the rest at
  `global/AGENTS.md`. Omarchy puts them back when an AI CLI is installed, so the next `up` fixes
  them again. When the clone owns the install (the alias file `~/.config/agent-home/root` names
  it), it also points a harness link into another agent-home clone (one the machine
  moved away from, such as `<old>/global/AGENTS.md`) at the same file in the clone. A link to
  that path under a directory that is not an agent-home clone stays. Clones are compared by
  physical path. The module runs this before agent-home's installer and again after it succeeds,
  so an `--adopt` run moves old-clone links, and a failed one leaves them. It also adds untracked skill
  links in the clone's `skills/` to the clone's `.git/info/exclude`.

## Where agent-home is cloned

One rule on every machine, no exceptions: `agent-home/install.sh` clones agent-home to `agent-home` in the parent of the dotfiles checkout (`~/Code/shell/agent-home` for `~/Code/shell/dotfiles`), never to `~/.agents`. `~/.agents` is left alone, whatever it holds.

- `AGENT_HOME_DIR` names another place: an absolute path outside the dotfiles repo, else the module fails with a message.
- An existing clone there is fast-forwarded. A path that exists but is not an agent-home clone (no `.git` or no `kb/search-kb.sh`) is never touched: a warning, exit 0.
- A clone goes to `<path>.new-<timestamp>` first and is renamed, so a failed clone leaves nothing behind.
- Migration is automatic. When the install still comes from another clone (the alias file `~/.config/agent-home/root` names one, or `~/.agents` is an agent-home clone), the module runs `<clone>/install.sh --adopt`: it relinks `~/.claude`, registers the plugin, moves the private KB store, and writes the alias file and the `~/.config/agent-home/home` symlink. It prints one line, `migrated from <old> to <clone>`. The old clone is never deleted: remove it yourself after you check it. A second run finds the alias naming the clone and runs a plain install.
- A `~/.agents` in the old dotfiles layout (`kb/search-kb.sh`, no `.git`) is not migrated by this module: use agent-home's `cutover.sh` (its runbook "Move an existing ~/.agents install to the new location").
- The module always runs `<clone>/install.sh`, which writes the alias file. `update.sh` and the `cc` launcher read that file through `agent_home_resolve` (`agent-home/resolve.sh`) and fall back to the clone next to the dotfiles checkout when it is absent or does not name a clone.
- There is no prompt and no variable to pick another layout.

## Flags

Agents should never rely on prompts. Anything that would ask has a flag or an environment variable:

```bash
./install --list                          # modules, one per line
./install --only gh,pyenv --no-update     # just these modules, no bin/up afterwards
./install --skip arch,vscode              # everything but these
./install -y                              # everything
GIT_AUTHOR_NAME=… GIT_AUTHOR_EMAIL=… ./install --only git   # git asks for these otherwise
DOTFILES_CHSH=no ./install --only zsh --no-update   # print the chsh command: chsh asks for a password
DOTFILES_DOCKER=no ./install -y --no-update   # skip the docker module (daemon and group setup)
AGENT_HOME_DIR=$HOME/src/agent-home ./install --only agent-home --no-update   # clone at an absolute path outside this repo
```

Choosing modules by flag, or running without a terminal on stdin, never opens
the fzf picker. `--only`/`--skip` reject unknown module names. `bin/up` runs
after the install unless `--no-update` is given, so pass `--no-update` unless a full machine upgrade is wanted.

## Module order

Modules run in alphabetical order, so `arch` (pacman) runs before `docker`: the docker package and its group exist when `docker/install.sh` enables the daemon and adds the user to the group. The docker module needs sudo and a running systemd, and only warns when a step fails.

Modules run with `bash -e`, so a failing module stops `./install`. On Omarchy, `arch` (and `gh`) fail on purpose when the install would upgrade an installed package: run `omarchy update`, then `./install` again ([arch/AGENTS.md](../../arch/AGENTS.md)).

## Changing `install`

It must run on the bash 3.2 that ships with macOS (see [shell.md](shell.md)).
Extension modules go through the same code: see [extensions.md](extensions.md).
