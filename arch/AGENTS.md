# arch

Installs the pacman packages the dotfiles modules need. Steps to add one: [runbooks](../docs/agents/runbooks.md).

- `arch_packages` lists one official-repo package name per line. `#` comments and blank lines are dropped before pacman sees them. No AUR packages; the rest of a machine is added by hand.
- `install.sh` does nothing unless `pacman` is on `PATH`. Otherwise it runs `sudo pacman -S --needed --noconfirm -` once with the list, through `pacman_install`, so one unknown name fails the whole list.
- `pacman-install.sh` defines `pacman_install`, which reads package names on stdin. `arch/install.sh` and `gh/install.sh` source it as `. "$DOTFILES/arch/pacman-install.sh"`, and any new module that runs `pacman -S` must do the same, not call pacman itself. Nothing loads it by name, so it is not a module file.
- Trap: on Omarchy (`omarchy-update` on `PATH`) a pacman hook aborts a transaction that upgrades an installed package, which `--needed` still does for a target (or a dependency) behind the package database: "This looks like a direct pacman system upgrade". `pacman_install` first previews with `pacman -S --needed --print-format '%n'` and, when a target is already installed, prints "run 'omarchy update', then rerun this installer", installs nothing and returns 1, which stops `./install` (modules run with `bash -e`). It also prints that line when the hook still aborts the install. It never runs `omarchy-update` (it needs a terminal) and never sets `OMARCHY_ALLOW_DIRECT_PACMAN` (it skips the snapshot and migrations). Without Omarchy it is a plain `sudo pacman -S --needed --noconfirm -`.
- Trap: `rustup` provides `rust` and conflicts with the `rust` package, and `--noconfirm` aborts on the conflict. When `rust` is installed, `install.sh` leaves `rustup` out and prints a line. Never add `rust` to the list.
- Runs before `docker` (alphabetical order), so the `docker` package and its group exist when `docker/install.sh` runs.
- `sh arch/test-pacman-install.sh` runs both installers against a stub `pacman`, `sudo` and `omarchy-update` and needs no Arch machine. Run it after any change to `pacman-install.sh`, `arch/install.sh` or the pacman branch of `gh/install.sh`.
- Do not run the installer on macOS except against a stub `pacman` (recipe in the runbooks); without one it does nothing. Never run `bin/up` to test.
