#!/bin/sh

# Omarchy's ~/.config/tmux/tmux.conf loads after ~/.tmux.conf and overrides it; keep it once as
# <name>.pre-dotfiles. tmux reads both of these paths.
if test "$(uname)" = Linux
then
  for xdg_conf in "${XDG_CONFIG_HOME:-$HOME/.config}/tmux/tmux.conf" "$HOME/.config/tmux/tmux.conf"
  do
    if test -f "$xdg_conf" && test ! -L "$xdg_conf"
    then
      backup="$xdg_conf.pre-dotfiles"
      if test -e "$backup" || test -L "$backup"
      then
        backup="$backup.$(date +%Y%m%d%H%M%S)"
      fi
      mv "$xdg_conf" "$backup"
      echo "moved existing $xdg_conf to $backup"
    fi
  done
fi

# the global git config rewrites https://github.com/ to ssh, and a fresh machine has no ssh key
if test ! -d ~/.tmux/plugins/tpm
then
  GIT_CONFIG_GLOBAL=/dev/null git clone https://github.com/tmux-plugins/tpm ~/.tmux/plugins/tpm
fi

if test $(which tmux 2> /dev/null)
then
  # symlinks, before the plugins: TPM reads the plugin list from the running tmux server, which loads this file
  ln -sf $DOTFILES/tmux/tmux.conf.symlink ~/.tmux.conf

  # TPM talks to the default tmux server, which may already run without this config, so give it a throwaway one
  # exit if this fails: tmux ignores a missing TMUX_TMPDIR and uses the default server
  tmux_socket_dir=$(mktemp -d /tmp/tmux-dotfiles.XXXXXX) || exit 1
  status=0
  (
    unset TMUX
    TMUX_TMPDIR=$tmux_socket_dir
    export TMUX_TMPDIR
    GIT_CONFIG_GLOBAL=/dev/null
    export GIT_CONFIG_GLOBAL
    ~/.tmux/plugins/tpm/bin/install_plugins
    install_status=$?
    # by socket path, so this can never kill the default server
    tmux -S "$tmux_socket_dir/tmux-$(id -u)/default" kill-server 2> /dev/null
    exit $install_status
  ) || status=$?
  rm -rf "$tmux_socket_dir"
  exit $status
fi
