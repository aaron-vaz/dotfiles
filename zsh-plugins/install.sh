#!/bin/bash
install_plugin() {
  plugin=$1
  location=$2

  if [ -d "$location/$plugin" ]
  then
    echo "$plugin is already installed"
    return
  fi

  # public repo: ignore the global gitconfig, whose github.com -> git@github.com: rewrite needs an SSH key
  GIT_CONFIG_GLOBAL=/dev/null git clone --depth 1 "https://github.com/$plugin.git" "$location/$plugin"
}

plugin_dir=zsh-plugins/.plugins

plugins=(
  Aloxaf/fzf-tab
  hlissner/zsh-autopair
  srijanshetty/zsh-pip-completion
  zsh-users/zsh-autosuggestions
  zsh-users/zsh-completions
  zsh-users/zsh-history-substring-search
  zsh-users/zsh-syntax-highlighting
)

mkdir -p "$plugin_dir"

# install plugins
for plugin in "${plugins[@]}"; do
  echo ""
  echo "\033[00;32m──›\033[0m installing $plugin"
  echo ""
  
  install_plugin "$plugin" "$plugin_dir"
done

# install prompt
echo ""
echo "\033[00;32m──›\033[0m installing Starship prompt"
echo ""

# Omarchy and other distros ship starship: keep that one
if command -v starship > /dev/null 2>&1
then
  echo "starship is already installed"
  exit 0
fi

# -y skips the prompt; on Linux install into ~/.local/bin, which needs no sudo
if [ "$(uname)" = Linux ]
then
  mkdir -p "$HOME/.local/bin"
  sh -c "$(curl -fsSL https://starship.rs/install.sh)" -- -y -b "$HOME/.local/bin"
else
  sh -c "$(curl -fsSL https://starship.rs/install.sh)" -- -y
fi
