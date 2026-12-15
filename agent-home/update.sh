#!/bin/sh

# Only the agent-home this repo cloned into ~/.agents. install.sh is idempotent: it
# links new files and installs the leak-check hook (on Linux it relinks the skills)
agent_home="$HOME/.agents"
private_kb="$agent_home/kb/private"

if [ -e "$agent_home/.git" ]
then
  if [ -n "$(git -C "$agent_home" diff --shortstat 2> /dev/null | tail -n1)" ]
  then
    echo "\033[1;31m──›\033[0m agent-home is dirty, skipping"
  else
    echo "\033[00;32m──›\033[0m updating agent-home"
    if git -C "$agent_home" pull --ff-only
    then
      bash "$agent_home/install.sh" || echo "agent-home install failed"
    else
      echo "agent-home not updated"
    fi

    # the private KB is a separate clone, only present on machines that have it
    if [ -e "$private_kb/.git" ]
    then
      if [ -n "$(git -C "$private_kb" diff --shortstat 2> /dev/null | tail -n1)" ]
      then
        echo "\033[1;31m──›\033[0m the private KB is dirty, skipping"
      else
        echo "\033[00;32m──›\033[0m updating the private KB"
        git -C "$private_kb" pull --ff-only || echo "the private KB not updated"
      fi
    fi
  fi
  echo
fi
