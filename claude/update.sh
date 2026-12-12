#!/bin/sh

# link the skills added since the install and drop the links of removed ones.
# macOS links the whole skills directory, so it needs neither
if [ "$(uname -s)" != Darwin ] && [ -d "$HOME/.claude/skills" ] && [ ! -L "$HOME/.claude/skills" ]
then
  echo "\033[00;32m──›\033[0m linking claude skills"
  bash "$DOTFILES/claude/link-skills.sh" || echo "\033[1;31m──›\033[0m linking claude skills failed"
  echo
fi

if test "$(whence claude 2> /dev/null)"
then
  echo "\033[00;32m──›\033[0m updating claude"
  claude update
  echo
fi
