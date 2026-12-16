#!/bin/sh
#
# Keeps an agent-home clone working beside Omarchy. Sourced by agent-home/install.sh and
# agent-home/update.sh, after agent-home/resolve.sh; not a module file.
# Usage: agent_home_omarchy_links <clone>
#
# Omarchy treats ~/.agents as its own directory (agent-home is never cloned there): it links
# every harness's global instructions to its own ~/.agents/AGENTS.md
# (omarchy-agent-instructions, run again whenever an AI CLI is installed). That file is not
# agent-home's, so:
#   - a harness link to ~/.agents/AGENTS.md is pointed at agent-home's file for that harness,
#     in the clone. When Omarchy has put its link back, it kept ours as .bak: that .bak is
#     removed when it is a link to the same file.
#   - a harness link into another agent-home clone (one this machine moved away from), at the
#     same relative path as agent-home's file for that harness, is pointed at that file in
#     <clone>, but only when <clone> owns the install: ~/.config/agent-home/root names it.
#     Clones are compared by physical path, so a path through a symlink is the same clone. A
#     link to that path under a directory that is not a clone stays.
#   - skill links in the clone's skills directory that point outside the clone and that git
#     does not track (a skill added through a harness's skills link, which leads into the
#     clone) are added to the clone's .git/info/exclude (local, never committed)
# Real files are never touched. Does nothing without a git clone at <clone>.

agent_home_omarchy_links () {
  _ah="$1"
  [ -e "$_ah/.git" ] || return 0

  # the physical paths of this clone and of the one that owns the install
  _ah_phys="$(CDPATH= cd -- "$_ah" 2> /dev/null && pwd -P || true)"
  _ah_owner=""
  if [ -f "$HOME/.config/agent-home/root" ]
  then
    _ah_owner="$(head -n 1 "$HOME/.config/agent-home/root" 2> /dev/null || true)"
    case "$_ah_owner" in
      /*) _ah_owner="$(CDPATH= cd -- "$_ah_owner" 2> /dev/null && pwd -P)" || _ah_owner="" ;;
      *) _ah_owner="" ;;
    esac
  fi

  _ah_exclude="$_ah/.git/info/exclude"
  for _ah_link in "$_ah"/skills/*
  do
    [ -L "$_ah_link" ] || continue
    _ah_name="${_ah_link##*/}"
    case "$(readlink "$_ah_link")" in
      "$_ah"/*) continue ;;
    esac
    git -C "$_ah" ls-files --error-unmatch "skills/$_ah_name" > /dev/null 2>&1 && continue
    mkdir -p "$_ah/.git/info"
    grep -qxF "/skills/$_ah_name" "$_ah_exclude" 2> /dev/null || echo "/skills/$_ah_name" >> "$_ah_exclude"
  done

  _ah_config="${XDG_CONFIG_HOME:-$HOME/.config}"
  for _ah_pair in \
    "$HOME/.claude/CLAUDE.md|adapters/claude/CLAUDE.md" \
    "$_ah_config/opencode/AGENTS.md|adapters/opencode/AGENTS.md" \
    "$_ah_config/AGENTS.md|global/AGENTS.md" \
    "$HOME/.codex/AGENTS.md|global/AGENTS.md" \
    "$HOME/.pi/agent/AGENTS.md|global/AGENTS.md" \
    "$HOME/.gemini/config/AGENTS.md|global/AGENTS.md"
  do
    _ah_dst="${_ah_pair%%|*}"
    _ah_rel="${_ah_pair#*|}"
    _ah_src="$_ah/$_ah_rel"
    [ -f "$_ah_src" ] || continue
    [ -L "$_ah_dst" ] || continue
    _ah_target="$(readlink "$_ah_dst")"
    if [ "$_ah_target" = "$HOME/.agents/AGENTS.md" ]
    then
      ln -sfn "$_ah_src" "$_ah_dst"
      echo "  linked $_ah_dst -> $_ah_src (it pointed at Omarchy's $HOME/.agents/AGENTS.md)"
      if [ -L "$_ah_dst.bak" ] && [ "$(readlink "$_ah_dst.bak")" = "$_ah_src" ]
      then
        rm "$_ah_dst.bak"
      fi
      continue
    fi
    case "$_ah_target" in
      /*/"$_ah_rel") _ah_old="${_ah_target%/"$_ah_rel"}" ;;
      *) continue ;;
    esac
    [ "$_ah_owner" = "$_ah_phys" ] && agent_home_is_clone "$_ah_old" || continue
    [ "$(CDPATH= cd -- "$_ah_old" 2> /dev/null && pwd -P)" != "$_ah_phys" ] || continue
    ln -sfn "$_ah_src" "$_ah_dst"
    echo "  relinked $_ah_dst -> $_ah_src (it pointed at $_ah_old, another agent-home clone)"
  done

  unset _ah _ah_exclude _ah_link _ah_name _ah_config _ah_pair _ah_rel _ah_dst _ah_src _ah_target _ah_old _ah_phys _ah_owner
}
