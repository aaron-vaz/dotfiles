#!/usr/bin/env bash
# shellcheck shell=bash
#
# Adapter: any agent with a plain terminal UI. Sourced on the remote machine by remote.sh.
#
# Runs RS_AGENT_CMD (REMOTE_SESSION_AGENT_CMD or --agent-cmd on the client) with the first
# prompt as its final argument, and the person attaches to the tmux session.
# Environment given by remote.sh: RS_ID, RS_WORKTREE, RS_BRIEF, RS_PROMPT (file with the first prompt),
# RS_AGENT_CMD.

ADAPTER_AUTO_ATTACH=1

adapter_command() {
  if [ -z "${RS_AGENT_CMD:-}" ]; then
    echo "tui adapter needs an agent command: set REMOTE_SESSION_AGENT_CMD or pass --agent-cmd" >&2
    return 1
  fi
  printf '%s %q\n' "$RS_AGENT_CMD" "$(cat "$RS_PROMPT")"
}

# $1 is the tmux session name.
adapter_access() {
  echo "Attach with: remote-session attach $RS_ID (tmux session $1; the tmux prefix and d detach and leave the agent running)"
}
