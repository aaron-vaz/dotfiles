#!/bin/sh

# Sourced by the modules that install with pacman (arch, gh). Not a module
# file: nothing loads it by name.

omarchy_upgrade_notice()
{
  echo "Omarchy: packages need upgrading first. Run 'omarchy update', then rerun this installer." >&2
}

# Installs the package names read on stdin, one per line, with pacman. Returns
# pacman's status, so a module run with bash -e (as ./install does) stops on a
# failure.
#
# Omarchy's pacman hook aborts any transaction that upgrades an installed
# package, as a direct system upgrade. --needed still upgrades an installed
# target that is behind the package database, and so does a dependency.
# Omarchy's updater is the way to upgrade and needs a terminal, so this never
# runs it, and never sets OMARCHY_ALLOW_DIRECT_PACMAN, which would bypass the
# snapshot and the migrations. Without Omarchy it is a plain install.
pacman_install()
{
  pacman_packages=$(cat)
  [ -n "$pacman_packages" ] || return 0

  if ! command -v omarchy-update > /dev/null 2>&1
  then
    printf '%s\n' "$pacman_packages" | sudo pacman -S --needed --noconfirm -
    return
  fi

  # --print changes nothing and needs no root. %n prints every package of the
  # transaction, dependencies included. A failed preview is left to the real
  # run below, which prints pacman's own error
  pacman_targets=$(printf '%s\n' "$pacman_packages" \
    | pacman -S --needed --noconfirm --print-format '%n' - 2> /dev/null) || pacman_targets=
  pacman_upgrades=
  for pacman_name in $pacman_targets
  do
    if pacman -Qq "$pacman_name" > /dev/null 2>&1
    then
      pacman_upgrades="$pacman_upgrades $pacman_name"
    fi
  done
  if [ -n "$pacman_upgrades" ]
  then
    echo "Omarchy: these installed packages would be upgraded:$pacman_upgrades" >&2
    omarchy_upgrade_notice
    return 1
  fi

  # tee keeps pacman's output on screen and in a file to look for the hook
  # text, and the status goes through a file because a pipe hides it
  pacman_dir=$(mktemp -d)
  echo 0 > "$pacman_dir/status"
  {
    printf '%s\n' "$pacman_packages" | sudo pacman -S --needed --noconfirm - 2>&1 || echo $? > "$pacman_dir/status"
  } | tee "$pacman_dir/output"
  pacman_status=$(cat "$pacman_dir/status")
  if [ "$pacman_status" != 0 ] && grep -q OMARCHY_ALLOW_DIRECT_PACMAN "$pacman_dir/output"
  then
    omarchy_upgrade_notice
  fi
  rm -rf "$pacman_dir"
  return "$pacman_status"
}
