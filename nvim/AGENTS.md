# nvim

Neovim config for macOS and Linux: LazyVim, with the which-key shortcuts popup (press the leader key, then wait). `install.sh` links `nvim/config/` to `~/.config/nvim` ($XDG_CONFIG_HOME is used when set). An existing config moves once to `nvim.pre-dotfiles`.

## Source

Copied from Omarchy's package, `/usr/share/omarchy-nvim/config`. These files are not copied, because only Omarchy uses them: `all-themes.lua`, `omarchy-theme-hotreload.lua`, `example.lua`, `README.md`, `LICENSE`. Omarchy's migrations skip a `~/.config/nvim` that is a symlink, so a new Omarchy package version does not update this config. Compare the package with `nvim/config/` and pull in changes by hand.

## Theme

On Omarchy, `install.sh` also links `nvim/config/lua/plugins/theme.lua` to `~/.local/state/omarchy/current/theme/neovim.lua`. The theme applies at the next start of Neovim, with no hot reload. The link is in `nvim/config/.gitignore`. On other machines LazyVim uses tokyonight.

## Plugin versions

`nvim/config/lazy-lock.json` is tracked, so every machine gets the same plugin versions. It holds only the plugins this config uses. Lazy rewrites it in the linked directory when you update plugins: commit the change on purpose.
