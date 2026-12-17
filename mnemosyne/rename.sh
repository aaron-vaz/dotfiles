#!/bin/sh
#
# Moves a clone from the agent-home name to the mnemosyne name. Sourced by mnemosyne/install.sh
# and mnemosyne/update.sh after they fast-forwarded the clone, after mnemosyne/resolve.sh; not
# a module file.
# Usage: mnemosyne_migrate_clone <clone>
# It sets mnemosyne_migrated_clone to the path the caller carries on with (<clone> when
# nothing moved). It always returns 0, and does nothing, not even print, when the clone still
# has the old content.
#
# Each step is idempotent, and a step that cannot run is skipped, never forced:
#   - the origin URL as configured (not expanded by insteadOf) naming aaron-vaz/agent-home, with or
#     without .git, is rewritten to aaron-vaz/mnemosyne; other URLs are left as they are
#   - <parent>/agent-home, the default clone, moves to <parent>/mnemosyne when that does not
#     exist, nothing sets MNEMOSYNE_DIR or AGENT_HOME_DIR and the clone is clean. A relative
#     link <parent>/agent-home -> mnemosyne takes its place
#   - when <parent>/mnemosyne is the clone, <parent>/agent-home is absent and an alias file still
#     names <parent>/agent-home (a run that died between the move and the link), the link is made
#   - after a move, `git worktree repair` points the linked worktrees at the new path

mnemosyne_rename_info () {
  printf "\r  [ \033[00;34m..\033[0m ] %s\n" "$1"
}

mnemosyne_rename_warn () {
  printf "\r  [ \033[00;33mWARN\033[0m ] %s\n" "$1" >&2
}

# true when the first line of an alias file is <physical parent $1>/agent-home, compared as written
# and through the physical path of its parent
mnemosyne_names_old_clone () {
  for _mnn_file in "$HOME/.config/mnemosyne/root" "$HOME/.config/agent-home/root"
  do
    [ -f "$_mnn_file" ] || continue
    _mnn_line=$(head -n 1 "$_mnn_file" 2> /dev/null || true)
    [ -n "$_mnn_line" ] || continue
    _mnn_dir=$(cd "$(dirname "$_mnn_line")" 2> /dev/null && pwd -P) || _mnn_dir=""
    if [ "$_mnn_line" = "$1/agent-home" ] || { [ -n "$_mnn_dir" ] && [ "$_mnn_dir/$(basename "$_mnn_line")" = "$1/agent-home" ]; }
    then
      unset _mnn_file _mnn_line _mnn_dir
      return 0
    fi
  done
  unset _mnn_file _mnn_line _mnn_dir
  return 1
}

mnemosyne_migrate_clone () {
  # shellcheck disable=SC2034 # read by the script that sources this file
  mnemosyne_migrated_clone="$1"
  mnemosyne_is_renamed "$1" || return 0

  _mnm_url=$(git -C "$1" config --get remote.origin.url 2> /dev/null || true)
  _mnm_new=""
  case "$_mnm_url" in
    *[/:]aaron-vaz/agent-home) _mnm_new="${_mnm_url%agent-home}mnemosyne" ;;
    *[/:]aaron-vaz/agent-home.git) _mnm_new="${_mnm_url%agent-home.git}mnemosyne.git" ;;
  esac
  if [ -n "$_mnm_new" ]
  then
    if git -C "$1" remote set-url origin "$_mnm_new"
    then
      mnemosyne_rename_info "origin of $1 is now $_mnm_new (was $_mnm_url)"
    else
      mnemosyne_rename_warn "could not change origin of $1 to $_mnm_new"
    fi
  elif [ -n "$_mnm_url" ]
  then
    case "$_mnm_url" in
      */mnemosyne|*/mnemosyne.git) ;;
      *) mnemosyne_rename_info "origin of $1 is $_mnm_url, left as it is" ;;
    esac
  fi

  _mnm_parent=$(cd "$(dirname "$DOTFILES")" && pwd -P)
  _mnm_default=0
  if [ -z "${MNEMOSYNE_DIR:-}" ] && [ -z "${AGENT_HOME_DIR:-}" ] && [ -d "$1" ] \
    && [ "$(cd "$1" && pwd -P)" = "$_mnm_parent/$(basename "$1")" ]
  then
    _mnm_default=1
  fi

  case "$(basename "$1")" in
    agent-home)
      # a link is the finished move: nothing to do
      if [ ! -L "$1" ] && [ -d "$1" ]
      then
        if [ "$_mnm_default" != 1 ]
        then
          mnemosyne_rename_info "$1 is not the default clone beside the dotfiles, not moved"
        elif [ -e "$_mnm_parent/mnemosyne" ] || [ -L "$_mnm_parent/mnemosyne" ]
        then
          mnemosyne_rename_warn "$_mnm_parent/mnemosyne exists, so $1 is not moved: move or remove one of them"
        elif [ -n "$(git -C "$1" diff --shortstat 2> /dev/null | tail -n1)" ]
        then
          mnemosyne_rename_warn "$1 has uncommitted changes, not moved to $_mnm_parent/mnemosyne"
        elif ! mv "$1" "$_mnm_parent/mnemosyne"
        then
          mnemosyne_rename_warn "could not move $1 to $_mnm_parent/mnemosyne"
        else
          # shellcheck disable=SC2034 # read by the script that sources this file
          mnemosyne_migrated_clone="$_mnm_parent/mnemosyne"
          if ln -s mnemosyne "$_mnm_parent/agent-home"
          then
            mnemosyne_rename_info "moved $1 to $_mnm_parent/mnemosyne, $_mnm_parent/agent-home links to it"
          else
            mnemosyne_rename_warn "moved $1 to $_mnm_parent/mnemosyne, but could not link $_mnm_parent/agent-home to it"
          fi
          if [ "$(git -C "$_mnm_parent/mnemosyne" worktree list --porcelain | grep -c '^worktree ')" -gt 1 ]
          then
            git -C "$_mnm_parent/mnemosyne" worktree repair \
              || mnemosyne_rename_warn "git worktree repair failed in $_mnm_parent/mnemosyne"
          fi
        fi
      fi
      ;;
    mnemosyne)
      # only an alias file that still names the old path shows a move that died before the link
      if [ "$_mnm_default" = 1 ] && [ ! -e "$_mnm_parent/agent-home" ] && [ ! -L "$_mnm_parent/agent-home" ] \
        && mnemosyne_names_old_clone "$_mnm_parent"
      then
        if ln -s mnemosyne "$_mnm_parent/agent-home"
        then
          mnemosyne_rename_info "linked $_mnm_parent/agent-home to mnemosyne"
        else
          mnemosyne_rename_warn "could not link $_mnm_parent/agent-home to mnemosyne"
        fi
      fi
      ;;
  esac

  unset _mnm_url _mnm_new _mnm_parent _mnm_default
  return 0
}
