#!/usr/bin/env bash

cd "$(dirname "$0")/.."
DOTFILES_ROOT=$(pwd -P)

set -e

echo ''

info () {
  printf "\r  [ \033[00;34m..\033[0m ] $1\n"
}

success () {
  printf "\r\033[2K  [ \033[00;32mOK\033[0m ] $1\n"
}

info 'setting up opencode config directory'
mkdir -p ~/.config/opencode

# Omarchy writes its own opencode.json as a regular file; keep it once as
# <name>.pre-dotfiles before the link replaces it.
link_file () {
  target="$2"
  if [ -f "$target" ] && [ ! -L "$target" ]; then
    backup="$target.pre-dotfiles"
    if [ -e "$backup" ] || [ -L "$backup" ]; then
      backup="$backup.$(date +%Y%m%d%H%M%S)"
    fi
    mv "$target" "$backup"
    info "moved existing $target to $backup"
  fi
  ln -sf "$1" "$target"
}

info 'symlinking opencode configuration'

if [ -f "$DOTFILES_ROOT/opencode/.opencode/AGENTS.md" ]; then
  link_file "$DOTFILES_ROOT/opencode/.opencode/AGENTS.md" ~/.config/opencode/AGENTS.md
  success 'AGENTS.md symlinked'
fi

if [ -f "$DOTFILES_ROOT/opencode/.opencode/settings.json" ]; then
  link_file "$DOTFILES_ROOT/opencode/.opencode/settings.json" ~/.config/opencode/settings.json
  success 'settings.json symlinked'
fi

if [ -f "$DOTFILES_ROOT/opencode/.opencode/opencode.json" ]; then
  link_file "$DOTFILES_ROOT/opencode/.opencode/opencode.json" ~/.config/opencode/opencode.json
  success 'opencode.json symlinked'
fi

if [ -f "$DOTFILES_ROOT/opencode/.opencode/oh-my-opencode.json" ]; then
  link_file "$DOTFILES_ROOT/opencode/.opencode/oh-my-opencode.json" ~/.config/opencode/oh-my-opencode.json
  success 'oh-my-opencode.json symlinked'
fi

if [ -d "$DOTFILES_ROOT/opencode/.opencode/skills" ]; then
  ln -sfn "$DOTFILES_ROOT/opencode/.opencode/skills" ~/.config/opencode/skills
  success 'skills directory symlinked'
fi

if [ -d "$DOTFILES_ROOT/opencode/.opencode/kb" ]; then
  ln -sfn "$DOTFILES_ROOT/opencode/.opencode/kb" ~/.config/opencode/kb
  success 'kb directory symlinked'
fi

if [ -d "$DOTFILES_ROOT/opencode/.opencode/snippet" ]; then
  ln -sfn "$DOTFILES_ROOT/opencode/.opencode/snippet" ~/.config/opencode/snippet
  success 'snippet directory symlinked'
fi

if [ -d "$DOTFILES_ROOT/opencode/.opencode/learnings" ]; then
  ln -sfn "$DOTFILES_ROOT/opencode/.opencode/learnings" ~/.config/opencode/learnings
  success 'learnings directory symlinked'
fi

success 'opencode configuration installed'
