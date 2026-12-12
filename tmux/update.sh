#!/bin/sh

if test -d ~/.tmux/plugins/tpm
then
  echo "\033[00;32m──›\033[0m updating tpm"
  GIT_CONFIG_GLOBAL=/dev/null git -C ~/.tmux/plugins/tpm pull
  # tries to delete everything when TMUX_PLUGIN_MANAGER_PATH is unset https://github.com/tmux-plugins/tpm/issues/58
  #~/.tmux/plugins/tpm/bin/clean_plugins
  # all includes tpm itself, whose https remote the global config rewrites to ssh
  GIT_CONFIG_GLOBAL=/dev/null ~/.tmux/plugins/tpm/bin/update_plugins all
  echo
fi
