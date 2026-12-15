#!/bin/sh

. "$DOTFILES/arch/pacman-install.sh"

# Reads package names on stdin, drops comments and blank lines (pacman accepts
# neither), and calls pacman only when a name is left. The grep exit codes
# are ignored on purpose: grep exits 1 on no output
install_packages()
{
  packages=$(grep -v '^[[:space:]]*#' "$1" | grep -v '^[[:space:]]*$')

  # pacman will not swap rust for rustup: with --noconfirm it aborts on the
  # conflict. rustup provides rust, so an answer of rustup is not a conflict
  if rust_package=$(pacman -Qq rust 2> /dev/null) && [ "$rust_package" != rustup ]
  then
    if printf '%s\n' "$packages" | grep -qx rustup
    then
      echo "$rust_package is installed, leaving out rustup, which conflicts with it"
    fi
    packages=$(printf '%s\n' "$packages" | grep -vx rustup)
  fi

  [ -n "$packages" ] || return 0
  printf '%s\n' "$packages" | pacman_install
}

if command -v pacman > /dev/null 2>&1
then
  install_packages "$DOTFILES/arch/arch_packages"
fi
