#!/bin/sh

# ~/.config/nvim links to nvim/config. An existing config is kept once as nvim.pre-dotfiles.
nvim_config="${XDG_CONFIG_HOME:-$HOME/.config}/nvim"
nvim_source="$DOTFILES/nvim/config"

if test "$(readlink "$nvim_config" 2> /dev/null)" != "$nvim_source"
then
  if test -e "$nvim_config" || test -L "$nvim_config"
  then
    backup="$nvim_config.pre-dotfiles"
    if test -e "$backup" || test -L "$backup"
    then
      backup="$backup.$(date +%Y%m%d%H%M%S)"
    fi
    mv "$nvim_config" "$backup"
    echo "moved existing $nvim_config to $backup"
  fi
  printf "\033[00;32m──›\033[0m linking nvim config\n"
  mkdir -p "$(dirname "$nvim_config")"
  ln -s "$nvim_source" "$nvim_config"
fi

# Omarchy writes the current theme to this file and links it as lua/plugins/theme.lua (gitignored).
# Elsewhere LazyVim falls back to tokyonight.
omarchy_theme="$HOME/.local/state/omarchy/current/theme/neovim.lua"
theme_link="$nvim_source/lua/plugins/theme.lua"
if test "$(uname)" = Linux && test -f "$omarchy_theme" && test ! -e "$theme_link" && test ! -L "$theme_link"
then
  printf "\033[00;32m──›\033[0m linking omarchy theme for nvim\n"
  ln -s "$omarchy_theme" "$theme_link"
fi
