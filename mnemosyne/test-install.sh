#!/usr/bin/env bash

# Runs mnemosyne/install.sh, mnemosyne/update.sh, mnemosyne/resolve.sh, mnemosyne/omarchy-links.sh
# and the cc launcher's clone lookup against a local bare repo standing in for mnemosyne, in a
# temporary HOME and DOTFILES. No network. Run it from anywhere: bash mnemosyne/test-install.sh
# The stand-in's install.sh records the clone it runs from in $INSTALL_LOG and its arguments in
# $ARGS_LOG, and writes the alias file the way the repo's own installer does.

set -u

# the caller's config dir and clone would lead the scripts under test to the real harness links
unset XDG_CONFIG_HOME MNEMOSYNE_HOME MNEMOSYNE_DIR MNEMOSYNE_URL

module=$(cd "$(dirname "$0")" && pwd -P)

tmp=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

home=$tmp/home
work=$tmp/work
dotfiles=$work/dotfiles
sibling=$work/mnemosyne
upstream=$tmp/aaron-vaz/mnemosyne.git
INSTALL_LOG=$tmp/install.log
ARGS_LOG=$tmp/args.log

# git must read no config of the machine running the test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export INSTALL_LOG ARGS_LOG

passed=0
failed=0
output=""
status=0

check() {
  if [ "$2" = "$3" ]
  then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    echo "FAIL $1: expected [$3], got [$2]"
    echo "--- output"; echo "$output"
  fi
}

has() {
  case "$2" in
    *"$3"*) check "$1" yes yes ;;
    *) check "$1" "missing: $3" yes ;;
  esac
}

lacks() {
  case "$2" in
    *"$3"*) check "$1" "found: $3" none ;;
    *) check "$1" none none ;;
  esac
}

# the stand-in mnemosyne: a KB search script (what marks a clone), the adapter files the Omarchy
# links point at, a tracked skill link, and an installer
seed=$tmp/seed
mkdir -p "$seed/kb" "$seed/adapters/claude" "$seed/adapters/opencode" "$seed/global" "$seed/skills"
git init -q -b main "$seed"
touch "$seed/kb/search-kb.sh"
echo claude > "$seed/adapters/claude/CLAUDE.md"
echo opencode > "$seed/adapters/opencode/AGENTS.md"
echo global > "$seed/global/AGENTS.md"
ln -s /somewhere/tracked "$seed/skills/tracked-link"
mkdir -p "$seed/.claude-plugin"
printf '{\n  "name": "mnemosyne",\n  "plugins": [{ "name": "mnemosyne" }]\n}\n' > "$seed/.claude-plugin/marketplace.json"
cat > "$seed/install.sh" << 'EOF'
#!/usr/bin/env bash
root=$(cd "$(dirname "$0")" && pwd -P)
echo "$root" >> "$INSTALL_LOG"
echo "[$*]" >> "$ARGS_LOG"
[ -z "${FAIL_ADOPT:-}" ] || [ "$*" != --adopt ] || exit 1
mkdir -p "$HOME/.config/mnemosyne"
echo "$root" > "$HOME/.config/mnemosyne/root"
EOF
chmod +x "$seed/install.sh"
git -C "$seed" add -A
git -C "$seed" commit -q -m init
git clone -q --bare "$seed" "$upstream"

# a commit the clones have not seen
publish() {
  echo "$1" > "$seed/$1"
  git -C "$seed" add -A
  git -C "$seed" commit -q -m "$1"
  git -C "$seed" push -q "$upstream" main
}

