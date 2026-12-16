#!/bin/sh

# Personal Omarchy Hyprland settings: omarchy/hypr is linked as ~/.config/hypr/dotfiles and loaded
# from hyprland.lua. omarchy refresh hyprland rewrites hyprland.lua and drops the loader;
# ./install --only omarchy --no-update puts it back.
hypr_dir="${XDG_CONFIG_HOME:-$HOME/.config}/hypr"

# Omarchy only: it ships Hyprland with a Lua config
test "$(uname)" = Linux || exit 0
test -f "$hypr_dir/hyprland.lua" || exit 0

# a real directory here would hide the link; keep it once as dotfiles.pre-dotfiles
if test -e "$hypr_dir/dotfiles" && test ! -L "$hypr_dir/dotfiles"
then
  backup="$hypr_dir/dotfiles.pre-dotfiles"
  if test -e "$backup" || test -L "$backup"
  then
    backup="$backup.$(date +%Y%m%d%H%M%S)"
  fi
  mv "$hypr_dir/dotfiles" "$backup"
  echo "moved existing $hypr_dir/dotfiles to $backup"
fi

# link the directory, not the files: require_all skips files that are symlinks
printf "\033[00;32m──›\033[0m linking omarchy hypr settings\n"
ln -sfn "$DOTFILES/omarchy/hypr" "$hypr_dir/dotfiles"

loader='require("default.hypr.require_all").files(os.getenv("HOME") .. "/.config/hypr/dotfiles", "hypr.dotfiles")'
if ! grep -qF "$loader" "$hypr_dir/hyprland.lua"
then
  printf "\033[00;32m──›\033[0m adding the dotfiles loader to hyprland.lua\n"
  {
    echo
    echo "-- Personal settings from the dotfiles omarchy module, one file per setting,"
    echo "-- loaded last so their o.rebind calls win."
    echo "$loader"
  } >> "$hypr_dir/hyprland.lua"
fi
