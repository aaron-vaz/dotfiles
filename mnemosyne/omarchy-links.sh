#!/bin/sh
#
# Keeps a mnemosyne clone working beside Omarchy. Sourced by mnemosyne/install.sh and
# mnemosyne/update.sh, after mnemosyne/resolve.sh; not a module file.
# Usage: mnemosyne_omarchy_links <clone>
#
# Omarchy treats ~/.agents as its own directory (mnemosyne is never cloned there): it links
# every harness's global instructions to its own ~/.agents/AGENTS.md
# (omarchy-agent-instructions, run again whenever an AI CLI is installed). That file is not
# mnemosyne's, so:
#   - a harness link to ~/.agents/AGENTS.md is pointed at mnemosyne's file for that harness,
#     in the clone. When Omarchy has put its link back, it kept ours as .bak: that .bak is
#     removed when it is a link to the same file.
#   - a harness link into another mnemosyne clone (one this machine moved away from), at the
#     same relative path as mnemosyne's file for that harness, is pointed at that file in
#     <clone>, but only when <clone> owns the install: ~/.config/mnemosyne/root (else the legacy
#     ~/.config/agent-home/root) names it.
#     Clones are compared by physical path, so a path through a symlink is the same clone. A
#     link to that path under a directory that is not a clone stays.
#   - skill links in the clone's skills directory that point outside the clone and that git
#     does not track (a skill added through a harness's skills link, which leads into the
#     clone) are added to the clone's .git/info/exclude (local, never committed)
# Real files are never touched. Does nothing without a git clone at <clone>.

mnemosyne_omarchy_links () {
  _mn="$1"
  [ -e "$_mn/.git" ] || return 0

  # the physical paths of this clone and of the one that owns the install
  _mn_phys="$(CDPATH= cd -- "$_mn" 2> /dev/null && pwd -P || true)"
  _mn_owner="$(mnemosyne_alias_root)"
  case "$_mn_owner" in
    /*) _mn_owner="$(CDPATH= cd -- "$_mn_owner" 2> /dev/null && pwd -P)" || _mn_owner="" ;;
    *) _mn_owner="" ;;
  esac

  _mn_exclude="$_mn/.git/info/exclude"
  for _mn_link in "$_mn"/skills/*
  do
    [ -L "$_mn_link" ] || continue
    _mn_name="${_mn_link##*/}"
    case "$(readlink "$_mn_link")" in
      "$_mn"/*) continue ;;
    esac
    git -C "$_mn" ls-files --error-unmatch "skills/$_mn_name" > /dev/null 2>&1 && continue
    mkdir -p "$_mn/.git/info"
    grep -qxF "/skills/$_mn_name" "$_mn_exclude" 2> /dev/null || echo "/skills/$_mn_name" >> "$_mn_exclude"
  done

  _mn_config="${XDG_CONFIG_HOME:-$HOME/.config}"
  for _mn_pair in \
    "$HOME/.claude/CLAUDE.md|adapters/claude/CLAUDE.md" \
    "$_mn_config/opencode/AGENTS.md|adapters/opencode/AGENTS.md" \
    "$_mn_config/AGENTS.md|global/AGENTS.md" \
    "$HOME/.codex/AGENTS.md|global/AGENTS.md" \
    "$HOME/.pi/agent/AGENTS.md|global/AGENTS.md" \
    "$HOME/.gemini/config/AGENTS.md|global/AGENTS.md"
  do
    _mn_dst="${_mn_pair%%|*}"
    _mn_rel="${_mn_pair#*|}"
    _mn_src="$_mn/$_mn_rel"
    [ -f "$_mn_src" ] || continue
    [ -L "$_mn_dst" ] || continue
    _mn_target="$(readlink "$_mn_dst")"
    if [ "$_mn_target" = "$HOME/.agents/AGENTS.md" ]
    then
      ln -sfn "$_mn_src" "$_mn_dst"
      echo "  linked $_mn_dst -> $_mn_src (it pointed at Omarchy's $HOME/.agents/AGENTS.md)"
      if [ -L "$_mn_dst.bak" ] && [ "$(readlink "$_mn_dst.bak")" = "$_mn_src" ]
      then
        rm "$_mn_dst.bak"
      fi
      continue
    fi
    case "$_mn_target" in
      /*/"$_mn_rel") _mn_old="${_mn_target%/"$_mn_rel"}" ;;
      *) continue ;;
    esac
    [ "$_mn_owner" = "$_mn_phys" ] && mnemosyne_is_clone "$_mn_old" || continue
    [ "$(CDPATH= cd -- "$_mn_old" 2> /dev/null && pwd -P)" != "$_mn_phys" ] || continue
    ln -sfn "$_mn_src" "$_mn_dst"
    echo "  relinked $_mn_dst -> $_mn_src (it pointed at $_mn_old, another mnemosyne clone)"
  done

  unset _mn _mn_exclude _mn_link _mn_name _mn_config _mn_pair _mn_rel _mn_dst _mn_src _mn_target _mn_old _mn_phys _mn_owner
}
