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

## Use the remote Mac as an iOS build and test host

The Linux machine is the dev home: you edit, commit and run agents there. The Mac only runs what needs the iOS SDK (xcodebuild, the simulator). `mac-env` syncs the working tree to the Mac, runs a fixed set of verbs there and pulls the results back. Never drive the Mac with ad-hoc `ssh`: use `mac-env`. `remote-session` stays for work that needs an agent or a person on the Mac (next section).

### Set up

1. Once per machine, put the settings in `~/.localrc` (untracked; the repo is public):

   | Variable | Meaning | Default |
   |----------|---------|---------|
   | `MAC_ENV_HOST` | `user@host` of the Mac (`A-Za-z0-9._-` only) | `REMOTE_SESSION_HOST` |
   | `MAC_ENV_HOST_FALLBACK` | `user@host` tried when the first host fails to connect (ssh exit 255; same probe idea as `remote-session`). `wait` may switch to it during a wait (see Long builds) | `REMOTE_SESSION_HOST_FALLBACK` |
   | `MAC_ENV_KEY` | dedicated private key (`KEY.pub` next to it); unset means the normal identity | unset |
   | `MAC_ENV_TUNNEL_PORTS` | space-separated ports for `tunnel up` | unset |
   | `MAC_ENV_OUT` | local directory for pulled results | `${XDG_CACHE_HOME:-$HOME/.cache}/mac-env` |

2. `mac-env install` copies `mac-env/dispatch.sh` to `~/.mac-env/dispatch.sh` on the Mac (mode 700). It always uses the normal identity, never `MAC_ENV_KEY`: a forced command would run the installed copy instead of the new one. Run it again after every change to `mac-env/dispatch.sh`.
3. Optional, recommended: a dedicated key that can only run the dispatcher.

   ```sh
   ssh-keygen -t ed25519 -N '' -f ~/.ssh/mac-env -C mac-env
   # set MAC_ENV_KEY=~/.ssh/mac-env in ~/.localrc, then:
   mac-env install
   ```

   With `MAC_ENV_KEY` set, `install` prints one `authorized_keys` line. Add it to `~/.ssh/authorized_keys` on the Mac by hand. Only when `MAC_ENV_TUNNEL_PORTS` is set does the line carry `port-forwarding`, one `permitlisten` per tunnel port and `permitopen="127.0.0.1:1"`: `restrict,port-forwarding,permitlisten="...",permitopen="127.0.0.1:1",command="<Mac HOME>/.mac-env/dispatch.sh" KEY`. Without tunnel ports it is `restrict,command="<Mac HOME>/.mac-env/dispatch.sh" KEY`. `port-forwarding` re-enables `-L` and `-D` too, and `permitopen` to a closed loopback port denies local forwarding in practice. The tool prints the line and never edits `authorized_keys`. Without a key, `install` says that no restricted key is configured.
4. In each iOS repo, put a `.mac-env` file at the root (commit it; it holds no secrets):

   ```
   # one of workspace or project
   workspace=MyApp.xcworkspace
   scheme=MyApp
   device=iPhone 16
   testplan=MyAppTests
   destination_os=18.0
   ```

   | Key | Rule |
   |-----|------|
   | `workspace` or `project` | exactly one; the path must exist in the workdir and not be a symlink |
   | `scheme` | required |
   | `device` | optional; default is the newest numbered `iPhone` generation the runtime accepts: the plain model before its Pro, Plus and other variants, SE, Air, Duo and `e` models excluded, up to 10 tried in that order, so a pinned `destination_os` that refuses the newest type falls back to an older one. The order of the Xcode list is not relied on |
   | `testplan` | optional |
   | `destination_os` | optional; default is the newest iOS runtime |

   Lines are `key=value`; blank lines and `#` lines are ignored. An unknown or duplicate key, a line without `=`, or a missing required key is refused (exit 2). Every value is non-empty, uses only `A-Za-z0-9._ /-` (`_` included; spaces allowed), has no leading `-` or `/` and no `..`. The file is parsed, never evaluated.

### Verbs

`mac-env [--id ID] VERB ...`. The id defaults to `<repo dir>-<branch>` (lowercase, `[a-z0-9-]`, at most 60 characters); worktrees of one repo share one bare repo on the Mac. Run `mac-env --help` for the flags.

