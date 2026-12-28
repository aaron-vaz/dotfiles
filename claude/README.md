# Claude Code

Shell glue for Claude Code. The config itself (instructions, hooks, agents, rules, skills) lives in the Mnemosyne repo, cloned by the `mnemosyne` module next to the dotfiles checkout (never into `~/.agents`): see its `README.md` and `adapters/claude/README.md`.

## Files

- `functions.zsh` — `cc` launcher function (tmux session management), `mcc` throwaway-session launcher (`cc --scratch`)
- `update.sh` — `claude update` on `bin/up`, skipped when claude comes from the `claude-code` package (Omarchy): the system update covers it

## `cc` Launcher

`cc` is a tmux-powered Claude launcher with session management:

| Command | Action |
|---------|--------|
| `cc` | Attach to existing session for CWD, or create new. Offers to resume last session. |
| `cc -n` | Force new session with startup prompt (`session-start.md`) |
| `cc -n my-feature` | New session named `cwd-my-feature-HHMM` |
| `cc -r` | Pick from recent sessions (fzf) |
| `cc --scratch` / `cc -s` | Throwaway session in a fresh temp dir (see `mcc`) |
| `cc <args>` | New session with args passed to claude |

Auto-features:
- Session named from git branch or ticket ID in `sessions/current.md`
- Auto-resume prompt if recent session exists (<7 days)
- mnemosyne (the clone `~/.config/mnemosyne/root` names, else the one next to dotfiles) git pull on launch (if updates available); when the pull moved HEAD on the clone, `cc` also runs the clone's `install.sh`
- In-session rename: the session runs `tmux rename-session -t "$TMUX_PANE" <slug>` on itself (see `session-start.md`)

For direct launch without tmux, use `cla` (alias for `claude`).

## `mcc` — Throwaway Session

`mcc` is shorthand for `cc --scratch` (`-s`). It launches Claude in a fresh `mktemp -d` scratch dir inside a tmux session named `mcc-HHMMSS` — skips the startup prompt, session tracking, and resume prompt. Use for ad-hoc/one-off work you don't want polluting a real project's session history. Args pass through to `claude`. Your shell stays in (returns to) its original directory on exit.
