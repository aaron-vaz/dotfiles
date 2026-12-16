# OpenCode

Shell glue for OpenCode. The config itself (instructions, settings, skills) lives in the agent-home repo, cloned by the `agent-home` module next to the dotfiles checkout (never into `~/.agents`): see its `adapters/opencode/README.md`.

## Files

- `aliases.zsh` - Shell aliases for opencode commands
- `functions.zsh` - Shell functions: `oc` (runs opencode; `oc --scratch` runs it in a throwaway temp dir) and `moc` (shorthand for `oc --scratch`)
