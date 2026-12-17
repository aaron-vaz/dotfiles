# Testing a change

There is no repo-wide test suite. The agent config, KB and evals have their own tests, in the Mnemosyne repo (the clone `~/.config/mnemosyne/root` names, else the one next to this repo): see its `AGENTS.md`, "Run tests".

CI (`.github/workflows/shellcheck.yml`) runs `shellcheck --severity=error` over `install`, `bin/` and every `*.sh` with an `sh` or `bash` shebang; warnings remain in older scripts, so do not add new ones. Before committing:

```bash
bash -n install                       # syntax
sh -n <module>/install.sh             # or bash -n for bash scripts
zsh -n <module>/*.zsh                 # when zsh is installed
shellcheck install <module>/*.sh      # when shellcheck is installed
```

To check that a new shell starts cleanly, link a temporary `.zshrc` to a copy of the repo and run `HOME=<tmp> ZDOTDIR=<tmp> PATH=/usr/bin:/bin zsh -ic exit`: it must print nothing on a machine without the tools.

Exercise install logic with stub commands on `PATH` (a fake `curl`, `brew`, `gh`, …) and a temporary `HOME` rather than installing real software, and run `./install --only <module> --no-update` against the stubs. Never run `bin/up` to test: it upgrades the whole machine.

Two script tests exist. CI runs neither.

- `sh arch/test-pacman-install.sh`: pacman install paths, with and without Omarchy.
- `bash mnemosyne/test-install.sh`: `mnemosyne/install.sh`, `update.sh`, `resolve.sh`, the clone migration helper and `omarchy-links.sh` against a local bare repo, a fake `HOME` and a fake `DOTFILES` (the real `HOME` is never touched, no network). It covers the one install location (fresh machine, a plain `~/.agents` left byte-identical, the removed `DOTFILES_AGENT_HOME_REPLACE` ignored), migration from a clone at `~/.agents` or named by the alias file (`--adopt`, then a plain second run, the old clone untouched), the sibling as a clone or a non-clone, `MNEMOSYNE_DIR` and legacy `AGENT_HOME_DIR` (refusals, and the custom dir never moved), failed clones, `omarchy-links.sh` against a plain Omarchy `~/.agents` and against links into an old clone (moved only when the alias file names the current clone, physical paths compared, moved after a successful `--adopt`), and `update.sh` and the `cc` launcher (with a stub `tmux`) following the alias file, falling back to the sibling and never using `~/.agents`. It is bash-only (the installer is bash); it sources `resolve.sh` and `update.sh` under `sh`, `bash`, `dash` and `zsh`, whichever exist. The resolve order is covered (alias file new then legacy, sibling `mnemosyne`, sibling `agent-home`, the default). The gated clone migration is covered: an old-content repo is a no-op with no output; a renamed repo is moved, symlinked at the old path and its remote rewritten; a second run changes nothing; an existing target or a dirty clone prints a WARN and skips; a half-done state (clone at `mnemosyne`, no old path) gets the link; a worktree is repaired after the move. Run it after any change to `mnemosyne/` or `claude/functions.zsh`.
