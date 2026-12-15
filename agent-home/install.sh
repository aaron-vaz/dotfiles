#!/usr/bin/env bash
#
# Installs agent-home (agent config, KB, hooks, evals) at ~/.agents and runs its
# installer, which links Claude Code and OpenCode to it. The config itself lives
# in https://github.com/aaron-vaz/agent-home, not in this repo.
#
# AGENT_HOME_URL overrides where it is cloned from.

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
  warn "$agents exists and is not a git repo, nothing done"
  warn "to move it onto agent-home run cutover.sh from a clone of $url"
  exit 0
else
  info "cloning agent-home to $agents"
  if ! git clone "$url" "$agents"
  then
    warn "could not clone $url, run this module again once git can reach it"
    exit 0
  fi
fi

"$agents/install.sh"
