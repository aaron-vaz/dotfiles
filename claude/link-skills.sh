#!/usr/bin/env bash
#
# Links each of this repo's Claude Code skills into ~/.claude/skills, and drops
# the links of skills that are gone. Run by claude/install.sh and
# claude/update.sh on Linux.
#
# On Linux, Omarchy creates ~/.claude/skills as a real directory and links its
# own skills into it, so a symlink here would either hide our skills (the link
# lands inside the directory) or make Omarchy write its links into this repo.
# Link each skill into a real directory instead.

set -e

CLAUDE_SRC="$(cd "$(dirname "$0")" && pwd -P)/.claude"
skills_dir="$HOME/.claude/skills"

info () {
  printf '\r  [ \033[00;34m..\033[0m ] %s\n' "$1"
}

success () {
  printf '\r\033[2K  [ \033[00;32mOK\033[0m ] %s\n' "$1"
}

if [ -L "$skills_dir" ]; then
  if [ "$(readlink "$skills_dir")" != "$CLAUDE_SRC/skills" ]; then
    info "$skills_dir is a symlink that is not ours, skills not linked"
    exit 0
  fi
  rm "$skills_dir"
fi
mkdir -p "$skills_dir"

# links to our skills that no longer exist
for link in "$skills_dir"/*; do
  if [ ! -L "$link" ] || [ -e "$link" ]; then
    continue
  fi
  case "$(readlink "$link")" in
    "$CLAUDE_SRC/skills/"*) rm "$link" ;;
  esac
done

for skill in "$CLAUDE_SRC/skills"/*; do
  [ -e "$skill" ] || continue
  name=$(basename "$skill")
  case "$name" in
    .*|*.bak) continue ;;
  esac
  link="$skills_dir/$name"
  if [ -L "$link" ]; then
    case "$(readlink "$link")" in
      "$CLAUDE_SRC/skills/"*) ;;
      *) info "skipping $link: a link that is not ours"; continue ;;
    esac
  elif [ -e "$link" ]; then
    info "skipping $link: not ours"
    continue
  fi
  ln -sfn "$skill" "$link"
done

success "skills/ entries symlinked"
