#!/bin/sh

# Only the agent-home this repo cloned: the clone the alias file names, else the one next to
# the dotfiles checkout, never ~/.agents.
# install.sh is idempotent: it links new files and installs the leak-check hook (on
# Linux it relinks the skills)
. "$DOTFILES/agent-home/resolve.sh"
agent_home=$(agent_home_resolve)
private_kb="$agent_home/kb/private"

if agent_home_is_clone "$agent_home"
then
  if [ -n "$(git -C "$agent_home" diff --shortstat 2> /dev/null | tail -n1)" ]
  then
    echo "\033[1;31m──›\033[0m agent-home is dirty, skipping"
  else
    echo "\033[00;32m──›\033[0m updating agent-home"
    if git -C "$agent_home" pull --ff-only
    then
      # Omarchy may have relinked the harnesses or added skills since
      . "$DOTFILES/agent-home/omarchy-links.sh"
      agent_home_omarchy_links "$agent_home"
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
elif [ -d "$agent_home" ]
then
  echo "\033[1;31m──›\033[0m $agent_home is not an agent-home clone, skipping: run ./install --only agent-home --no-update to install agent-home"
  echo
fi
