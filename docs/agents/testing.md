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

Five script tests exist. CI runs none.

- `bash remote-session/test.sh`: `bin/remote-session` and `remote-session/remote.sh` against a stub `ssh`, a fake `HOME`, a local bare repo and a tmux server on a private socket (never the real one). It covers the argument checks, both adapters, the tui default, the worktree and branch, every refusal of `clean`, and `send` (the keys that reach the pane, and every refusal: unknown id, no tmux session, busy pane, claude adapter, missing brief). Needs `tmux`. Run it after any change to `remote-session/` or `bin/remote-session`.

- `bash mac-env/test.sh`: `mac-env/dispatch.sh` (the Mac side of `bin/mac-env`) and the client against a stub `ssh` that sets `SSH_ORIGINAL_COMMAND`, a fake `HOME`, stub `xcodebuild`, `xcrun`, `plutil` and `lsof` shims that record their argv, and local git repos. It covers the argument and id validation, the command-string handling, the `.mac-env` parsing, build and test, the lock, `fetch`, `clean`, `sim`, `port-free`, `status`, and the client verbs (sync, run, screenshot, install, tunnel). No `tmux` needed. Run it after any change to `mac-env/` or `bin/mac-env`.

- `sh arch/test-pacman-install.sh`: pacman install paths, with and without Omarchy.

- `bash nvim/test-howto.sh`: the `<leader>h` cheatsheet and search (`nvim/config/lua/howto/`) in a headless Neovim with the real, linked config (`~/.config/nvim` must point at `nvim/config/`; it fails otherwise). It checks the key spell-out, that every entry is complete, that the keys the entries name resolve (`maparg` in each mode of the entry for global maps, the plugin source for LSP and gitsigns keys, the expected command name per Neo-tree key, `exists(':cmd')` for `:` entries), the home view (it fits 80, 100 and 140 columns), the picker (more than 150 items), Enter running a key, also a buffer-local one in the window of the user, and `:messages`. Neovim runs with `-i NONE`, so the real ShaDa file is never written. Needs the plugins installed under `~/.local/share/nvim/lazy`. Run it after any change to `nvim/config/lua/howto/` or `lua/plugins/howto.lua`.
- `bash mnemosyne/test-install.sh`: `mnemosyne/install.sh`, `update.sh`, `resolve.sh` and `omarchy-links.sh` against a local bare repo, a fake `HOME` and a fake `DOTFILES` (the real `HOME` is never touched, no network). It covers the one install location (fresh machine, a plain `~/.agents` left byte-identical), migration from a clone at `~/.agents` or named by the alias file (`--adopt`, then a plain second run, the old clone untouched), the sibling as a clone or a non-clone, `MNEMOSYNE_DIR` (refusals), failed clones, `omarchy-links.sh` against a plain Omarchy `~/.agents` and against links into an old clone (moved only when the alias file names the current clone, physical paths compared, moved after a successful `--adopt`), and `update.sh` and the `cc` launcher (with a stub `tmux`) following the alias file, falling back to the sibling and never using `~/.agents`. It is bash-only (the installer is bash); it sources `resolve.sh` and `update.sh` under `sh`, `bash`, `dash` and `zsh`, whichever exist. The resolve order is covered (alias file, sibling `mnemosyne`, the default), and so are `cc` running the installer after a pull that moved HEAD and `system/places.zsh` exporting `MNEMOSYNE_HOME`. Run it after any change to `mnemosyne/` or `claude/functions.zsh`.
