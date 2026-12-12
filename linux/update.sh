#!/bin/sh

if test "$(uname)" = "Linux"
then
  if command -v apt-get > /dev/null 2>&1
  then
    echo "\033[00;32m──›\033[0m updating apt-get"
    sudo apt-get update
    set +e
    sudo apt-get dist-upgrade
    sudo apt-get autoremove
    set -e
    sudo apt-get clean
    echo
  elif command -v dnf > /dev/null 2>&1
  then
    echo "\033[00;32m──›\033[0m updating dnf"
    sudo dnf clean all
    set +e
    sudo dnf update
    sudo dnf autoremove
    set -e
    sudo dnf clean all
    echo
  elif command -v omarchy-update > /dev/null 2>&1
  then
    # Omarchy's pacman hook aborts a direct pacman -Syu. Its updater needs a terminal (sudo password, prompts) and also snapshots, migrates and removes orphans.
    echo "\033[00;32m──›\033[0m updating omarchy"
    if test -t 0 && test -t 1
    then
      # the updater ends by running $OMARCHY_PATH/bin/omarchy-update-restart, and only Omarchy's own shell setup exports it
      OMARCHY_PATH="${OMARCHY_PATH:-/usr/share/omarchy}" omarchy-update || echo "omarchy-update failed (exit $?), run omarchy update by hand"
    else
      echo "no terminal for the sudo prompt, skipping: run omarchy update by hand"
    fi
    echo
  elif command -v yay > /dev/null 2>&1
  then
    echo "\033[00;32m──›\033[0m updating aur"
    yay -Syu
    set +e
    yay -Rns $(yay -Qtdq)
    set -e
    echo
  elif command -v pacman > /dev/null 2>&1
  then
    echo "\033[00;32m──›\033[0m updating pacman"
    sudo pacman -Syu
    set +e
    sudo pacman -Rns $(pacman -Qtdq)
    set -e
    echo
  fi
fi