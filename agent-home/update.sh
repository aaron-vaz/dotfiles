#!/bin/sh

# Only the agent-home this repo cloned into ~/.agents; install.sh links new files
if [ -e "$HOME/.agents/.git" ]
then
  echo "\033[00;32m──›\033[0m updating agent-home"
  git -C "$HOME/.agents" pull --ff-only || echo "agent-home not updated"
  # Linux links each skill into a real ~/.claude/skills, so new ones need linking
  if [ "$(uname -s)" != Darwin ] && [ -d "$HOME/.claude/skills" ] && [ ! -L "$HOME/.claude/skills" ]
  then
    bash "$HOME/.agents/adapters/claude/link-skills.sh" || echo "linking claude skills failed"
  fi
  echo
fi
