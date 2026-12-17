#!/bin/sh
#
# Finds the mnemosyne clone. Sourced by mnemosyne/install.sh, mnemosyne/update.sh,
# mnemosyne/rename.sh, system/places.zsh and claude/functions.zsh; not a module file. POSIX,
# so bash, dash and zsh can source it.
#
# mnemosyne runs from any clone path. Its installer writes the clone path to
# ~/.config/mnemosyne/root (one line); machines not yet moved over have it at the legacy
# ~/.config/agent-home/root. The clone is always next to the dotfiles checkout, never in
# ~/.agents, and was named agent-home before the rename.

# true when $1 is a mnemosyne clone: a git checkout that holds the KB search script
mnemosyne_is_clone () {
  [ -e "$1/.git" ] && [ -f "$1/kb/search-kb.sh" ]
}

# true when the clone at $1 has the renamed content: its marketplace names it mnemosyne
mnemosyne_is_renamed () {
  grep -Eq '"name"[[:space:]]*:[[:space:]]*"mnemosyne"' "$1/.claude-plugin/marketplace.json" 2> /dev/null
}

# the first line of the alias file: the new one when it exists, else the legacy one
mnemosyne_alias_root () {
  _mnr_file="$HOME/.config/mnemosyne/root"
  [ -f "$_mnr_file" ] || _mnr_file="$HOME/.config/agent-home/root"
  [ -f "$_mnr_file" ] && head -n 1 "$_mnr_file" 2> /dev/null
  unset _mnr_file
  return 0
}

# where mnemosyne is cloned: beside the dotfiles checkout, as mnemosyne, else as the legacy
# agent-home when only that is a clone; mnemosyne for a fresh install
mnemosyne_sibling_dir () {
  _mns_parent=$(dirname "$DOTFILES")
  if ! mnemosyne_is_clone "$_mns_parent/mnemosyne" && mnemosyne_is_clone "$_mns_parent/agent-home"
  then
    printf '%s/agent-home\n' "$_mns_parent"
  else
    printf '%s/mnemosyne\n' "$_mns_parent"
  fi
  unset _mns_parent
}

# the clone to update: the one the alias file names when that is a clone, else the sibling
mnemosyne_resolve () {
  _mnr_root=$(mnemosyne_alias_root)
  case "$_mnr_root" in
    /*) mnemosyne_is_clone "$_mnr_root" && { printf '%s\n' "$_mnr_root"; unset _mnr_root; return 0; } ;;
  esac
  unset _mnr_root
  mnemosyne_sibling_dir
}
