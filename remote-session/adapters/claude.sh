#!/usr/bin/env bash
# shellcheck shell=bash
#
# Adapter: Claude Code Remote Control. Sourced on the remote machine by remote.sh.
#
# The session is `claude remote-control`, so the person drives it from claude.ai/code or the
# phone app. `--spawn=session` makes it one session in the worktree that ends the server when it ends.
# A new worktree is an untrusted folder, so claude first asks "Trust this folder?" in the pane; only the
# person answers it, with `remote-session attach`.
# Environment given by remote.sh: RS_ID, RS_WORKTREE, RS_BRIEF, RS_PROMPT (file with the first prompt).

ADAPTER_AUTO_ATTACH=0

adapter_command() {
  printf 'claude remote-control --spawn=session --name %s --permission-mode auto\n' "$RS_ID"
}

# $1 is the tmux session name. Waits up to 30 s for the trust question or a URL in the pane.
# The trust dialog and the banner also hold docs links, so the question is checked first and only a
# link whose path is /code/session_<id> on the claude host counts as the session URL.
adapter_access() {
  local session=$1 tries=0 pane url='' trust=0

  while [ "$tries" -lt 30 ]; do
    pane=$(tmux capture-pane -p -J -t "=$session:" 2>/dev/null || true)
    if printf '%s\n' "$pane" | grep -q 'Trust this folder?'; then
      trust=1
      break
    fi
    url=$(printf '%s\n' "$pane" | grep -Eo 'https://claude\.ai/code/session_[A-Za-z0-9_-]+' | head -n 1 || true)
    [ -n "$url" ] && break
    tries=$((tries + 1))
    sleep 1
  done

  if [ "$trust" -eq 1 ]; then
    echo "claude asks \"Trust this folder?\" and waits for you: run: remote-session attach $RS_ID, answer it, detach (tmux prefix, then d). The Remote Control URL appears after that."
  elif [ -n "$url" ]; then
    echo "Remote Control URL: $url"
  else
    echo "No URL in the pane after 30 s. Pane tail:"
    printf '%s\n' "$pane" | sed -e '/^[[:space:]]*$/d' | tail -n 15 | sed -e 's/^/  | /'
    echo "Look at the pane with: remote-session attach $RS_ID"
  fi
  echo "If the session does not start with a prompt, paste this line into it:"
  cat "$RS_PROMPT"
}
