#!/bin/sh
#
# Finds the mnemosyne clone. Sourced by mnemosyne/install.sh, mnemosyne/update.sh,
# system/places.zsh and claude/functions.zsh; not a module file. POSIX, so bash, dash and zsh
# can source it.
#
# mnemosyne runs from any clone path. Its installer writes the clone path to
# ~/.config/mnemosyne/root (one line). The clone is always next to the dotfiles checkout,
# never in ~/.agents.

# true when $1 is a mnemosyne clone: a git checkout that holds the KB search script
mnemosyne_is_clone () {
  [ -e "$1/.git" ] && [ -f "$1/kb/search-kb.sh" ]
}

# the first line of the alias file, when it exists
mnemosyne_alias_root () {
  _mnr_file="$HOME/.config/mnemosyne/root"
  [ -f "$_mnr_file" ] && head -n 1 "$_mnr_file" 2> /dev/null
  unset _mnr_file
  return 0
}

# where mnemosyne is cloned: beside the dotfiles checkout
mnemosyne_sibling_dir () {
  printf '%s/mnemosyne\n' "$(dirname "$DOTFILES")"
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