| Verb | What it does |
|------|--------------|
| `sync` | makes the Mac workdir equal your working tree, including uncommitted and untracked files, by a git bundle that carries only the change since the last snapshot (a full resend, one snapshot and no history, on the first sync, after the Mac lost its copy (exit 3) and every 50 snapshots). Snapshots live under `refs/mac-env/<id>` in your repo; no branch, `HEAD` or index change. Refused (exit 4) while any holder (build, test, run, sim, clean, a detached job) has the lock. |
| `build [--xcresult] [--detach]` | `xcodebuild build-for-testing`; pulls the log and the trimmed summary. With `--detach` the Mac starts the job in the background and returns at once, and pulls nothing (see Long builds); `build --detach --xcresult` is refused (exit 2), put `--xcresult` on `wait` |
| `test [--only T]... [--xcresult]` | `xcodebuild test`; each `--only` is one test identifier (`[A-Za-z0-9._/-]`, `_` included, so `MyAppTests/LoginTests/test_login_fails` is valid). `--detach` works as for `build`; `--xcresult` with `--detach` is refused (exit 2), put `--xcresult` on `wait` |
| `wait [--timeout SECONDS] [--stamp STAMP] [--xcresult]` | one ssh call that blocks on the Mac for at most SECONDS (integer 1..540, default 240; else exit 2) until the job ends. Default stamp: the id's newest job. See Long builds |
| `cancel` | stops the id's running job by its recorded pid (never by name, never another id's): TERM to the job's process group when the job leads it, else to the job pid alone (its trap stops xcodebuild); then KILL for what is left (a group only when the job led it). Marks it cancelled and frees the lock. Prints `CANCELLED: <stamp>`, or `CANCEL: nothing running` when the id has no job, the job already finished or its pid checks fail (it is not the lock holder or not a live job); exit 0 either way |
| `sim boot\|shutdown\|reset\|delete` | operates on the id's own simulator only (`reset` = shutdown and erase); takes the per-id lock while it runs, so it refuses with exit 4 while a build holds it |
| `run [-- ARG...]` | takes the per-id lock while it runs (exit 4 while a build holds it); installs `<scheme>.app`, else the first `.app` that is not a `-Runner.app` or a Tests bundle, launches it, prints `BUNDLE_ID: ...`. Launch args may start with a dash (`-AppleLanguages`); they use `[A-Za-z0-9._/=+:-]` (`_` included), no spaces, no `..`, and may not start with `=`; and follow the bundle id, so a dash never becomes a `simctl` option |
| `screenshot [--name N]` | takes a screenshot and pulls the png |
| `status` | read-only: workdir and sync time, simulator state, lock holder, last result, and a `JOB:` line: `JOB: <stamp> running pid <pid> elapsed <N>s`, `JOB: <stamp> finished <status>` or `JOB: none` |
| `clean [--packages]` | removes the id's workdir, derived data, results, state and simulator; refused (exit 4) while locked, also by a detached job. It keeps the shared package cache. With `--packages` it does the same clean and also removes `~/.mac-env/packages/<repo>`; that is refused (exit 4, nothing removed) while another id of the repo holds a lock |
| `install` | client-only: see Set up |
| `tunnel up\|down\|status` | client-only: reverse ssh tunnel for `MAC_ENV_TUNNEL_PORTS`. `up` first asks the Mac that every port is free (any listener blocks it, not only on 127.0.0.1) and refuses otherwise |

Exit codes: 0 pass, 1 failure (build or test FAIL, missing thing), 2 usage or validation, 3 sync prerequisite missing (the client resends a full bundle), 4 locked, 5 `wait` timed out and the job still runs (call `wait` again; not a failure), 255 the Mac could not be reached or ssh failed (no host answered, or a non-network ssh error such as a refused key); not a build failure. Only `wait` retries: when its ssh call fails with 255, it retries once within the wait time budget. With a fallback set, it first probes the other host and switches to it only if it answers (see Long builds). Other verbs never retry.

The host probe runs a real command through ssh. A host counts as answered only when that command completed, so a host that accepts the connection and then stalls does not pass. When the fallback host is in use, stderr says so.

`build` and `test` print the trimmed output (error lines, failing tests, the last 40 lines), then `STAMP:`, `LOG:`, `SUMMARY:`, `XCRESULT:` and, last, `RESULT: PASS|FAIL`. The client pulls the files into `$MAC_ENV_OUT/<id>/<remote STAMP>/` and prints `LOCAL: <path>` lines; screenshots go to a UTC-stamped directory there.

### Packages and git

- Every `xcodebuild` job runs with `GIT_TERMINAL_PROMPT=0` and `GIT_SSH_COMMAND='ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=15 -o ServerAliveCountMax=4'`. The default `GIT_SSH_COMMAND` applies only when the user has no `GIT_SSH_COMMAND`, `GIT_SSH` or `core.sshCommand` (global or system git config; the work dir has no repo of its own); otherwise the user's setting stays. The user's ssh config and git config still apply. A stalled clone dies within about 1 minute and `xcodebuild` reports the error.
- `xcodebuild` gets `-clonedSourcePackagesDirPath ~/.mac-env/packages/<repo>`, where `<repo>` is the name of the bare repo `~/.mac-env/repos/<repo>.git`. All ids of one repo share these packages, and they persist. Derived data stays per id.
- SwiftPM locks the packages dir, so two simultaneous jobs of different ids of one repo can wait on each other at resolve time.
- An id synced before this change builds without the shared cache until its next sync.

