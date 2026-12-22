# nvim

Neovim config for macOS and Linux: LazyVim, with the which-key shortcuts popup (press the leader key, then wait). `install.sh` links `nvim/config/` to `~/.config/nvim` ($XDG_CONFIG_HOME is used when set). An existing config moves once to `nvim.pre-dotfiles`.

## Source

Copied from Omarchy's package, `/usr/share/omarchy-nvim/config`. These files are not copied, because only Omarchy uses them: `all-themes.lua`, `omarchy-theme-hotreload.lua`, `example.lua`, `README.md`, `LICENSE`. Omarchy's migrations skip a `~/.config/nvim` that is a symlink, so a new Omarchy package version does not update this config. Compare the package with `nvim/config/` and pull in changes by hand.

## Theme

On Omarchy, `install.sh` also links `nvim/config/lua/plugins/theme.lua` to `~/.local/state/omarchy/current/theme/neovim.lua`. The theme applies at the next start of Neovim, with no hot reload. The link is in `nvim/config/.gitignore`. On other machines LazyVim uses tokyonight.

## howto (learn LazyVim)

`<leader>h` (Space, then h) opens a cheatsheet of day-to-day keys. Press `/` in it to search "how do I ..." entries, each with the keys spelled out ("Space, then f, then f"). It is plain Lua in `nvim/config/lua/howto/`, with no extra plugin: the key is set in `lua/plugins/howto.lua` (on snacks.nvim), the window and picker are Snacks.

- `entries.lua`: the hand-written entries. Each row has a title, the keys, an explanation, search aliases (`al`), an optional `home` text (puts it on the cheatsheet) and a `kind`: `map` (a real map in every mode of the entry's `mode`, checked with `maparg`), `lsp` or `git` (buffer-local keys, checked against the plugin source), `tree` (Neo-tree keys: the test holds the expected command name per key, checked against the Neo-tree defaults and the LazyVim extra) or `vim` (built in; a `:command` entry is checked with `exists(':cmd')`, other keys are not checked).
- Enter in the search runs the keys of a `map`, `lsp` or `git` entry in the window and buffer the search was opened from (the keys are looked up once, in that buffer, for the preview and for Enter), so buffer-local LSP and gitsigns keys work. Alt+c in the search (Insert and Normal mode, input and list) goes back to the cheatsheet; Ctrl+h stays Backspace. The home view wraps its columns to the editor width (90% of the columns). In the home view a `:` command without an explicit `say` reads "type it, then Enter" (`cheatsheet.home_spoken`); the search and the preview keep the full spelling from `spell.lua`.
- `terms.lua`: the glossary (leader, modes, buffer, window, ...). `live.lua`: the described keymaps of the running Neovim; a hand-written entry with the same keys and mode wins. `spell.lua`: key notation to words. `cheatsheet.lua`: the home view. `init.lua`: the window and the picker.
- To add an entry, add a row to the right `add(...)` block in `entries.lua`. Look the key up in the LazyVim or plugin source first, never guess it.
- Run `bash nvim/test-howto.sh` after any change. It starts a headless Neovim (`-i NONE`, under `timeout 300`) with the linked config, so `~/.config/nvim` must point at `nvim/config/`.

## Plugin versions

`nvim/config/lazy-lock.json` is tracked, so every machine gets the same plugin versions. It holds only the plugins this config uses. Lazy rewrites it in the linked directory when you update plugins: commit the change on purpose.
