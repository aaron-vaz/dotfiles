# docker

`install.sh` does what the docker package does not: it starts the daemon and puts the user in the docker group. Rules for such steps: [modules.md](../docs/agents/modules.md) ("Services and groups").

- On Linux with systemd and sudo it runs `sudo systemctl enable --now docker.service` and `sudo usermod -aG docker <user>`, each only when not already done. A second run changes nothing.
- It does nothing on macOS (Docker Desktop is a cask in `homebrew/Brewfile.apps`), with `DOTFILES_DOCKER=no`, without the `docker` command, without `/run/systemd/system` (containers, WSL without systemd) and without `sudo`.
- A failed step warns and the script still exits 0, so one problem never stops `./install`. As root it adds no group.
- `DOCKER_SYSTEMD_DIR` replaces `/run/systemd/system` in the check above. It is for tests only: point it at a temporary directory and stub `systemctl`, `sudo`, `getent` and `usermod` on `PATH`.
- The docker group is root-equivalent. The script prints that after adding the user; keep the message.
- The group applies after the next login (or `newgrp docker`).
- `arch/install.sh` runs first and installs the package.
- `env.zsh` only adds Docker Desktop's completions to `fpath`.
