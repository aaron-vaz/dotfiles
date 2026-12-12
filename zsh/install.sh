#!/bin/sh

# symlinks
ln -sf $DOTFILES/zsh/zshrc.symlink ~/.zshrc

# Linux logs in with bash (Omarchy does): make zsh the login shell
if [ "$(uname)" = Linux ] && command -v zsh > /dev/null 2>&1 && command -v getent > /dev/null 2>&1
then
  zsh_path=$(command -v zsh)
  login_shell=$(getent passwd "$(id -un)" | cut -d: -f7)

  case "$login_shell" in
    */zsh)
      ;;
    *)
      if ! grep -qx "$zsh_path" /etc/shells 2> /dev/null
      then
        echo "$zsh_path is not in /etc/shells: add it there, then run: chsh -s $zsh_path"
      elif [ "${DOTFILES_CHSH:-}" = no ] || [ ! -t 0 ] || ! command -v chsh > /dev/null 2>&1
      then
        echo "run: chsh -s $zsh_path"
      else
        # chsh asks for the account password, so it needs a terminal
        chsh -s "$zsh_path" || echo "chsh failed, run: chsh -s $zsh_path"
      fi
      ;;
  esac
fi
