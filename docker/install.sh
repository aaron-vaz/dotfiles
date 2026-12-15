#!/bin/sh

# Does what the docker package does not: starts the daemon and puts the user in the docker group.
# arch/install.sh runs first (alphabetical), so the package is there. macOS uses Docker Desktop.
# DOTFILES_DOCKER=no skips this module. DOCKER_SYSTEMD_DIR is for tests only.

warn() {
  echo "docker: $*, skipping" >&2
}

if test "$(uname)" != Linux
then
  exit 0
fi

if test "${DOTFILES_DOCKER:-}" = no
then
  exit 0
fi

if ! command -v docker > /dev/null 2>&1
then
  echo "docker is not installed, skipping the daemon and group setup"
  exit 0
fi

# containers and WSL without systemd have no running systemd to talk to
if test ! -d "${DOCKER_SYSTEMD_DIR:-/run/systemd/system}"
then
  echo "systemd is not running, skipping the docker daemon and group setup"
  exit 0
fi

if ! command -v sudo > /dev/null 2>&1
then
  exit 0
fi

if ! systemctl cat docker.service > /dev/null 2>&1
then
  warn "docker.service not found (only the docker CLI is installed?)"
elif ! systemctl is-enabled --quiet docker.service > /dev/null 2>&1 \
  || ! systemctl is-active --quiet docker.service > /dev/null 2>&1
then
  echo "enabling and starting docker.service"
  sudo systemctl enable --now docker.service || warn "could not enable docker.service"
fi

user=${USER:-$(id -un)}

if test "$(id -u)" = 0
then
  echo "running as root, not adding a user to the docker group"
  exit 0
fi

# by user name, not plain "id -nG": that lists this session's groups, so a second run before the next login would add the user again
case " $(id -nG "$user" 2> /dev/null) " in
  *" docker "*)
    exit 0
    ;;
esac

if ! getent group docker > /dev/null 2>&1
then
  warn "no docker group (the docker package creates it)"
  exit 0
fi

if sudo usermod -aG docker "$user"
then
  echo "added $user to the docker group: it applies after the next login (or run: newgrp docker)"
  echo "the docker group is root-equivalent: anyone in it can get root through docker"
else
  warn "could not add $user to the docker group"
fi

exit 0
