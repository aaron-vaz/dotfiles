#!/bin/sh

# Runs arch/install.sh and gh/install.sh against a stub pacman, sudo and
# omarchy-update, in a temporary HOME. Run it from anywhere: sh arch/test-pacman-install.sh
# The stub pacman is steered with STUB_* variables and logs each call to $STUB_LOG.

set -u

DOTFILES=$(cd "$(dirname "$0")/.." && pwd)
export DOTFILES

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/tools" "$tmp/home"

# only the tools the scripts need, so a pacman or omarchy-update of the
# machine running the test is never found
for tool in bash sh grep cat mktemp tee rm dirname
do
  ln -s "$(command -v "$tool")" "$tmp/tools/$tool"
done

cat > "$tmp/bin/pacman" << 'EOF'
#!/bin/sh
case "$*" in
  *--print-format*)
    echo "pacman $*" >> "$STUB_LOG"
    cat > /dev/null
    printf '%s\n' $STUB_TARGETS
    exit "${STUB_PREVIEW_STATUS:-0}"
    ;;
  "-Qq "*)
    for name in $STUB_INSTALLED
    do
      [ "$name" = "$2" ] && { echo "$name"; exit 0; }
    done
    exit 1
    ;;
esac
echo "pacman $*" >> "$STUB_LOG"
cat >> "$STUB_LOG"
[ -z "${STUB_PACMAN_OUTPUT:-}" ] || echo "$STUB_PACMAN_OUTPUT"
exit "${STUB_PACMAN_STATUS:-0}"
EOF
printf '#!/bin/sh\nexec "$@"\n' > "$tmp/bin/sudo"
printf '#!/bin/sh\necho "omarchy-update" >> "$STUB_LOG"\n' > "$tmp/omarchy-update"
chmod +x "$tmp/bin/pacman" "$tmp/bin/sudo" "$tmp/omarchy-update"

passed=0
failed=0

# run <name> <script> [omarchy]: runs the module with bash -e, as ./install does
run() {
  : > "$STUB_LOG"
  rm -f "$tmp/bin/omarchy-update"
  [ "${3:-}" = omarchy ] && cp "$tmp/omarchy-update" "$tmp/bin/omarchy-update"
  output=$(HOME=$tmp/home PATH=$tmp/bin:$tmp/tools bash -e "$DOTFILES/$2" 2>&1)
  status=$?
  log=$(cat "$STUB_LOG")
}

check() {
  if [ "$2" = "$3" ]
  then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    echo "FAIL $1: expected [$3], got [$2]"
    echo "--- output"; echo "$output"; echo "--- log"; echo "$log"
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

STUB_LOG=$tmp/log
export STUB_LOG
export STUB_TARGETS="" STUB_INSTALLED="" STUB_PREVIEW_STATUS=0 STUB_PACMAN_STATUS=0 STUB_PACMAN_OUTPUT=""

notice="Omarchy: packages need upgrading first. Run 'omarchy update', then rerun this installer."

# arch without Omarchy: one plain install, no preview
run "arch plain" arch/install.sh
check "arch plain: status" "$status" 0
has "arch plain: install" "$log" "pacman -S --needed --noconfirm -"
lacks "arch plain: no preview" "$log" "--print-format"
lacks "arch plain: no comments" "$log" "#"

# gh without Omarchy
run "gh plain" gh/install.sh
check "gh plain: status" "$status" 0
has "gh plain: installs github-cli" "$log" "github-cli"
lacks "gh plain: no preview" "$log" "--print-format"

# Omarchy, install-only targets: previews, then installs
STUB_TARGETS="git zsh"
run "arch omarchy install-only" arch/install.sh omarchy
check "arch omarchy install-only: status" "$status" 0
has "arch omarchy install-only: preview" "$log" "--print-format %n -"
has "arch omarchy install-only: install" "$log" "pacman -S --needed --noconfirm -"
lacks "arch omarchy install-only: no notice" "$output" "$notice"
lacks "arch omarchy install-only: no updater" "$log" "omarchy-update"

# Omarchy, an installed target: stops before the install
STUB_TARGETS="git zsh"
STUB_INSTALLED="zsh"
run "arch omarchy upgrade" arch/install.sh omarchy
check "arch omarchy upgrade: status" "$status" 1
has "arch omarchy upgrade: notice" "$output" "$notice"
has "arch omarchy upgrade: names the package" "$output" "upgraded: zsh"
lacks "arch omarchy upgrade: no install" "$log" "pacman -S --needed --noconfirm -
"
lacks "arch omarchy upgrade: no updater" "$log" "omarchy-update"
lacks "arch omarchy upgrade: no bypass" "$output$log" "OMARCHY_ALLOW_DIRECT_PACMAN=1"

# the same through gh
STUB_TARGETS="github-cli"
STUB_INSTALLED="github-cli"
run "gh omarchy upgrade" gh/install.sh omarchy
check "gh omarchy upgrade: status" "$status" 1
has "gh omarchy upgrade: notice" "$output" "$notice"

# Omarchy, the preview fails: pacman's own run reports it
STUB_TARGETS=""
STUB_INSTALLED=""
STUB_PREVIEW_STATUS=1
run "arch omarchy preview fails" arch/install.sh omarchy
check "arch omarchy preview fails: status" "$status" 0
has "arch omarchy preview fails: install runs" "$log" "pacman -S --needed --noconfirm -"
STUB_PREVIEW_STATUS=0

# Omarchy, the hook still aborts the install
STUB_TARGETS="git"
STUB_PACMAN_STATUS=1
STUB_PACMAN_OUTPUT="This looks like a direct pacman system upgrade. rerun pacman with: sudo env OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman -Syu"
run "arch omarchy hook" arch/install.sh omarchy
check "arch omarchy hook: status" "$status" 1
has "arch omarchy hook: pacman output kept" "$output" "This looks like a direct pacman system upgrade"
has "arch omarchy hook: notice" "$output" "$notice"

# Omarchy, any other pacman failure keeps its status and gets no notice
STUB_PACMAN_STATUS=1
STUB_PACMAN_OUTPUT="error: target not found: nope"
run "arch omarchy other failure" arch/install.sh omarchy
check "arch omarchy other failure: status" "$status" 1
has "arch omarchy other failure: pacman output kept" "$output" "target not found"
lacks "arch omarchy other failure: no notice" "$output" "$notice"

# rustup stays out when rust is installed, with and without Omarchy
STUB_PACMAN_STATUS=0
STUB_PACMAN_OUTPUT=""
STUB_TARGETS="git"
STUB_INSTALLED="rust"
run "arch rust" arch/install.sh omarchy
check "arch rust: status" "$status" 0
has "arch rust: message" "$output" "rust is installed, leaving out rustup"
lacks "arch rust: rustup not installed" "$log" "rustup"

echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
