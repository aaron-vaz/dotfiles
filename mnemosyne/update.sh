#!/bin/sh

# Only the mnemosyne this repo cloned: the clone the alias file names, else the one next to
# the dotfiles checkout, never ~/.agents.
# install.sh is idempotent: it links new files and installs the leak-check hook (on
# Linux it relinks the skills)
. "$DOTFILES/mnemosyne/resolve.sh"
mnemosyne=$(mnemosyne_resolve)

if mnemosyne_is_clone "$mnemosyne"
then
  if [ -n "$(git -C "$mnemosyne" diff --shortstat 2> /dev/null | tail -n1)" ]
  then
    echo "\033[1;31m──›\033[0m mnemosyne is dirty, skipping"
  else
    echo "\033[00;32m──›\033[0m updating mnemosyne"
    if git -C "$mnemosyne" pull --ff-only
    then
      # a clone that now has the renamed content moves to the mnemosyne name
      . "$DOTFILES/mnemosyne/rename.sh"
      mnemosyne_migrate_clone "$mnemosyne"
      # shellcheck disable=SC2154 # set by mnemosyne_migrate_clone (rename.sh)
      mnemosyne="$mnemosyne_migrated_clone"
      # Omarchy may have relinked the harnesses or added skills since
      . "$DOTFILES/mnemosyne/omarchy-links.sh"
      mnemosyne_omarchy_links "$mnemosyne"
      bash "$mnemosyne/install.sh" || echo "mnemosyne install failed"
    else
      echo "mnemosyne not updated"
    fi

    # the private KB is a separate clone, only present on machines that have it
    private_kb="$mnemosyne/kb/private"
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
elif [ -d "$mnemosyne" ]
then
  echo "\033[1;31m──›\033[0m $mnemosyne is not a mnemosyne clone, skipping: run ./install --only mnemosyne --no-update to install mnemosyne"
  echo
fi
