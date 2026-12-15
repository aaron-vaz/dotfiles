#!/bin/sh
#
# Keeps an agent-home clone at ~/.agents working beside Omarchy. Sourced by
# agent-home/install.sh and agent-home/update.sh; not a module file.
#
# Omarchy treats ~/.agents as its own: it links its skills into ~/.agents/skills
# and links every harness's global instructions to ~/.agents/AGENTS.md
# (omarchy-agent-instructions, run again whenever an AI CLI is installed). In a
# clone that file is agent-home's contributor guide, so:
#   - skill links that point outside the clone and that git does not track are
#     added to the clone's .git/info/exclude (local, never committed)
#   - a harness link to ~/.agents/AGENTS.md is pointed at agent-home's file for
#     that harness. When Omarchy has put its link back, it kept ours as .bak:
#     that .bak is removed when it is a link to the same file.
# Real files are never touched. Does nothing without a git clone at ~/.agents.

agent_home_omarchy_links () {
  _ah="$HOME/.agents"
  [ -e "$_ah/.git" ] || return 0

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
    _ah_src="$_ah/${_ah_pair#*|}"
    [ -f "$_ah_src" ] || continue
    [ -L "$_ah_dst" ] && [ "$(readlink "$_ah_dst")" = "$_ah/AGENTS.md" ] || continue
    ln -sfn "$_ah_src" "$_ah_dst"
    echo "  linked $_ah_dst -> $_ah_src (it pointed at agent-home's contributor guide)"
    if [ -L "$_ah_dst.bak" ] && [ "$(readlink "$_ah_dst.bak")" = "$_ah_src" ]
    then
      rm "$_ah_dst.bak"
    fi
  done

  unset _ah _ah_exclude _ah_link _ah_name _ah_config _ah_pair _ah_dst _ah_src
}
