#!/usr/bin/env bash
#
# Installs agent-home (agent config, KB, hooks, evals) at ~/.agents and runs its
# installer, which links Claude Code and OpenCode to it. The config itself lives
# in https://github.com/aaron-vaz/agent-home, not in this repo.
#
# AGENT_HOME_URL overrides where it is cloned from. When ~/.agents is a plain
# directory (Omarchy makes one for its AGENTS.md and skills), it asks before
# moving it to ~/.agents.pre-agent-home-<timestamp> and cloning in its place;
# DOTFILES_AGENT_HOME_REPLACE=yes|no answers without asking. Omarchy's skill
# links are carried into the clone.

set -e

info () {
  printf "\r  [ \033[00;34m..\033[0m ] %s\n" "$1"
}

warn () {
  printf "\r  [ \033[00;33mWARN\033[0m ] %s\n" "$1" >&2
}

url="${AGENT_HOME_URL:-git@github.com:aaron-vaz/agent-home.git}"
agents="$HOME/.agents"

if [ -e "$agents/.git" ]
then
  info 'updating agent-home'
  git -C "$agents" pull --ff-only || warn "could not fast-forward $agents, installing what is there"
elif [ -e "$agents" ] || [ -L "$agents" ]
then
  # an old-layout ~/.agents (the KB was in it) needs agent-home's cutover.sh
  if [ -e "$agents/kb/search-kb.sh" ]
  then
    warn "$agents holds the old dotfiles layout, nothing done"
    warn "to move it onto agent-home run cutover.sh from a clone of $url"
    exit 0
  fi

  answer="${DOTFILES_AGENT_HOME_REPLACE:-}"
  if [ -z "$answer" ]
  then
    if [ ! -t 0 ]
    then
      warn "$agents exists and is not a git clone, nothing done"
      warn "set DOTFILES_AGENT_HOME_REPLACE=yes to move it aside and clone agent-home"
      exit 0
    fi
    info "$agents exists and is not a git clone:"
    ls -A "$agents" | sed 's/^/           /'
    printf '  move it to %s.pre-agent-home-<timestamp> and clone agent-home there? [y/N] ' "$agents"
    read -r answer
  fi
  case "$answer" in
    y|Y|yes|YES) ;;
    *)
      info "$agents left as it is"
      exit 0
      ;;
  esac

  # clone beside it first, so a failed clone leaves ~/.agents as it was
  stamp=$(date +%Y%m%d-%H%M%S)
  new="$agents.new-$stamp"
  old="$agents.pre-agent-home-$stamp"
  info "cloning agent-home to $new"
  if ! git clone "$url" "$new"
  then
    rm -rf "$new"
    warn "could not clone $url, $agents left as it is"
    exit 0
  fi
  mv "$agents" "$old"
  mv "$new" "$agents"
  info "moved the old $agents to $old"

  # carry over skill links the clone does not have (Omarchy's own skills)
  if [ -d "$old/skills" ]
  then
    mkdir -p "$agents/skills"
    for link in "$old"/skills/*
    do
      [ -L "$link" ] || continue
      [ -e "$agents/skills/${link##*/}" ] || [ -L "$agents/skills/${link##*/}" ] || cp -P "$link" "$agents/skills/"
    done
  fi
else
  info "cloning agent-home to $agents"
  if ! git clone "$url" "$agents"
  then
    warn "could not clone $url, run this module again once git can reach it"
    exit 0
  fi
fi

. "$DOTFILES/agent-home/omarchy-links.sh"
agent_home_omarchy_links

"$agents/install.sh"
