#!/bin/sh

if command -v pacman > /dev/null 2>&1
then
  # pacman will not swap rust for rustup: with --noconfirm it aborts on the
  # conflict. rustup provides rust, so an answer of rustup is not a conflict
  if rust_package=$(pacman -Qq rust 2> /dev/null) && [ "$rust_package" != rustup ]
  then
    echo "$rust_package is installed, leaving out rustup, which conflicts with it"
    grep -vx rustup "$DOTFILES/arch/arch_headless_packages" | sudo pacman -S --needed --noconfirm -
  else
    sudo pacman -S --needed --noconfirm - < "$DOTFILES/arch/arch_headless_packages"
  fi
fi
