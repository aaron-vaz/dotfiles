# AGENTS.md

Guidelines for agents working in this repository. This file is the map:
read the linked doc before the task it names.

## Project

Aaron's dotfiles for macOS and Linux (Arch, Debian/Ubuntu, Fedora). Each top-level directory is a module that owns one tool: its install, its update and its zsh config. `./install` runs the modules' installers; `up` updates everything. Machine-specific modules live outside the repo, in extensions under `~/.dotfiles.d/`.

This repo is **public**. Never commit secrets, employer names, internal hosts or private repo details. Machine-specific settings belong in `~/.localrc` (sourced by `.zshrc`, never tracked) or an extension; the git identity lives in `git/gitconfig.local.symlink` (gitignored).

## Read before…

| Task | Read |
|------|------|
| adding or changing a module | [docs/agents/modules.md](docs/agents/modules.md), then [docs/agents/testing.md](docs/agents/testing.md) |
| anything touching `~/.dotfiles.d`, or how `install`, `bin/up` and `.zshrc` find and load modules | [docs/agents/extensions.md](docs/agents/extensions.md) |
| changing `install`, `bin/up` or `bin/dot`, or running the installer | [docs/agents/install.md](docs/agents/install.md) |
| a repeatable task: add a package, a Mac app, a module, a new machine | [docs/agents/runbooks.md](docs/agents/runbooks.md) |
| changing Omarchy Hyprland settings (`omarchy/`) | [omarchy/AGENTS.md](omarchy/AGENTS.md) |
| changing the Neovim config (`nvim/`) | [nvim/AGENTS.md](nvim/AGENTS.md) |
| changing `arch/` or `docker/` | [arch/AGENTS.md](arch/AGENTS.md), [docker/AGENTS.md](docker/AGENTS.md) |
| handing a brief, or a follow-up brief to the open session, to an agent on a remote machine (`bin/remote-session`, `remote-session/`) | "Hand a brief to an agent on the remote Mac" in [docs/agents/runbooks.md](docs/agents/runbooks.md), then `bash remote-session/test.sh` |
| building, testing or taking screenshots of an iOS app on the remote Mac (`bin/mac-env`, `mac-env/`) | "Use the remote Mac as an iOS build and test host" in [docs/agents/runbooks.md](docs/agents/runbooks.md), then `bash mac-env/test.sh` |
| writing any script | [docs/agents/shell.md](docs/agents/shell.md) |
| committing | [docs/agents/testing.md](docs/agents/testing.md) |
| agent config, KB, hooks, evals | the Mnemosyne repo (next to this repo, on every machine), not this repo: read its `AGENTS.md` |
| where mnemosyne gets cloned, or the `mnemosyne/` module | [docs/agents/install.md](docs/agents/install.md) "Where mnemosyne is cloned", runbooks "Install mnemosyne on a new machine" and "Migrate a machine from ~/.agents" in [docs/agents/runbooks.md](docs/agents/runbooks.md) |

## Always

- Never rely on prompts: `./install --only <module> --no-update` installs without asking and without running `bin/up`.
- Never run `bin/up` unless asked, and never to test: it pulls this repo and upgrades the whole machine with `sudo`.

## Layout

```
install            # entry point: picks modules, runs <module>/install.sh, then bin/up
bin/               # on PATH; bin/up updates everything, bin/dot runs install
functions/         # zsh functions and completions, autoloaded
<module>/          # one per tool, e.g. gh/, pyenv/, zsh/
remote-session/    # remote half and adapters of bin/remote-session, sent over ssh (no install.sh: nothing to install)
mac-env/           # dispatcher that `mac-env install` sends to the Mac, and its tests (no install.sh: nothing to install)
mnemosyne/         # clones the Mnemosyne repo next to this repo, never into ~/.agents, and runs its installer
claude/, opencode/ # shell glue only (cc, oc launchers, aliases); the config is in Mnemosyne
docs/agents/       # the topic docs above
```

The **global** agent instructions, hooks, skills and KB live in the Mnemosyne repo next to this one (`~/.config/mnemosyne/home` points at it), not here. `system/places.zsh` exports `MNEMOSYNE_HOME` and the named dir `~mn` for it. Editing them changes how every agent session on the machine behaves, so only touch them when asked to.

## Commits

Conventional commits (`feat(gh): …`, `fix(install): …`, `chore: …`), scoped by module. This is a single-author repo: commit to `master` and push it, no feature branch or PR. Keep `master`'s history clean: one commit per logical change, with its fixes amended or squashed in before pushing, never a run of work-in-progress commits. Stage only the files the change touches, since the working tree often has unrelated edits.
