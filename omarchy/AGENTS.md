# omarchy

Personal Hyprland settings for Omarchy (Linux only), as drop-in Lua files in `hypr/`. `install.sh` links `hypr/` as `~/.config/hypr/dotfiles` and appends a loader to the end of `~/.config/hypr/hyprland.lua`. The loader requires every `*.lua` there in sorted order, so the files load after Omarchy's defaults and the user's own `hypr/*.lua` files.

## Add a setting

Follow [Add an Omarchy setting](../docs/agents/runbooks.md) in the runbooks.

## Rules

- The installer links the directory, never the files: `require_all` skips files that are symlinks.
- `omarchy refresh hyprland` rewrites `hyprland.lua` and drops the loader. Run `./install --only omarchy --no-update` to put it back.
- Machine-specific settings (monitors, per-host values) do not belong here: keep them in `~/.config/hypr/` or an extension.
- A real `~/.config/hypr/dotfiles` directory is moved aside as `dotfiles.pre-dotfiles`.
