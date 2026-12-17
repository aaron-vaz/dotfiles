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
- For mnemosyne, `bin/up` fast-forwards the clone (the one `~/.config/mnemosyne/root` names, else the one next to this repo; `mnemosyne/resolve.sh` finds it, never `~/.agents`), runs the gated clone migration (below) after a successful pull, then runs its `install.sh`
  from the clone's current path so new links and the leak-check hook appear (a failure only warns), then
  fast-forwards the private KB clone at `<clone>/kb/private` if one exists. A dirty
  tree is skipped with a message, each clone on its own, and a failed pull only warns.
- `~/.agents` is not mnemosyne's: Omarchy makes one for its `AGENTS.md` and skill links, a work
  laptop has its own files in it. The module and `bin/up` never write there.
  On every install and update, `mnemosyne/omarchy-links.sh <clone>` points harness links that
  Omarchy aimed at its own `~/.agents/AGENTS.md` at Mnemosyne's files in the clone: Claude at
  `adapters/claude/CLAUDE.md`, opencode at `adapters/opencode/AGENTS.md`, the rest at
  `global/AGENTS.md`. Omarchy puts them back when an AI CLI is installed, so the next `up` fixes
  them again. When the clone owns the install (the alias file `~/.config/mnemosyne/root` names
  it), it also points a harness link into another mnemosyne clone (one the machine
  moved away from, such as `<old>/global/AGENTS.md`) at the same file in the clone. A link to
  that path under a directory that is not a mnemosyne clone stays. Clones are compared by
  physical path. The module runs this before mnemosyne's installer and again after it succeeds,
  so an `--adopt` run moves old-clone links, and a failed one leaves them. It also adds untracked skill
  links in the clone's `skills/` to the clone's `.git/info/exclude`.

## Where mnemosyne is cloned

One rule on every machine, no exceptions: `mnemosyne/install.sh` clones Mnemosyne (`git@github.com:aaron-vaz/mnemosyne.git`, override with `MNEMOSYNE_URL`; legacy `AGENT_HOME_URL` is read when it is unset) to `mnemosyne` in the parent of the dotfiles checkout (`~/Code/shell/mnemosyne` for `~/Code/shell/dotfiles`), never to `~/.agents`. `~/.agents` is left alone, whatever it holds.

- Resolve order (`mnemosyne_resolve` in `mnemosyne/resolve.sh`, also used by `update.sh`, `omarchy-links.sh` and the `cc` launcher): the clone the alias file names (`~/.config/mnemosyne/root`, else the legacy `~/.config/agent-home/root`; first line, honoured only when it is a clone); else the sibling `<parent>/mnemosyne`; else the sibling `<parent>/agent-home` (a machine not yet renamed); else `<parent>/mnemosyne`, where a fresh install clones.
- `MNEMOSYNE_DIR` names another place: an absolute path outside the dotfiles repo, else the module fails with a message. Legacy `AGENT_HOME_DIR` is read when it is unset.
- An existing clone there is fast-forwarded. A path that exists but is not a mnemosyne clone (no `.git` or no `kb/search-kb.sh`) is never touched: a warning, exit 0.
- A clone goes to `<path>.new-<timestamp>` first and is renamed, so a failed clone leaves nothing behind.
- Clone migration is gated on the clone being a renamed repo: its `.claude-plugin/marketplace.json` names `mnemosyne`. An older clone skips it with no output. After a successful pull, `bin/up` and the module run these steps, each idempotent:
  1. A remote `origin` ending in `/agent-home` or `/agent-home.git` is rewritten to `mnemosyne` (a `.git` suffix stays). Another URL stays, with one info line.
  2. A clone at the default sibling `<parent>/agent-home` (a real directory, no `MNEMOSYNE_DIR` or `AGENT_HOME_DIR` set) moves to `<parent>/mnemosyne`, and a relative symlink `agent-home -> mnemosyne` stays at the old path. It skips with a `WARN` when `<parent>/mnemosyne` exists or the clone has uncommitted changes. A clone in a custom dir is not moved. A half-done state (clone at `mnemosyne`, nothing at `agent-home`) gets the link.
  3. After a move, `git worktree repair` fixes the worktrees of the clone.
  4. The run continues from the new path: omarchy links, then `bash <new>/install.sh`.
- `cc` does not move a clone. After a pull that moved HEAD on a renamed clone it runs `bash <clone>/install.sh` with the output in a log, and warns naming the log on failure.
- Migration from another clone is automatic. When the install still comes from another clone (the alias file names one, or `~/.agents` is a mnemosyne clone), the module runs `<clone>/install.sh --adopt`: it relinks `~/.claude`, registers the plugin, moves the private KB store, and writes the alias file and the `~/.config/mnemosyne/home` symlink. It prints one line, `migrated from <old> to <clone>`. The old clone is never deleted: remove it yourself after you check it. A second run finds the alias naming the clone and runs a plain install. The installer compares physical paths, so the old `agent-home` symlink counts as the same clone.
- A `~/.agents` in the old dotfiles layout (`kb/search-kb.sh`, no `.git`) is not migrated by this module: use Mnemosyne's `cutover.sh` (its runbook "Move an existing ~/.agents install to the new location").
- The module always runs `<clone>/install.sh`, which writes the alias file. `update.sh` and the `cc` launcher read that file through `mnemosyne_resolve` and fall back to the sibling clone when it is absent or does not name a clone.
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
MNEMOSYNE_DIR=$HOME/src/mnemosyne ./install --only mnemosyne --no-update   # clone at an absolute path outside this repo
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
