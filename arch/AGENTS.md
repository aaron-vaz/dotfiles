# arch

Installs the pacman packages the dotfiles modules need. Steps to add one: [runbooks](../docs/agents/runbooks.md).

- `arch_packages` lists one official-repo package name per line. `#` comments and blank lines are dropped before pacman sees them. No AUR packages; the rest of a machine is added by hand.
- `install.sh` does nothing unless `pacman` is on `PATH`. Otherwise it runs `sudo pacman -S --needed --noconfirm -` once with the list, so one unknown name fails the whole list.
- Trap: `rustup` provides `rust` and conflicts with the `rust` package, and `--noconfirm` aborts on the conflict. When `rust` is installed, `install.sh` leaves `rustup` out and prints a line. Never add `rust` to the list.
- Runs before `docker` (alphabetical order), so the `docker` package and its group exist when `docker/install.sh` runs.
- Do not run the installer on macOS except against a stub `pacman` (recipe in the runbooks); without one it does nothing. Never run `bin/up` to test.