# clean slate: an empty HOME, the module and cc copied from this checkout, no clones, empty logs
fresh() {
  rm -rf "$home" "$work" "$tmp"/*.snapshot
  mkdir -p "$home" "$dotfiles/claude"
  cp -R "$module" "$dotfiles/mnemosyne"
  cp "$module/../claude/functions.zsh" "$dotfiles/claude/functions.zsh"
  : > "$INSTALL_LOG"
  : > "$ARGS_LOG"
}

# a ~/.agents that is not a clone, as Omarchy or a work laptop leaves it
foreign_agents() {
  mkdir -p "$home/.agents/skills" "$home/.agents/notes"
  echo "unrelated" > "$home/.agents/AGENTS.md"
  echo "work file" > "$home/.agents/notes/todo.txt"
  ln -s /somewhere/else "$home/.agents/skills/omarchy-skill"
}

# every path and file checksum below $1, to prove a directory did not change
snapshot() {
  (cd "$1" && { find . | LC_ALL=C sort; find . -type f -exec cksum {} + | LC_ALL=C sort; })
}

# run_install [VAR=value ...]: ./install runs a module with bash -e and no terminal
run_install() {
  output=$(env -u MNEMOSYNE_DIR HOME="$home" DOTFILES="$dotfiles" MNEMOSYNE_URL="$upstream" "$@" \
    bash -e "$dotfiles/mnemosyne/install.sh" < /dev/null 2>&1)
  status=$?
}

# run_update <shell>: bin/up sources update.sh in zsh
run_update() {
  output=$(HOME="$home" DOTFILES="$dotfiles" "$1" -c '. "$DOTFILES/mnemosyne/update.sh"' < /dev/null 2>&1)
  status=$?
}

installed() {
  cat "$INSTALL_LOG"
}

install_args() {
  cat "$ARGS_LOG"
}

head_of() {
  git -C "$1" rev-parse HEAD
}

# fresh machine: cloned beside dotfiles, ~/.agents never created
fresh
run_install
check "fresh: status" "$status" 0
check "fresh: cloned beside dotfiles" "$(test -e "$sibling/.git" && echo yes)" yes
check "fresh: installer ran from the sibling" "$(installed)" "$sibling"
check "fresh: plain install" "$(install_args)" "[]"
check "fresh: ~/.agents stays absent" "$(test -e "$home/.agents" && echo yes)" ""
check "fresh: head" "$(head_of "$sibling")" "$(head_of "$upstream")"
check "fresh: alias names the sibling" "$(cat "$home/.config/mnemosyne/root")" "$sibling"
lacks "fresh: no migration message" "$output" "migrated from"

# a second run: the alias names the sibling, the clone is fast-forwarded, a plain install
publish second
run_install
check "second run: status" "$status" 0
check "second run: fast-forwarded" "$(head_of "$sibling")" "$(head_of "$upstream")"
check "second run: installer ran again" "$(installed)" "$sibling
$sibling"
check "second run: plain install" "$(install_args)" "[]
[]"
lacks "second run: no migration message" "$output" "migrated from"

# a plain ~/.agents with files: byte-identical, nothing moved aside
fresh
foreign_agents
snapshot "$home/.agents" > "$tmp/agents.snapshot"
run_install
check "foreign ~/.agents: status" "$status" 0
check "foreign ~/.agents: installer ran from the sibling" "$(installed)" "$sibling"
check "foreign ~/.agents: plain install" "$(install_args)" "[]"
check "foreign ~/.agents: byte-identical" "$(snapshot "$home/.agents")" "$(cat "$tmp/agents.snapshot")"
check "foreign ~/.agents: no prompt text" "$(printf '%s' "$output" | grep -c 'move it aside')" 0

# the old layout (the KB inside ~/.agents, no clone) is not migrated here: plain install, ~/.agents untouched
fresh
mkdir -p "$home/.agents/kb"
touch "$home/.agents/kb/search-kb.sh"
snapshot "$home/.agents" > "$tmp/agents.snapshot"
run_install
check "old layout: status" "$status" 0
check "old layout: installer ran from the sibling" "$(installed)" "$sibling"
check "old layout: plain install" "$(install_args)" "[]"
check "old layout: ~/.agents byte-identical" "$(snapshot "$home/.agents")" "$(cat "$tmp/agents.snapshot")"

# migration, ~/.agents is an old mnemosyne clone: --adopt, the old clone untouched, then plain installs
fresh
git clone -q "$upstream" "$home/.agents"
snapshot "$home/.agents" > "$tmp/agents.snapshot"
run_install
check "migrate ~/.agents: status" "$status" 0
check "migrate ~/.agents: installer ran from the sibling" "$(installed)" "$sibling"
check "migrate ~/.agents: --adopt" "$(install_args)" "[--adopt]"
has "migrate ~/.agents: says where from" "$output" "migrated from $home/.agents to $sibling"
has "migrate ~/.agents: says it can be deleted" "$output" "delete it after you check"
check "migrate ~/.agents: old clone untouched" "$(snapshot "$home/.agents")" "$(cat "$tmp/agents.snapshot")"
check "migrate ~/.agents: alias names the sibling" "$(cat "$home/.config/mnemosyne/root")" "$sibling"
run_install
check "migrate ~/.agents: second run is plain" "$(install_args)" "[--adopt]
[]"
lacks "migrate ~/.agents: second run says nothing of migrating" "$output" "migrated from"
check "migrate ~/.agents: old clone still untouched" "$(snapshot "$home/.agents")" "$(cat "$tmp/agents.snapshot")"

# migration, the alias file names a clone somewhere else, ~/.agents is plain
fresh
foreign_agents
git clone -q "$upstream" "$tmp/old/mnemosyne-old"
mkdir -p "$home/.config/mnemosyne"
echo "$tmp/old/mnemosyne-old" > "$home/.config/mnemosyne/root"
snapshot "$tmp/old/mnemosyne-old" > "$tmp/old.snapshot"
snapshot "$home/.agents" > "$tmp/agents.snapshot"
run_install
check "migrate alias: status" "$status" 0
check "migrate alias: --adopt" "$(install_args)" "[--adopt]"
has "migrate alias: says where from" "$output" "migrated from $tmp/old/mnemosyne-old to $sibling"
check "migrate alias: old clone untouched" "$(snapshot "$tmp/old/mnemosyne-old")" "$(cat "$tmp/old.snapshot")"
check "migrate alias: ~/.agents byte-identical" "$(snapshot "$home/.agents")" "$(cat "$tmp/agents.snapshot")"
rm -rf "$tmp/old"

# an alias that names nothing is no previous root: plain install
fresh
mkdir -p "$home/.config/mnemosyne"
echo "$tmp/gone" > "$home/.config/mnemosyne/root"
run_install
check "stale alias: status" "$status" 0
check "stale alias: plain install" "$(install_args)" "[]"

# the sibling is already a clone: fast-forwarded
fresh
git clone -q "$upstream" "$sibling"
publish third
run_install
check "sibling clone: status" "$status" 0
check "sibling clone: fast-forwarded" "$(head_of "$sibling")" "$(head_of "$upstream")"
check "sibling clone: installer ran" "$(installed)" "$sibling"

# the sibling is something else: left alone
fresh
foreign_agents
mkdir -p "$sibling"
echo "mine" > "$sibling/file"
snapshot "$sibling" > "$tmp/sibling.snapshot"
run_install
check "sibling not a clone: status" "$status" 0
has "sibling not a clone: warns" "$output" "is not a mnemosyne clone"
check "sibling not a clone: nothing installed" "$(installed)" ""
check "sibling not a clone: untouched" "$(snapshot "$sibling")" "$(cat "$tmp/sibling.snapshot")"

# a git checkout without the KB script is not a mnemosyne clone either
fresh
git init -q "$sibling"
run_install
has "sibling other repo: warns" "$output" "is not a mnemosyne clone"
check "sibling other repo: nothing installed" "$(installed)" ""

# MNEMOSYNE_DIR: an absolute path outside dotfiles replaces the sibling
fresh
foreign_agents
snapshot "$home/.agents" > "$tmp/agents.snapshot"
run_install MNEMOSYNE_DIR="$tmp/elsewhere/mnemosyne-custom"
check "MNEMOSYNE_DIR: status" "$status" 0
check "MNEMOSYNE_DIR: installer ran from it" "$(installed)" "$tmp/elsewhere/mnemosyne-custom"
check "MNEMOSYNE_DIR: ~/.agents byte-identical" "$(snapshot "$home/.agents")" "$(cat "$tmp/agents.snapshot")"
check "MNEMOSYNE_DIR: no sibling" "$(test -e "$sibling" && echo yes)" ""

# MNEMOSYNE_DIR must be absolute
fresh
mkdir -p "$tmp/cwd"
output=$(cd "$tmp/cwd" && env HOME="$home" DOTFILES="$dotfiles" MNEMOSYNE_URL="$upstream" MNEMOSYNE_DIR=relative/mnemosyne-custom \
  bash -e "$dotfiles/mnemosyne/install.sh" < /dev/null 2>&1)
status=$?
check "MNEMOSYNE_DIR relative: refused" "$([ "$status" -ne 0 ] && echo yes)" yes
has "MNEMOSYNE_DIR relative: says why" "$output" "must be an absolute path"
check "MNEMOSYNE_DIR relative: nothing created" "$(ls -A "$tmp/cwd")" ""
check "MNEMOSYNE_DIR relative: nothing installed" "$(installed)" ""

# MNEMOSYNE_DIR must be outside the dotfiles repo, however the path is spelled
fresh
run_install MNEMOSYNE_DIR="$dotfiles/nested/mnemosyne-custom"
check "MNEMOSYNE_DIR inside dotfiles: refused" "$([ "$status" -ne 0 ] && echo yes)" yes
has "MNEMOSYNE_DIR inside dotfiles: says why" "$output" "is inside the dotfiles repo"
check "MNEMOSYNE_DIR inside dotfiles: nothing created" "$(test -e "$dotfiles/nested" && echo yes)" ""
run_install MNEMOSYNE_DIR="$dotfiles/../dotfiles/nested/mnemosyne-custom"
check "MNEMOSYNE_DIR inside dotfiles through ..: refused" "$([ "$status" -ne 0 ] && echo yes)" yes
ln -s "$dotfiles" "$tmp/dotfiles-link"
run_install MNEMOSYNE_DIR="$tmp/dotfiles-link/nested/mnemosyne-custom"
check "MNEMOSYNE_DIR inside dotfiles through a link: refused" "$([ "$status" -ne 0 ] && echo yes)" yes
check "MNEMOSYNE_DIR inside dotfiles: nothing installed" "$(installed)" ""
rm "$tmp/dotfiles-link"

# a clone that fails leaves nothing behind, in HOME and beside dotfiles
fresh
run_install MNEMOSYNE_URL="$tmp/missing.git"
check "failed clone, fresh: status" "$status" 0
check "failed clone, fresh: nothing in HOME" "$(ls -A "$home")" ""
check "failed clone, fresh: nothing beside dotfiles" "$(ls -A "$work")" "dotfiles"
check "failed clone, fresh: nothing installed" "$(installed)" ""
fresh
foreign_agents
snapshot "$home/.agents" > "$tmp/agents.snapshot"
run_install MNEMOSYNE_URL="$tmp/missing.git"
check "failed clone, foreign ~/.agents: status" "$status" 0
check "failed clone, foreign ~/.agents: nothing beside dotfiles" "$(ls -A "$work")" "dotfiles"
check "failed clone, foreign ~/.agents: byte-identical" "$(snapshot "$home/.agents")" "$(cat "$tmp/agents.snapshot")"

# Omarchy: ~/.agents is its own directory, its harness links point at its AGENTS.md. The clone's
# own files replace the targets, real files and foreign links stay, and the untracked skill link is excluded
omarchy_setup() {
  mkdir -p "$home/.claude" "$home/.config/opencode" "$home/.codex" "$home/.pi/agent" "$home/.gemini/config"
  ln -s "$home/.agents/AGENTS.md" "$home/.claude/CLAUDE.md"
  ln -s "$home/.agents/AGENTS.md" "$home/.config/opencode/AGENTS.md"
  ln -s "$home/.agents/AGENTS.md" "$home/.codex/AGENTS.md"
  ln -s /somewhere/else/AGENTS.md "$home/.pi/agent/AGENTS.md"
  echo "my own" > "$home/.gemini/config/AGENTS.md"
  ln -s "$sibling/adapters/claude/CLAUDE.md" "$home/.claude/CLAUDE.md.bak"
  ln -s /somewhere/else "$sibling/skills/omarchy-skill"
}

omarchy_checks() {
  check "$1: Claude link is the clone's adapter file" "$(readlink "$home/.claude/CLAUDE.md")" "$sibling/adapters/claude/CLAUDE.md"
  check "$1: opencode link is the clone's adapter file" "$(readlink "$home/.config/opencode/AGENTS.md")" "$sibling/adapters/opencode/AGENTS.md"
  check "$1: codex link is the clone's global file" "$(readlink "$home/.codex/AGENTS.md")" "$sibling/global/AGENTS.md"
  check "$1: foreign link untouched" "$(readlink "$home/.pi/agent/AGENTS.md")" /somewhere/else/AGENTS.md
  check "$1: real file untouched" "$(cat "$home/.gemini/config/AGENTS.md")" "my own"
  check "$1: our .bak link removed" "$(test -e "$home/.claude/CLAUDE.md.bak" -o -L "$home/.claude/CLAUDE.md.bak" && echo yes)" ""
  check "$1: untracked skill link excluded" "$(grep -cxF /skills/omarchy-skill "$sibling/.git/info/exclude")" 1
  check "$1: tracked skill link not excluded" "$(grep -c tracked-link "$sibling/.git/info/exclude")" 0
  check "$1: Omarchy's AGENTS.md untouched" "$(cat "$home/.agents/AGENTS.md")" unrelated
  check "$1: Omarchy's skill link untouched" "$(readlink "$home/.agents/skills/omarchy-skill")" /somewhere/else
}

fresh
foreign_agents
run_install
snapshot "$home/.agents" > "$tmp/agents.snapshot"
omarchy_setup
run_install
check "omarchy install: status" "$status" 0
has "omarchy install: says what it linked" "$output" "linked $home/.claude/CLAUDE.md -> $sibling/adapters/claude/CLAUDE.md"
omarchy_checks "omarchy install"
check "omarchy install: ~/.agents byte-identical" "$(snapshot "$home/.agents")" "$(cat "$tmp/agents.snapshot")"
run_install
check "omarchy install again: idempotent exclude" "$(grep -cxF /skills/omarchy-skill "$sibling/.git/info/exclude")" 1

# the same on bin/up: Omarchy relinked the harnesses since the last run
fresh
foreign_agents
run_install
omarchy_setup
publish omarchy-update
run_update sh
check "omarchy update: status" "$status" 0
omarchy_checks "omarchy update"

# links left in an old clone move to the current one, in every shell that sources update.sh; the same
# path outside a clone, another path inside one and links already current stay
for shell in sh bash dash zsh
do
  command -v "$shell" > /dev/null || continue
  fresh
  run_install
  old=$tmp/oldclone
  mkdir -p "$old/.git" "$old/kb" "$tmp/notclone/global" "$home/.claude" "$home/.config/opencode" "$home/.codex" \
    "$home/.pi/agent" "$home/.gemini/config"
  touch "$old/kb/search-kb.sh"
  ln -s "$old/adapters/claude/CLAUDE.md" "$home/.claude/CLAUDE.md"
  ln -s "$old/global/AGENTS.md" "$home/.codex/AGENTS.md"
  ln -s "$old/global/AGENTS.md" "$home/.config/opencode/AGENTS.md"
  ln -s "$tmp/notclone/global/AGENTS.md" "$home/.config/AGENTS.md"
  ln -s "$sibling/global/AGENTS.md" "$home/.pi/agent/AGENTS.md"
  publish "old-clone-$shell"
  run_update "$shell"
  check "old clone ($shell): status" "$status" 0
  check "old clone ($shell): Claude link relinked" "$(readlink "$home/.claude/CLAUDE.md")" "$sibling/adapters/claude/CLAUDE.md"
  check "old clone ($shell): codex link relinked" "$(readlink "$home/.codex/AGENTS.md")" "$sibling/global/AGENTS.md"
  has "old clone ($shell): says why" "$output" "relinked $home/.codex/AGENTS.md -> $sibling/global/AGENTS.md (it pointed at $old, another mnemosyne clone)"
  check "old clone ($shell): another harness's path untouched" "$(readlink "$home/.config/opencode/AGENTS.md")" "$old/global/AGENTS.md"
  check "old clone ($shell): non-clone link untouched" "$(readlink "$home/.config/AGENTS.md")" "$tmp/notclone/global/AGENTS.md"
  check "old clone ($shell): current link stays" "$(readlink "$home/.pi/agent/AGENTS.md")" "$sibling/global/AGENTS.md"
  lacks "old clone ($shell): current link not rewritten" "$output" "linked $home/.pi/agent/AGENTS.md"
  rm -rf "$old" "$tmp/notclone"
done

# DOTFILES through a symlinked directory, links at the clone's physical path: nothing moves
fresh
run_install
mkdir -p "$home/.codex"
ln -s "$sibling/global/AGENTS.md" "$home/.codex/AGENTS.md"
ln -s "$work" "$tmp/worklink"
for run in first second
do
  run_install DOTFILES="$tmp/worklink/dotfiles"
  check "symlinked dotfiles, $run run: status" "$status" 0
  check "symlinked dotfiles, $run run: link unchanged" "$(readlink "$home/.codex/AGENTS.md")" "$sibling/global/AGENTS.md"
  lacks "symlinked dotfiles, $run run: no old clone message" "$output" "another mnemosyne clone"
done
rm "$tmp/worklink"

# a machine whose alias names an old clone, with a harness link into it
old_owner() {
  fresh
  git clone -q "$upstream" "$sibling"
  git clone -q "$upstream" "$tmp/old/mnemosyne-old"
  mkdir -p "$home/.config/mnemosyne" "$home/.codex"
  echo "$tmp/old/mnemosyne-old" > "$home/.config/mnemosyne/root"
  ln -s "$tmp/old/mnemosyne-old/global/AGENTS.md" "$home/.codex/AGENTS.md"
}

# the old clone owns the install: its links stay
old_owner
output=$(HOME="$home" DOTFILES="$dotfiles" sh -c '. "$DOTFILES/mnemosyne/resolve.sh"; . "$DOTFILES/mnemosyne/omarchy-links.sh"; mnemosyne_omarchy_links "$1"' sh "$sibling" < /dev/null 2>&1)
check "old owner: link untouched" "$(readlink "$home/.codex/AGENTS.md")" "$tmp/old/mnemosyne-old/global/AGENTS.md"
lacks "old owner: no old clone message" "$output" "another mnemosyne clone"
rm -rf "$tmp/old"

# a failed --adopt leaves the links with the old clone
old_owner
run_install FAIL_ADOPT=1
check "failed adopt: fails" "$([ "$status" -ne 0 ] && echo yes)" yes
check "failed adopt: link untouched" "$(readlink "$home/.codex/AGENTS.md")" "$tmp/old/mnemosyne-old/global/AGENTS.md"
rm -rf "$tmp/old"

# a successful --adopt moves them in the same run
old_owner
run_install
check "adopt: status" "$status" 0
check "adopt: --adopt" "$(install_args)" "[--adopt]"
check "adopt: link moved to the new clone" "$(readlink "$home/.codex/AGENTS.md")" "$sibling/global/AGENTS.md"
rm -rf "$tmp/old"

# the resolver, in every shell that sources it: the alias when it names a clone, else the sibling
fresh
foreign_agents
git clone -q "$upstream" "$sibling"
mkdir -p "$tmp/notclone"
for shell in sh bash dash zsh
do
  command -v "$shell" > /dev/null || continue
  resolve() { HOME="$home" DOTFILES="$dotfiles" "$shell" -c '. "$DOTFILES/mnemosyne/resolve.sh"; mnemosyne_resolve'; }
  git clone -q "$upstream" "$tmp/other-$shell"
  rm -f "$home/.config/mnemosyne/root"
  check "resolve ($shell): no alias file" "$(resolve)" "$sibling"
  mkdir -p "$home/.config/mnemosyne"
  echo "$tmp/other-$shell" > "$home/.config/mnemosyne/root"
  check "resolve ($shell): alias names a clone" "$(resolve)" "$tmp/other-$shell"
  echo "$tmp/notclone" > "$home/.config/mnemosyne/root"
  check "resolve ($shell): alias names a plain directory" "$(resolve)" "$sibling"
  echo "$tmp/gone" > "$home/.config/mnemosyne/root"
  check "resolve ($shell): alias names nothing" "$(resolve)" "$sibling"
  echo "relative/mnemosyne-custom" > "$home/.config/mnemosyne/root"
  check "resolve ($shell): alias is relative" "$(resolve)" "$sibling"
  : > "$home/.config/mnemosyne/root"
  check "resolve ($shell): alias is empty" "$(resolve)" "$sibling"
  check "sibling dir ($shell)" "$(HOME="$home" DOTFILES="$dotfiles" "$shell" -c '. "$DOTFILES/mnemosyne/resolve.sh"; mnemosyne_sibling_dir')" "$sibling"
  rm -rf "$tmp/other-$shell"
done

# update.sh follows the alias file to the clone it names and leaves a plain ~/.agents alone
for shell in sh zsh
do
  command -v "$shell" > /dev/null || continue
  fresh
  foreign_agents
  run_install
  snapshot "$home/.agents" > "$tmp/agents.snapshot"
  publish "update-$shell"
  : > "$INSTALL_LOG"
  run_update "$shell"
  check "update ($shell): status" "$status" 0
  check "update ($shell): sibling fast-forwarded" "$(head_of "$sibling")" "$(head_of "$upstream")"
  check "update ($shell): installer ran from the sibling" "$(installed)" "$sibling"
  lacks "update ($shell): no skip message" "$output" "is not a mnemosyne clone"
  check "update ($shell): ~/.agents byte-identical" "$(snapshot "$home/.agents")" "$(cat "$tmp/agents.snapshot")"
done

# update.sh follows an alias to a clone elsewhere
fresh
run_install MNEMOSYNE_DIR="$tmp/elsewhere/mnemosyne-custom"
publish update-alias
: > "$INSTALL_LOG"
run_update sh
check "update alias elsewhere: fast-forwarded" "$(head_of "$tmp/elsewhere/mnemosyne-custom")" "$(head_of "$upstream")"
check "update alias elsewhere: installer ran from it" "$(installed)" "$tmp/elsewhere/mnemosyne-custom"

# update.sh without an alias file falls back to the sibling
fresh
run_install
rm "$home/.config/mnemosyne/root"
publish update-default
: > "$INSTALL_LOG"
run_update sh
check "update default: sibling fast-forwarded" "$(head_of "$sibling")" "$(head_of "$upstream")"
check "update default: installer ran from the sibling" "$(installed)" "$sibling"

# update.sh never touches ~/.agents, even a clone there (an unmigrated machine): nothing to update until install.sh migrates it
fresh
git clone -q "$upstream" "$home/.agents"
snapshot "$home/.agents" > "$tmp/agents.snapshot"
publish update-agents-clone
run_update sh
check "update ~/.agents clone, no sibling: status" "$status" 0
check "update ~/.agents clone, no sibling: nothing installed" "$(installed)" ""
check "update ~/.agents clone, no sibling: byte-identical" "$(snapshot "$home/.agents")" "$(cat "$tmp/agents.snapshot")"

# update.sh with a plain ~/.agents, no alias file and no sibling does nothing
fresh
foreign_agents
run_update sh
check "update plain ~/.agents: status" "$status" 0
check "update plain ~/.agents: nothing installed" "$(installed)" ""

# update.sh with a non-clone at the sibling says so and touches nothing
fresh
mkdir -p "$sibling"
run_update sh
has "update non-clone sibling: says so" "$output" "is not a mnemosyne clone"
check "update non-clone sibling: nothing installed" "$(installed)" ""

# cc (claude/functions.zsh): the pull on launch follows the alias, falls back to the sibling, never ~/.agents.
# A stub tmux on PATH records the launch, a stub claude keeps `claude update` off the network, so no real tmux runs.
if command -v zsh > /dev/null
then
  mkdir -p "$tmp/stubbin"
  printf '#!/bin/sh\nexit 1\n' > "$tmp/stubbin/tmux"
  printf '#!/bin/sh\nexit 0\n' > "$tmp/stubbin/claude"
  chmod +x "$tmp/stubbin/tmux" "$tmp/stubbin/claude"
  run_cc() {
    output=$(PATH="$tmp/stubbin:$PATH" HOME="$home" DOTFILES="$dotfiles" zsh -c '. "$DOTFILES/claude/functions.zsh"; cc hello' < /dev/null 2>&1)
    status=$?
  }

  fresh
  git clone -q "$upstream" "$home/.agents"
  git clone -q "$upstream" "$sibling"
  git clone -q "$upstream" "$tmp/elsewhere-clone"
  mkdir -p "$home/.config/mnemosyne"
  echo "$tmp/elsewhere-clone" > "$home/.config/mnemosyne/root"
  publish cc-alias
  run_cc
  check "cc alias: followed the alias" "$(head_of "$tmp/elsewhere-clone")" "$(head_of "$upstream")"
  check "cc alias: sibling untouched" "$(head_of "$sibling")" "$(git -C "$sibling" rev-parse origin/main)"
  check "cc alias: ~/.agents untouched" "$(git -C "$home/.agents" rev-parse HEAD)" "$(git -C "$home/.agents" rev-parse origin/main)"

  rm "$home/.config/mnemosyne/root"
  publish cc-sibling
  run_cc
  check "cc no alias: fell back to the sibling" "$(head_of "$sibling")" "$(head_of "$upstream")"
  check "cc no alias: ~/.agents not pulled" "$(test "$(head_of "$home/.agents")" = "$(head_of "$upstream")" && echo pulled)" ""

  rm -rf "$sibling"
  publish cc-no-sibling
  run_cc
  check "cc no alias, no sibling: ~/.agents not pulled" "$(test "$(head_of "$home/.agents")" = "$(head_of "$upstream")" && echo pulled)" ""
fi

mnemosyne_is_clone_test() {
  [ -e "$1/.git" ] && [ -f "$1/kb/search-kb.sh" ] && echo yes
}

# resolve order, in every shell that sources it: a valid alias file, then the sibling, then the default
fresh
mkdir -p "$home/.config/mnemosyne"
git clone -q "$upstream" "$tmp/alias-clone"
for shell in sh bash dash zsh
do
  command -v "$shell" > /dev/null || continue
  resolve() { HOME="$home" DOTFILES="$dotfiles" "$shell" -c '. "$DOTFILES/mnemosyne/resolve.sh"; mnemosyne_resolve'; }
  rm -rf "$work/mnemosyne"
  rm -f "$home/.config/mnemosyne/root"
  check "order ($shell): nothing there, the default" "$(resolve)" "$work/mnemosyne"
  git clone -q "$upstream" "$work/mnemosyne"
  check "order ($shell): the sibling" "$(resolve)" "$work/mnemosyne"
  echo "$tmp/alias-clone" > "$home/.config/mnemosyne/root"
  check "order ($shell): alias beats the sibling" "$(resolve)" "$tmp/alias-clone"
  echo "$tmp/gone" > "$home/.config/mnemosyne/root"
  check "order ($shell): a bad alias falls back to the sibling" "$(resolve)" "$work/mnemosyne"
  rm -rf "$work/mnemosyne"
done
rm -rf "$tmp/alias-clone"

# the owner lookup in omarchy-links reads the alias file: a link into a clone moves when the alias names the current clone
fresh
git clone -q "$upstream" "$sibling"
git clone -q "$upstream" "$tmp/old/mnemosyne-old"
mkdir -p "$home/.config/mnemosyne" "$home/.codex"
echo "$sibling" > "$home/.config/mnemosyne/root"
ln -s "$tmp/old/mnemosyne-old/global/AGENTS.md" "$home/.codex/AGENTS.md"
output=$(HOME="$home" DOTFILES="$dotfiles" sh -c '. "$DOTFILES/mnemosyne/resolve.sh"; . "$DOTFILES/mnemosyne/omarchy-links.sh"; mnemosyne_omarchy_links "$1"' sh "$sibling" < /dev/null 2>&1)
check "owner (alias names the current clone): link moved to the owning clone" "$(readlink "$home/.codex/AGENTS.md")" "$sibling/global/AGENTS.md"
rm -rf "$tmp/old"
fresh
git clone -q "$upstream" "$sibling"
git clone -q "$upstream" "$tmp/old/mnemosyne-old"
mkdir -p "$home/.config/mnemosyne" "$home/.codex"
echo "$tmp/old/mnemosyne-old" > "$home/.config/mnemosyne/root"
ln -s "$tmp/old/mnemosyne-old/global/AGENTS.md" "$home/.codex/AGENTS.md"
HOME="$home" DOTFILES="$dotfiles" sh -c '. "$DOTFILES/mnemosyne/resolve.sh"; . "$DOTFILES/mnemosyne/omarchy-links.sh"; mnemosyne_omarchy_links "$1"' sh "$sibling" < /dev/null > /dev/null 2>&1
check "owner (other clone): link stays" "$(readlink "$home/.codex/AGENTS.md")" "$tmp/old/mnemosyne-old/global/AGENTS.md"
rm -rf "$tmp/old"

# ---- cc after a pull that moved HEAD: the clone's installer runs (log captured), not when nothing
# was pulled. A stub tmux keeps cc from launching anything.
if command -v zsh > /dev/null
then
  run_cc_log() {
    rm -f "$tmp/cctmp/mnemosyne-cc-install.log"
    mkdir -p "$tmp/cctmp"
    output=$(PATH="$tmp/stubbin:$PATH" TMPDIR="$tmp/cctmp" HOME="$home" DOTFILES="$dotfiles" zsh -c '. "$DOTFILES/claude/functions.zsh"; cc hello' < /dev/null 2>&1)
    status=$?
  }
  cc_machine() {
    fresh
    git clone -q "$upstream" "$sibling"
    : > "$INSTALL_LOG"
  }

  cc_machine
  publish cc-install
  run_cc_log
  check "cc pull: pulled" "$(head_of "$sibling")" "$(head_of "$upstream")"
  check "cc pull: installer ran once, from the clone" "$(installed)" "$sibling"
  has "cc pull: success line" "$output" "$sibling installed"

  run_cc_log
  check "cc up to date: installer not run again" "$(installed)" "$sibling"
  lacks "cc up to date: no install line" "$output" "installed"

  cc_machine
  cp "$seed/install.sh" "$tmp/seed-install.sh"
  printf '#!/usr/bin/env bash\necho boom\nexit 1\n' > "$seed/install.sh"
  publish failing-install
  run_cc_log
  check "cc failing install: pulled" "$(head_of "$sibling")" "$(head_of "$upstream")"
  has "cc failing install: warning names the log" "$output" "$tmp/cctmp/mnemosyne-cc-install.log"
  has "cc failing install: log holds the output" "$(cat "$tmp/cctmp/mnemosyne-cc-install.log")" boom
  check "cc failing install: cc went on to the launch" "$status" 1
  cp "$tmp/seed-install.sh" "$seed/install.sh"
  publish restore-install
fi

# ---- system/places.zsh: MNEMOSYNE_HOME exported to the one clone, ~mn, KB, no helper left behind
if command -v zsh > /dev/null
then
  run_places() {
    output=$(env -u MNEMOSYNE_HOME -u KB -u KB_PRIVATE "$@" HOME="$home" DOTFILES="$dotfiles" PROJECTS="$tmp/projects" \
      zsh -f -c 'source "$DOTFILES/system/places.zsh"; dirs=(~mn); print -r -- "$MNEMOSYNE_HOME|$KB|${dirs[1]}|$(print -l ${(k)functions} | grep -c "^mnemosyne_")"' < /dev/null 2>&1)
  }
  fresh
  mkdir -p "$dotfiles/system" "$tmp/projects" "$tmp/chosen/kb"
  cp "$module/../system/places.zsh" "$dotfiles/system/places.zsh"
  git clone -q "$upstream" "$sibling"

  run_places
  check "places: exported to the resolved clone, ~mn, KB, no helper left" "$output" "$sibling|$sibling/kb|$sibling|0"

  git clone -q "$upstream" "$tmp/aliased"
  mkdir -p "$home/.config/mnemosyne"
  echo "$tmp/aliased" > "$home/.config/mnemosyne/root"
  run_places
  check "places: the alias file names the clone" "$output" "$tmp/aliased|$tmp/aliased/kb|$tmp/aliased|0"

  run_places MNEMOSYNE_HOME="$tmp/chosen"
  check "places: MNEMOSYNE_HOME already set wins" "$output" "$tmp/chosen|$tmp/chosen/kb|$tmp/chosen|0"
else
  echo "note: zsh not installed, system/places.zsh cases skipped"
fi

echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
