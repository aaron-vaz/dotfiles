---
name: tmux-tests-need-explicit-socket
description: Any test or script that runs tmux (kill-server above all) must pass -S with a socket it created; TMUX_TMPDIR pointing at a missing dir silently uses the default server. On 2026-12-12 a test killed every live session.
type: feedback
tags: [tmux, testing, safety, agents, shell]
status: active
---

Pass `tmux -S <path in a dir you created>` on every tmux call in a test or an installer. Never run `kill-server` without `-S`.

**Why:** tmux 3.8a ignores a `TMUX_TMPDIR` that does not exist and falls back to the default socket, with no error. On 2026-12-12 a negative test of `tmux/install.sh` in the dotfiles did this: its `kill-server` stopped Aaron's live server, so every session and the jobs in the panes were lost, this agent session included.

**How to apply:** Before any tmux test: unset `TMUX`, make the socket dir with `mktemp -d` and stop if that fails, and pass `-S`. For third-party scripts that call bare `tmux` (TPM), put a `tmux` wrapper first on `PATH` that adds `-S`. Put this rule in every subagent brief that touches tmux. Kill only a server you started, by socket path.
