# omarchy

Personal Omarchy settings (Linux only): drop-in Lua files in `hypr/` and JSON fragments in `shell/`. `install.sh` links `hypr/` as `~/.config/hypr/dotfiles` and appends a loader to the end of `~/.config/hypr/hyprland.lua`. The loader requires every `*.lua` there in sorted order, so the files load after Omarchy's defaults and the user's own `hypr/*.lua` files. It also deep merges every `shell/*.json` into `~/.config/omarchy/shell.json` with `jq`, so only the keys in a fragment change. The two parts skip on their own: no `hyprland.lua` skips the link, no `shell.json` or no `jq` skips the merge.

## Add a setting

Follow [Add an Omarchy setting](../docs/agents/runbooks.md) in the runbooks.

## Rules

- The installer links the directory, never the files: `require_all` skips files that are symlinks.
- `omarchy refresh hyprland` rewrites `hyprland.lua` and drops the loader. Run `./install --only omarchy --no-update` to put it back.
- Machine-specific settings (monitors, per-host values) do not belong here: keep them in `~/.config/hypr/` or an extension.
- Shell fragments are merged at install time, not live. Run `./install --only omarchy --no-update` after you change one. The merge writes only when the result differs, through a temp file and `mv`, and leaves every other key (bar, dock, plugins) as it is.
- A fragment holds only the keys it owns. Machine-specific `shell.json` keys (bar layout, plugins, dock pins) stay out of the repo, which is public.
- A real `~/.config/hypr/dotfiles` directory is moved aside as `dotfiles.pre-dotfiles`.
