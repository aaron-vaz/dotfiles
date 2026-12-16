#!/usr/bin/env bash
#
# Installs agent-home (agent config, KB, hooks, evals) and runs its installer, which
# links Claude Code and OpenCode to it. The config itself lives in
# the agent-home repo (AGENT_HOME_URL names where it is cloned from), not in this repo.
#
# One rule on every machine: agent-home is cloned next to this checkout
# (~/Code/shell/agent-home for ~/Code/shell/dotfiles), never into ~/.agents, which is left
# alone (Omarchy and work laptops keep their own files there). AGENT_HOME_DIR, an absolute
# path outside this repo, names another place.
#
# An existing clone is fast-forwarded. A clone goes to a temporary name first, so a failed
# one leaves nothing behind. A path that holds something else is never touched. AGENT_HOME_URL
# overrides where it is cloned from.
#
# A machine whose install still comes from another clone (the alias file
# ~/.config/agent-home/root names one, or ~/.agents is a clone) is moved over: the new clone's
# installer runs with --adopt. The old clone is never deleted.

set -e

info () {
  printf "\r  [ \033[00;34m..\033[0m ] %s\n" "$1"
}

warn () {
  printf "\r  [ \033[00;33mWARN\033[0m ] %s\n" "$1" >&2
}

. "$DOTFILES/agent-home/resolve.sh"

url="${AGENT_HOME_URL:-git@github.com:aaron-vaz/agent-home.git}"

# a path with `..` and symlinks resolved as far as it exists
real_path () {
  _rp_head="$1"
  _rp_tail=""
  while [ ! -d "$_rp_head" ] && [ "$_rp_head" != / ] && [ "$_rp_head" != . ]
  do
    _rp_tail="/$(basename "$_rp_head")$_rp_tail"
    _rp_head=$(dirname "$_rp_head")
  done
  printf '%s%s' "$(cd "$_rp_head" && pwd -P)" "$_rp_tail"
}

# clone $url to a temporary name beside $1, then rename it; 1, with nothing left behind,
# when the clone fails
clone_to () {
  _ct_tmp="$1.new-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$(dirname "$1")"
  info "cloning agent-home to $1"
  git clone "$url" "$_ct_tmp" || { rm -rf "$_ct_tmp"; return 1; }
  mv "$_ct_tmp" "$1"
}

# fast-forward the clone at $1, or clone there when nothing is there; exit 0 with a
# warning when the path holds something else or the clone fails
install_at () {
  if agent_home_is_clone "$1"
  then
    info "updating agent-home at $1"
    git -C "$1" pull --ff-only || warn "could not fast-forward $1, installing what is there"
  elif [ -e "$1" ] || [ -L "$1" ]
  then
    warn "$1 exists and is not an agent-home clone, nothing done"
    exit 0
  elif ! clone_to "$1"
  then
    warn "could not clone $url, run this module again once git can reach it"
    exit 0
  fi
}

# print the clone that owns the install now when it is not $1: the one the alias file
# names, else a clone at ~/.agents; nothing on a machine with neither
previous_root () {
  _pr_root=""
  if [ -f "$HOME/.config/agent-home/root" ]
  then
    _pr_root=$(head -n 1 "$HOME/.config/agent-home/root" 2> /dev/null || true)
  fi
  case "$_pr_root" in
    /*) agent_home_is_clone "$_pr_root" || _pr_root="" ;;
    *) _pr_root="" ;;
  esac
  if [ -z "$_pr_root" ] && agent_home_is_clone "$HOME/.agents"
  then
    _pr_root="$HOME/.agents"
  fi
  if [ -n "$_pr_root" ] && [ "$(real_path "$_pr_root")" != "$(real_path "$1")" ]
  then
    printf '%s' "$_pr_root"
  fi
}

if [ -n "${AGENT_HOME_DIR:-}" ]
then
  case "$AGENT_HOME_DIR" in
    /*) ;;
    *)
      warn "AGENT_HOME_DIR must be an absolute path, got $AGENT_HOME_DIR"
      exit 1
      ;;
  esac
  dotfiles_real=$(cd "$DOTFILES" && pwd -P)
  for dir in "$AGENT_HOME_DIR" "$(real_path "$AGENT_HOME_DIR")"
  do
    case "$dir/" in
      "$dotfiles_real"/*|"$DOTFILES"/*)
        warn "AGENT_HOME_DIR $AGENT_HOME_DIR is inside the dotfiles repo $DOTFILES, pick a path outside it"
        exit 1
        ;;
    esac
  done
  target="$AGENT_HOME_DIR"
else
  target=$(agent_home_sibling_dir)
fi

install_at "$target"

# Omarchy may have pointed harness links at its own ~/.agents/AGENTS.md: fix them before
# the installer links the harnesses. Links into an old clone move here only when this clone
# already owns the install
. "$DOTFILES/agent-home/omarchy-links.sh"
agent_home_omarchy_links "$target"

previous=$(previous_root "$target")
if [ -n "$previous" ]
then
  "$target/install.sh" --adopt
  info "migrated from $previous to $target: $previous is unused now, delete it after you check it holds nothing you need"
else
  "$target/install.sh"
fi

# the installer succeeded, so this clone owns the install now: after --adopt, move the links
# still left in an old clone
agent_home_omarchy_links "$target"
