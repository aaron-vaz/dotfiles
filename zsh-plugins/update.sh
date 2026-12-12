#!/bin/sh

plugins_dir="${ZSH_PLUGINS_DIR:-$DOTFILES/zsh-plugins/.plugins}"

if [ -d "$plugins_dir" ]
then
  echo "\033[00;32m──›\033[0m updating ZSH plugins"
  find "$plugins_dir" -name .git -prune | while read -r plugin; do
      echo "$(dirname "$plugin")"
      GIT_CONFIG_GLOBAL=/dev/null git -C "$plugin/.." pull
      echo
  done
fi