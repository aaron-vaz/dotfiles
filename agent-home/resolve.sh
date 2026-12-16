#!/bin/sh
#
# Finds the agent-home clone. Sourced by agent-home/install.sh, agent-home/update.sh and
# claude/functions.zsh; not a module file. POSIX, so bash, dash and zsh can source it.
#
# agent-home runs from any clone path. Its installer writes the clone path to
# ~/.config/agent-home/root (one line). The clone is always next to the dotfiles
# checkout, never in ~/.agents.

# true when $1 is an agent-home clone: a git checkout that holds the KB search script
agent_home_is_clone () {
  [ -e "$1/.git" ] && [ -f "$1/kb/search-kb.sh" ]
}

# where agent-home is cloned: beside the dotfiles checkout
agent_home_sibling_dir () {
  printf '%s/agent-home\n' "$(dirname "$DOTFILES")"
}

# the clone to update: the one the alias file names when that is a clone, else the sibling
agent_home_resolve () {
  _ahr_root=""
  if [ -f "$HOME/.config/agent-home/root" ]
  then
    _ahr_root=$(head -n 1 "$HOME/.config/agent-home/root" 2> /dev/null || true)
  fi
  case "$_ahr_root" in
    /*) agent_home_is_clone "$_ahr_root" && { printf '%s\n' "$_ahr_root"; return 0; } ;;
  esac
  agent_home_sibling_dir
}
