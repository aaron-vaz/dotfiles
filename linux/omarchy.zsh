# Omarchy sets up its shell environment in bash only: port what a zsh session needs.
# Does nothing on macOS or on Linux without Omarchy.
omarchy_path=${OMARCHY_PATH:-}
if [[ -z $omarchy_path && -r /etc/omarchy.conf ]]; then
  # written by omarchy-dev-link: export OMARCHY_PATH=<checkout>
  omarchy_path=$(source /etc/omarchy.conf 2>/dev/null; print -r -- "$OMARCHY_PATH")
fi
omarchy_path=${omarchy_path:-/usr/share/omarchy}

if [[ -r $omarchy_path/default/bash/env-bootstrap ]]; then
  export OMARCHY_PATH=$omarchy_path

  # the packaged commands live in /usr/bin; only a dev-linked checkout needs its bin first
  if [[ $omarchy_path != /usr/share/omarchy && -d $omarchy_path/bin ]] && (( ! ${path[(Ie)$omarchy_path/bin]} )); then
    path=($omarchy_path/bin $path)
  fi

  # mise shims and tool versions
  if (( $+commands[mise] )); then
    eval "$(mise activate zsh 2>/dev/null)"
  fi

  # the claude/codex account dispatchers must come before real tool directories, as in
  # Omarchy's bash init, which re-applies this after every mise hook
  _omarchy_agent_accounts_path() {
    local dir=$HOME/.local/state/omarchy/agent-accounts/bin
    if [[ -d $dir && ${path[1]} != $dir ]]; then
      path=($dir ${path:#$dir})
    fi
  }
  autoload -Uz add-zsh-hook
  add-zsh-hook precmd _omarchy_agent_accounts_path
  _omarchy_agent_accounts_path

  # env from Omarchy's default/bash/envs that terminal tools rely on
  if (( $+commands[omarchy-launch-browser] )); then
    export BROWSER=${BROWSER:-omarchy-launch-browser}
  fi
  export BAT_THEME=${BAT_THEME:-ansi}
  if (( $+commands[bat] )); then
    export MANROFFOPT=${MANROFFOPT:--c}
    export MANPAGER=${MANPAGER:-"sh -c 'col -bx | bat -l man -p'"}
  fi
fi
unset omarchy_path
