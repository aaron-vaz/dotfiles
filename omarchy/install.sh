#!/bin/sh

# Personal Omarchy settings, two parts that skip on their own.
# Hyprland: omarchy/hypr is linked as ~/.config/hypr/dotfiles and loaded from hyprland.lua.
# omarchy refresh hyprland rewrites hyprland.lua and drops the loader.
# Shell: every omarchy/shell/*.json is deep merged into ~/.config/omarchy/shell.json. Only the keys
# in a fragment change. The merge is not live: edit a fragment, then rerun the installer.
# ./install --only omarchy --no-update puts both back.
config_dir="${XDG_CONFIG_HOME:-$HOME/.config}"
hypr_dir="$config_dir/hypr"
shell_json="$config_dir/omarchy/shell.json"

link_hypr() {
  test -f "$hypr_dir/hyprland.lua" || return 0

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
}

# Omarchy creates shell.json, so a missing file means nothing to merge into
merge_shell() {
  test -f "$shell_json" || return 0
  if ! command -v jq > /dev/null 2>&1
  then
    echo "jq not found: skipping the omarchy shell.json merge" >&2
    return 0
  fi

  for fragment in "$DOTFILES"/omarchy/shell/*.json
  do
    test -f "$fragment" || continue

    # same directory as shell.json, so the final mv is atomic
    tmp=$(mktemp "$shell_json.XXXXXX") || return 1
    if ! jq -s '.[0] * .[1]' "$shell_json" "$fragment" > "$tmp"
    then
      rm -f "$tmp"
      echo "could not merge $fragment into $shell_json" >&2
      return 1
    fi

    if cmp -s "$tmp" "$shell_json"
    then
      rm -f "$tmp"
      continue
    fi

    printf "\033[00;32m──›\033[0m merging %s into omarchy shell.json\n" "$(basename "$fragment")"
    # mktemp makes the file 0600: keep the mode of the file it replaces
    chmod --reference="$shell_json" "$tmp"
    mv "$tmp" "$shell_json"
  done
}

# Omarchy only: it ships Hyprland with a Lua config
test "$(uname)" = Linux || exit 0

link_hypr
merge_shell