### Long builds

A cold build can run over 16 minutes. An agent tool call has a 10-minute limit, ssh to the Mac can stall ("Connection timed out during banner exchange"), and a build that outlives its ssh client has no owner. So run long builds detached and long-poll.

- `build --detach` or `test --detach`: the Mac runs the job as its own process (in its own process group where job control allows) with `caffeinate -i -w` beside it when present, and holds the per-id lock for the life of the job. It prints `STAMP: <stamp>` and `STARTED`, exits 0 and pulls no results.
- `wait`: checks every 2 s on the Mac. When the job is done it prints the same trimmed output as a foreground run (ending in `RESULT: PASS|FAIL`), pulls the log and summary (the xcresult with `--xcresult`) like a foreground run, and exits 0 for PASS or 1 for FAIL. When the time is up it prints `STAMP:`, `RUNNING: elapsed Ns` and the last 5 log lines, and exits 5.
- A job gets the `cancelled` marker whenever it receives TERM: `cancel`, a logout or shutdown of the Mac, or a manual `kill`. It prints `REASON: cancelled` and `RESULT: FAIL` (exit 1). A job that died without a result prints `REASON: job died` and `RESULT: FAIL` (exit 1). With no job for the id, `wait` exits 1.
- If the host probe finds no host (exit 255), `wait` probes once more. `wait` uses `ServerAliveInterval=5` and `ServerAliveCountMax=3`, so a silent Mac side shows in about 15 s. If the wait call's ssh connection dies (exit 255), `wait` retries once. When the primary host died, it probes the fallback (`MAC_ENV_HOST_FALLBACK`): if the fallback answers, the retry goes there; if not, the retry stays on the primary. When the fallback died, it probes the primary: if the primary answers, the retry goes there; if not, the retry stays on the fallback. With no fallback it retries on the primary without a probe. stderr says when it switched. All retries share one time budget (`--timeout`, default 240, minus the time already used, the probe included); with none left there is no retry and the exit is 255. The job on the Mac keeps running and does not depend on the client's ssh.
- The detached job writes its own errors to the log of its stamp, so a failure before `xcodebuild` (for example a missing simulator) shows in `wait`'s trimmed output.
- The Mac releases the lock, then writes `results/<id>/<stamp>.done` last (the exit status, or `cancelled`), so a client that sees the marker can start the next job at once. `state/<id>.job` holds one line, `STAMP PID START_EPOCH`, for the id's newest detached job.
- Every client ssh call except `wait` carries `-o ServerAliveInterval=15 -o ServerAliveCountMax=4`; `wait` uses the shorter 5 and 3 (see above). A blocking call survives a slow link and ends on a dead one. Every client ssh call also has `-o ConnectTimeout=15` (the host probe uses 4), so a stalled banner exchange ends. A foreground `build` or `test` and a detached job run `caffeinate -i -w <pid>` beside `xcodebuild` when it is available; it ends with the run.

### A typical loop

```sh
mac-env sync
mac-env build --detach              # or: test --detach; prints STAMP and STARTED
mac-env wait                        # repeat while the exit code is 5; then read RESULT
mac-env cancel                      # stop a running job
mac-env build                       # short work only: read the summary, then LOCAL: <dir>/<STAMP>.log on failure
mac-env test --only MyAppTests/LoginTests
mac-env run -- -AppleLanguages en -AppleLocale en_US
mac-env screenshot --name login
```

Open the `LOCAL:` paths on Linux. Never read the Mac's files over ssh.

### Security model

- With `MAC_ENV_KEY`, `authorized_keys` forces `dispatch.sh` and `restrict` turns off the pty, agent and X forwarding. The key limits the interface to the fixed verbs. It does not limit what the synced code does: `build` and `test` run the project's build phases, SPM plugins and test code as the Mac user, so sync only code you trust.
- `wait`, `cancel` and `--detach` go through the same allowlist: no extra ssh options, and the `authorized_keys` line does not change. `cancel` signals only the process group recorded for the id's own job.
- The dispatcher has a fixed allowlist of verbs. The client sends one command string; the dispatcher splits it into words and never uses `eval`.
- Both sides validate every value (ids, names, test identifiers, launch args, ports, stamps). `.mac-env` values are validated again on the Mac.
- `fetch` returns only files inside `results/<id>`.
- One lock per id. No `sudo`. Everything lives under `~/.mac-env`. Each id only touches its own simulator, workdir and derived data. The bare repo and the package cache of a repo (`~/.mac-env/packages/<repo>`) are shared by all ids of that repo.
- `tunnel up` forwards only ports the key lists in `permitlisten`; the `ssh -N` process opens no session, so the forced command does not run.

