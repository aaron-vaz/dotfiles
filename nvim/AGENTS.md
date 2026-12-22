# nvim

Neovim config for macOS and Linux: LazyVim, with the which-key shortcuts popup (press the leader key, then wait). `install.sh` links `nvim/config/` to `~/.config/nvim` ($XDG_CONFIG_HOME is used when set). An existing config moves once to `nvim.pre-dotfiles`.

## Source

Copied from Omarchy's package, `/usr/share/omarchy-nvim/config`. These files are not copied, because only Omarchy uses them: `all-themes.lua`, `omarchy-theme-hotreload.lua`, `example.lua`, `README.md`, `LICENSE`. Omarchy's migrations skip a `~/.config/nvim` that is a symlink, so a new Omarchy package version does not update this config. Compare the package with `nvim/config/` and pull in changes by hand.

## Theme

On Omarchy, `install.sh` also links `nvim/config/lua/plugins/theme.lua` to `~/.local/state/omarchy/current/theme/neovim.lua`. The theme applies at the next start of Neovim, with no hot reload. The link is in `nvim/config/.gitignore`. On other machines LazyVim uses tokyonight.

## howto (learn LazyVim)

`<leader>h` (Space, then h) opens a cheatsheet of day-to-day keys. Press `/` in it to search "how do I ..." entries, each with the keys spelled out ("Space, then f, then f"). It is plain Lua in `nvim/config/lua/howto/`, with no extra plugin: the key is set in `lua/plugins/howto.lua` (on snacks.nvim), the window and picker are Snacks.

- `entries.lua`: the hand-written entries. Each row has a title, the keys, an explanation, search aliases (`al`), an optional `home` text (puts it on the cheatsheet) and a `kind`: `map` (a real Normal-mode map, checked with `maparg`), `lsp`, `git` or `tree` (buffer-local keys, checked against the plugin source) or `vim` (built in, not checked).
- `terms.lua`: the glossary (leader, modes, buffer, window, ...). `live.lua`: the described keymaps of the running Neovim; a hand-written entry with the same keys and mode wins. `spell.lua`: key notation to words. `cheatsheet.lua`: the home view. `init.lua`: the window and the picker.
- To add an entry, add a row to the right `add(...)` block in `entries.lua`. Look the key up in the LazyVim or plugin source first, never guess it.
- Run `bash nvim/test-howto.sh` after any change. It starts a headless Neovim with the linked config, so `~/.config/nvim` must point at `nvim/config/`.

## Plugin versions

`nvim/config/lazy-lock.json` is tracked, so every machine gets the same plugin versions. It holds only the plugins this config uses. Lazy rewrites it in the linked directory when you update plugins: commit the change on purpose.
