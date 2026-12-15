#!/bin/sh

# A claude installed from a system package (Omarchy ships claude-code) cannot
# update itself: the system updater does it, so skip it here
if test "$(whence claude 2> /dev/null)"
then
  if command -v pacman > /dev/null 2>&1 && pacman -Q claude-code > /dev/null 2>&1
  then
    echo "\033[00;32m──›\033[0m claude comes from the claude-code package, the system update covers it"
  else
    echo "\033[00;32m──›\033[0m updating claude"
    claude update || echo "claude update failed (exit $?)"
  fi
  echo
fi