### Pitfalls

- Foreground `build` and `test` are for short work, well under the 10-minute tool limit. A long or cold build must use `--detach` and `wait`. Use `cancel` to stop a job.
- Keep the `wait` default of 240 s. Keep `--timeout` at or below 480 so one `wait` fits a 10-minute tool call (540 stays the hard maximum, but 540 s plus up to 60 s of ServerAlive detection, probes and ConnectTimeout can exceed 10 minutes). Call `wait` again on exit 5.
- `build` and `test` (and a detached job, for its whole life) hold the per-id lock. `sync`, `clean`, `sim boot|reset|delete|shutdown` and `run` take the same lock, so a build never starts under them; each refuses (exit 4, "locked by pid N") while another holds it, and so does a second `build` or `test`. A lock of a dead pid is cleared by the next caller (a reap dir left by a dead reaper is cleared after 10 s); a lock with no pid is cleared after 10 s. On a signal the `xcodebuild` or `simctl` process group is killed and the lock released.
- A missing package token (private package registry) is a build error. Do not work around it on the Mac.
- A dropped ssh connection may not stop a running foreground build at once: `restrict` gives no pty, so no hangup reaches it. Run `mac-env status` and wait for the lock to clear before the next `sync`. A detached job is meant to outlive ssh: use `wait` or `cancel`.
- Tunnel ports must be free on the Mac, or `tunnel up` refuses.
- Launch args allow `[A-Za-z0-9._/=+:-]` (`_` included), may start with `-` but not `=`, and cannot contain spaces. Plist-array values such as `(en)` cannot be passed.
- Submodules and nested git repos arrive as empty directories (gitlinks). Git LFS files arrive as pointers.
- The tunnel runs in its own process group, so it survives the shell that started it. Stop it with `mac-env tunnel down`.
- `sync` makes the workdir mirror your tree: whatever you change on the Mac in the workdir is lost. Edit on Linux only.
- Test the tool itself: `bash mac-env/test.sh`.
- A cold first build takes minutes (about 4 to 5 on the verified setup). Use `build --detach` or `test --detach` and `wait`.
- The Mac's `.local` name can flap: it answers the probe, then the connection stalls. Set `MAC_ENV_HOST` to a stable address (for example a fixed LAN or VPN address) and keep the `.local` name as `MAC_ENV_HOST_FALLBACK`, or the reverse.

#### If a build hangs or fails during package resolution

SwiftPM clones with the Mac's git. If the Mac's git config rewrites https to ssh, resolution uses ssh. A burst of parallel ssh connections to one git host can be blocked for a few minutes by a gateway IPS. The symptom is connect timeouts, or an ESTABLISHED ssh connection with no data. Fix: route that host's ssh over port 443 in the Mac's `~/.ssh/config`:

```
Host github.com
  HostName ssh.github.com
  Port 443
  HostKeyAlias github.com
```

### Verified on a real Mac

Install, sync, build, test, detach with wait, cancel, run and screenshot are verified on Xcode 27.3 and macOS 27.0.1 with one iOS project. Not yet verified on the real Mac: the forced-command key (`MAC_ENV_KEY`) and `tunnel`.

## Hand a brief to an agent on the remote Mac

For build, test and screenshot work that needs no agent on the Mac, use `mac-env` instead ("Use the remote Mac as an iOS build and test host").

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
   - `claude` adapter (`--agent claude` or `REMOTE_SESSION_AGENT=claude`; `tui` is the default, so Remote Control is opt-in only): the session is `claude remote-control --spawn=session --name <id> --permission-mode auto`. A new worktree is an untrusted folder: when the pane shows "Trust this folder?" the access line says so instead of a URL. Run `remote-session attach <id>`, answer it yourself (the script never does), and detach; the URL then shows in the pane. Open the printed URL, or the session in the Claude app, and paste the printed first-prompt line if the session does not start with a prompt. The client does not attach.
   - `tui` adapter (default): runs `REMOTE_SESSION_AGENT_CMD` (or `--agent-cmd`) with the first prompt as its final argument, then attaches your terminal unless `--detach`. With neither set, the command is `claude --permission-mode auto`: a normal Claude session in tmux, not Remote Control. A new worktree is an untrusted folder, so Claude may ask you to trust it after you attach. The tmux prefix and `d` detach and leave the agent running.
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
