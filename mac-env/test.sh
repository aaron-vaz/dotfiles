#!/usr/bin/env bash
#
# Tests for mac-env/dispatch.sh (the Mac-side dispatcher) against a fake HOME and stub xcodebuild, xcrun,
# plutil and lsof shims that record their argv to a file. Nothing real is touched.
# Run: bash mac-env/test.sh
#
# Layout: shared helpers and shims first, then one section per verb group, then the client sections (bin/mac-env
# against a scripted stub ssh, and end to end through a stub ssh that execs the real dispatch.sh under the fake HOME).
# New sections go above the marker near the end, before the summary.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
dispatch=$here/dispatch.sh

tmp=$(mktemp -d)
bgpids=''
cleanup() {
  local p
  for p in $bgpids; do kill -KILL -- "-$p" 2>/dev/null || kill "$p" 2>/dev/null || true; done
  rm -rf "$tmp"
}
trap cleanup EXIT

fails=0
passes=0
check() {
  local name=$1
  shift
  if "$@"; then
    echo "ok   $name"
    passes=$((passes + 1))
  else
    echo "FAIL $name"
    fails=$((fails + 1))
  fi
}
contains() { case $1 in *"$2"*) return 0 ;; esac; return 1; }
lacks() { case $1 in *"$2"*) return 1 ;; esac; return 0; }
equals() { [ "$1" = "$2" ]; }
dead() { ! kill -0 "$1" 2>/dev/null; }

# ---- fake HOME, shims, records ----

mkdir -p "$tmp/bin" "$tmp/home" "$tmp/sim"
# The stub xcodebuild records the git variables it sees; the host's own value must not leak into the default cases.
unset GIT_SSH_COMMAND GIT_TERMINAL_PROMPT
export HOME=$tmp/home
export PATH=$tmp/bin:$PATH
export REC=$tmp/rec.log SIM_DIR=$tmp/sim LSOF_BUSY=$tmp/lsof.busy XB_PID_FILE=$tmp/xb.pid XB_CHILD_FILE=$tmp/xb.child XB_GATE=$tmp/xb.gate
root=$HOME/.mac-env
other_udid=BBBBBBBB-0000-0000-0000-000000000001

# xcodebuild: records its argv and cwd and creates the result bundle. XB_MODE: pass (default), fail, slow (spawns a
# grandchild sleep, its pid in XB_CHILD_FILE, like xcodebuild's helper processes), stubborn (like slow, but the helper
# ignores TERM), gate and gatefail (like slow, but
# logging progress and ending, with PASS or exit 65, once the file XB_GATE exists).
cat >"$tmp/bin/xcodebuild" <<'EOF'
#!/bin/sh
echo "xcodebuild $*" >>"$REC"
echo "xcodebuild-cwd $PWD" >>"$REC"
echo "GIT_TERMINAL_PROMPT=${GIT_TERMINAL_PROMPT-unset} GIT_SSH_COMMAND=${GIT_SSH_COMMAND-unset}" >>"$REC.env"
echo "GIT_CONFIG_GLOBAL=${GIT_CONFIG_GLOBAL-unset} GIT_SSH=${GIT_SSH-unset}" >>"$REC.env2"
prev=''
for a in "$@"; do
  if [ "$prev" = -resultBundlePath ]; then
    mkdir -p "$a"
    echo bundle >"$a/Info.plist"
  fi
  prev=$a
done
case ${XB_MODE:-pass} in
  pass)
    echo "Build settings from command line"
    echo "** TEST SUCCEEDED **"
    exit 0
    ;;
  fail)
    i=1
    while [ "$i" -le 100 ]; do
      printf 'noise-line-%04d\n' "$i"
      i=$((i + 1))
    done
    echo "Foo.swift:10:5: error: cannot find 'x' in scope"
    echo "Test Case '-[MyAppTests.FooTests testBar]' failed (0.003 seconds)."
    echo "✘ Test testBaz() failed after 0.1 seconds"
    i=1
    while [ "$i" -le 60 ]; do
      printf 'tail-line-%04d\n' "$i"
      i=$((i + 1))
    done
    exit 65
    ;;
  slow)
    sleep 30 &
    echo $! >"$XB_CHILD_FILE"
    echo $$ >"$XB_PID_FILE"
    wait
    ;;
  stubborn)
    sh -c "trap '' TERM; exec sleep 30" &
    echo $! >"$XB_CHILD_FILE"
    echo $$ >"$XB_PID_FILE"
    wait
    ;;
  gate | gatefail)
    sleep 30 &
    echo $! >"$XB_CHILD_FILE"
    echo $$ >"$XB_PID_FILE"
    echo "compiling line 1"
    n=0
    while [ ! -e "$XB_GATE" ] && [ "$n" -lt 600 ]; do
      n=$((n + 1))
      [ $((n % 5)) -ne 0 ] || echo "progress $n"
      sleep 0.1
    done
    kill "$(cat "$XB_CHILD_FILE")" 2>/dev/null
    if [ "$XB_MODE" = gatefail ]; then
      echo "Foo.swift:1:1: error: boom"
      exit 65
    fi
    echo "** TEST SUCCEEDED **"
    exit 0
    ;;
esac
EOF

# xcrun: only simctl. The devices live in $SIM_DIR/devices as name|udid|state, created udids are counted in $SIM_DIR/n.
cat >"$tmp/bin/xcrun" <<'EOF'
#!/bin/sh
echo "xcrun $*" >>"$REC"
[ "$1" = simctl ] || exit 1
shift
D=$SIM_DIR/devices
setstate() {
  awk -F'|' -v u="$1" -v s="$2" 'BEGIN{OFS="|"} $2==u{$3=s} {print}' "$D" >"$D.new" && mv "$D.new" "$D"
}
case $1 in
  list)
    case $2 in
      runtimes)
        echo "== Runtimes =="
        echo "iOS 17.5 (17.5 - 21F79) - com.apple.CoreSimulator.SimRuntime.iOS-17-5"
        echo "iOS 18.0 (18.0 - 22A3351) - com.apple.CoreSimulator.SimRuntime.iOS-18-0"
        echo "iOS 19.0 (19.0 - 23A) - com.apple.CoreSimulator.SimRuntime.iOS-19-0 (unavailable, runtime profile not found)"
        echo "tvOS 18.0 (18.0 - 22J) - com.apple.CoreSimulator.SimRuntime.tvOS-18-0"
        ;;
      devicetypes)
        echo "== Device Types =="
        # $SIM_DIR/devicetypes, when present, replaces the list. The default is the real Xcode order: newest first.
        if [ -f "$SIM_DIR/devicetypes" ]; then
          cat "$SIM_DIR/devicetypes"
          exit 0
        fi
        echo "iPad Pro (com.apple.CoreSimulator.SimDeviceType.iPad-Pro)"
        echo "iPhone 18 Pro (com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro)"
        echo "iPhone 18 Pro Max (com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max)"
        echo "iPhone Duo (com.apple.CoreSimulator.SimDeviceType.iPhone-Duo)"
        echo "iPhone 17 Pro (com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro)"
        echo "iPhone 17 Pro Max (com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max)"
        echo "iPhone 17e (com.apple.CoreSimulator.SimDeviceType.iPhone-17e)"
        echo "iPhone Air (com.apple.CoreSimulator.SimDeviceType.iPhone-Air)"
        echo "iPhone 17 (com.apple.CoreSimulator.SimDeviceType.iPhone-17)"
        echo "iPhone 16 Pro (com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro)"
        echo "iPhone 16 Pro Max (com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro-Max)"
        echo "iPhone 16e (com.apple.CoreSimulator.SimDeviceType.iPhone-16e)"
        echo "iPhone 16 (com.apple.CoreSimulator.SimDeviceType.iPhone-16)"
        echo "iPhone 16 Plus (com.apple.CoreSimulator.SimDeviceType.iPhone-16-Plus)"
        echo "iPhone 15 Pro (com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro)"
        echo "iPhone 15 Pro Max (com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro-Max)"
        echo "iPhone 15 (com.apple.CoreSimulator.SimDeviceType.iPhone-15)"
        echo "iPhone 15 Plus (com.apple.CoreSimulator.SimDeviceType.iPhone-15-Plus)"
        echo "iPhone 14 Pro (com.apple.CoreSimulator.SimDeviceType.iPhone-14-Pro)"
        echo "iPhone 14 Pro Max (com.apple.CoreSimulator.SimDeviceType.iPhone-14-Pro-Max)"
        echo "iPhone 14 (com.apple.CoreSimulator.SimDeviceType.iPhone-14)"
        echo "iPhone 14 Plus (com.apple.CoreSimulator.SimDeviceType.iPhone-14-Plus)"
        echo "iPhone SE (3rd generation) (com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation)"
        echo "iPhone 13 Pro (com.apple.CoreSimulator.SimDeviceType.iPhone-13-Pro)"
        echo "iPhone 13 Pro Max (com.apple.CoreSimulator.SimDeviceType.iPhone-13-Pro-Max)"
        echo "iPhone 13 (com.apple.CoreSimulator.SimDeviceType.iPhone-13)"
        echo "iPhone 13 mini (com.apple.CoreSimulator.SimDeviceType.iPhone-13-mini)"
        echo "iPhone 12 Pro (com.apple.CoreSimulator.SimDeviceType.iPhone-12-Pro)"
        echo "iPhone 12 Pro Max (com.apple.CoreSimulator.SimDeviceType.iPhone-12-Pro-Max)"
        echo "iPhone 12 (com.apple.CoreSimulator.SimDeviceType.iPhone-12)"
        echo "iPhone 12 mini (com.apple.CoreSimulator.SimDeviceType.iPhone-12-mini)"
        echo "iPhone SE (2nd generation) (com.apple.CoreSimulator.SimDeviceType.iPhone-SE-2nd-generation)"
        echo "iPhone 11 Pro (com.apple.CoreSimulator.SimDeviceType.iPhone-11-Pro)"
        echo "iPhone 11 Pro Max (com.apple.CoreSimulator.SimDeviceType.iPhone-11-Pro-Max)"
        echo "iPhone 11 (com.apple.CoreSimulator.SimDeviceType.iPhone-11)"
        echo "iPhone Xʀ (com.apple.CoreSimulator.SimDeviceType.iPhone-Xʀ)"
        echo "iPhone Xs (com.apple.CoreSimulator.SimDeviceType.iPhone-Xs)"
        echo "iPhone Xs Max (com.apple.CoreSimulator.SimDeviceType.iPhone-Xs-Max)"
        echo "iPhone X (com.apple.CoreSimulator.SimDeviceType.iPhone-X)"
        echo "iPhone 8 (com.apple.CoreSimulator.SimDeviceType.iPhone-8)"
        echo "iPhone 8 Plus (com.apple.CoreSimulator.SimDeviceType.iPhone-8-Plus)"
        echo "iPhone 7 (com.apple.CoreSimulator.SimDeviceType.iPhone-7)"
        echo "iPhone 7 Plus (com.apple.CoreSimulator.SimDeviceType.iPhone-7-Plus)"
        echo "iPhone SE (1st generation) (com.apple.CoreSimulator.SimDeviceType.iPhone-SE-1st-generation)"
        echo "iPhone 6s (com.apple.CoreSimulator.SimDeviceType.iPhone-6s)"
        echo "iPhone 6s Plus (com.apple.CoreSimulator.SimDeviceType.iPhone-6s-Plus)"
        ;;
      devices)
        echo "== Devices =="
        echo "-- iOS 18.0 --"
        awk -F'|' '{printf "    %s (%s) (%s)\n", $1, $2, $3}' "$D"
        ;;
    esac
    ;;
  create)
    # create.fail lists the device types this runtime refuses, one per line.
    if grep -qxF -- "$3" "$SIM_DIR/create.fail" 2>/dev/null; then
      echo "Invalid device type: $3" >&2
      exit 1
    fi
    if [ -n "${CREATE_BAD:-}" ]; then
      echo "not a udid"
      exit 0
    fi
    n=$(cat "$SIM_DIR/n" 2>/dev/null || echo 0)
    n=$((n + 1))
    echo "$n" >"$SIM_DIR/n"
    u=$(printf 'C0FFEE00-0000-0000-0000-%012d' "$n")
    echo "$2|$u|Shutdown" >>"$D"
    echo "$u"
    ;;
  boot)
    if grep -q "|$2|Booted" "$D"; then
      echo "Unable to boot device in current state: Booted" >&2
      exit 149
    fi
    setstate "$2" Booted
    ;;
  shutdown) setstate "$2" Shutdown ;;
  erase) ;;
  delete)
    grep -v "|$2|" "$D" >"$D.new" || true
    mv "$D.new" "$D"
    ;;
  io)
    mkdir -p "$(dirname "$4")"
    echo png >"$4"
    ;;
  bootstatus)
    if [ "${BS_MODE:-}" = slow ]; then
      sleep 30 &
      echo $! >"$XB_CHILD_FILE"
      echo $$ >"$XB_PID_FILE"
      wait
    fi
    ;;
  install) ;;
  launch) echo "com.example.MyApp: 4242" ;;
esac
exit 0
EOF

cat >"$tmp/bin/plutil" <<'EOF'
#!/bin/sh
echo "plutil $*" >>"$REC"
echo com.example.MyApp
EOF

# lsof: reports a listener only while $LSOF_BUSY exists (exit 1 for no match, like the real one).
cat >"$tmp/bin/lsof" <<'EOF'
#!/bin/sh
echo "lsof $*" >>"$REC"
if [ -f "$LSOF_BUSY" ]; then
  echo "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME"
  exit 0
fi
exit 1
EOF
chmod +x "$tmp/bin/"*

reset_mac() {
  rm -rf "$root" "$SIM_DIR" "$LSOF_BUSY" "$XB_PID_FILE" "$XB_CHILD_FILE" "$XB_GATE"
  mkdir -p "$SIM_DIR"
  echo "other-sim|$other_udid|Booted" >"$SIM_DIR/devices"
  : >"$REC"
  : >"$REC.env"
  XB_MODE=pass
  export XB_MODE
}

rec_count() { grep -cF -- "$1" "$REC" || true; }
rec_line() { grep -F -- "$1" "$REC" | head -n 1 || true; }

# mkwork ID [config line...]: a workdir with a workspace and a project; default config is the workspace plus scheme.
mkwork() {
  local id=$1 w
  shift
  w=$root/work/$id
  mkdir -p "$w/MyApp.xcworkspace" "$w/MyApp.xcodeproj"
  if [ $# -eq 0 ]; then
    printf 'workspace=MyApp.xcworkspace\nscheme=MyApp\n' >"$w/.mac-env"
  else
    printf '%s\n' "$@" >"$w/.mac-env"
  fi
}

# Both entry paths. run_d: argv. ssh_d: SSH_ORIGINAL_COMMAND like the client sends it (path word, single spaces).
# Both set out (stdout), err (stderr) and rc.
run_d() {
  set +e
  out=$(bash "$dispatch" "$@" 2>"$tmp/err" </dev/null)
  rc=$?
  set -e
  err=$(cat "$tmp/err")
}
ssh_d() {
  local cmd=.mac-env/dispatch.sh a
  for a in "$@"; do cmd="$cmd $a"; done
  set +e
  out=$(SSH_ORIGINAL_COMMAND=$cmd bash "$dispatch" 2>"$tmp/err" </dev/null)
  rc=$?
  set -e
  err=$(cat "$tmp/err")
}
# run_to_file FILE args...: stdout goes to FILE (binary-safe), sets rc and err.
run_to_file() {
  local file=$1
  shift
  set +e
  bash "$dispatch" "$@" >"$file" 2>"$tmp/err" </dev/null
  rc=$?
  set -e
  err=$(cat "$tmp/err")
}

wait_for() {
  local i=0
  while [ ! -e "$1" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -e "$1" ]
}

udid_of() { cat "$root/state/$1.udid"; }
last_line() { printf '%s\n' "$1" | tail -n 1; }
stamp_of() { printf '%s\n' "$1" | sed -n 's/^STAMP: //p'; }
snapshot() { (cd "$root" && find . | sort && find . -type f -exec cksum {} + | sort); }
size_of() { wc -c <"$1" | tr -d ' '; }

# ---- argument and id validation ----

reset_mac
export PWN=$tmp/pwned
inj=('a;b' 'a;touch '"$PWN" 'a`touch '"$PWN"'`' 'a$(touch '"$PWN"')' 'a b' '../x' 'a/../b' '-x' '--' 'a|b' 'a&b' 'a>b' "a'b" 'a"b' 'a*b' 'a\b' 'a$b' 'a#b')
templates=(
  'build @V@' 'test @V@' 'test @V@ --only x' 'sim @V@ boot' 'run @V@' 'run @V@ -- x' 'screenshot @V@'
  'status @V@' 'clean @V@' 'fetch @V@ log 20250101T000000Z-1' 'sync @V@ myrepo'
  'sync myid @V@' 'test myid --only @V@' 'sim myid @V@' 'run myid -- @V@' 'screenshot myid --name @V@'
  'port-free @V@' 'fetch myid log @V@' 'fetch myid shot @V@' 'fetch myid @V@ x'
)
matrix_bad=''
matrix_runs=0
for t in "${templates[@]}"; do
  for v in "${inj[@]}"; do
    # A launch argument may start with a dash (-AppleLanguages), so these two are valid there.
    if [ "$t" = 'run myid -- @V@' ] && { [ "$v" = -x ] || [ "$v" = -- ]; }; then continue; fi
    words=()
    for w in $t; do
      [ "$w" != @V@ ] || w=$v
      words+=("$w")
    done
    run_d "${words[@]}"
    matrix_runs=$((matrix_runs + 1))
    if [ "$rc" -ne 2 ] || [ -s "$REC" ]; then matrix_bad="$matrix_bad [argv rc=$rc: $t / $v]"; fi
    # A space splits the command string into two launch arguments, both valid.
    if [ "$t" = 'run myid -- @V@' ] && [ "$v" = 'a b' ]; then continue; fi
    ssh_d "${words[@]}"
    matrix_runs=$((matrix_runs + 1))
    if [ "$rc" -ne 2 ] || [ -s "$REC" ]; then matrix_bad="$matrix_bad [ssh rc=$rc: $t / $v]"; fi
  done
done
check "injection matrix: $matrix_runs refusals (argv and SSH_ORIGINAL_COMMAND), no tool called" equals "$matrix_bad" ""
check "injection never executed a command" test ! -e "$PWN"
check "refused values created nothing under ~/.mac-env" test ! -e "$root"

long_id=$(printf 'a%.0s' $(seq 1 61))
ok_id=$(printf 'a%.0s' $(seq 1 60))
run_d status Upper
check "an uppercase id is refused" equals "$rc" 2
run_d status a_b
check "an underscore in an id is refused" equals "$rc" 2
run_d status "$long_id"
check "61-char id is refused" equals "$rc" 2
run_d status "$ok_id"
check "60-char id is accepted" equals "$rc" 0
run_d status 'my-app-main'
check "a valid id is accepted" equals "$rc" 0

for args in 'build' 'build a b' 'test' 'test myid --only' 'test myid x' 'test myid --only a --only' 'sim myid' 'sim myid explode' \
  'sim myid boot extra' 'run myid x' 'screenshot myid --name' 'screenshot myid x y' 'status' 'status a b' 'clean' \
  'port-free' 'port-free 1 2' 'fetch myid' 'fetch myid log' 'fetch myid log 20250101T000000Z-1 x' 'sync myid' 'sync myid r x' '--only' '--name' \
  'build myid --only x'; do
  # shellcheck disable=SC2086
  run_d $args
  check "bad arity or flags refused: $args" equals "$rc" 2
done

run_d frobnicate
check "unknown verb exits 2" equals "$rc" 2
check "unknown verb prints usage to stderr" contains "$err" "usage: dispatch.sh VERB"
check "unknown verb prints nothing to stdout" equals "$out" ""
run_d
check "no verb exits 2" equals "$rc" 2
ssh_d frobnicate
check "unknown verb via SSH_ORIGINAL_COMMAND exits 2" equals "$rc" 2
set +e
out=$(SSH_ORIGINAL_COMMAND='/bin/sh -c id' bash "$dispatch" 2>/dev/null </dev/null)
rc=$?
set -e
check "an unrelated first word is a verb, not a path to drop" equals "$rc" 2

# ---- SSH_ORIGINAL_COMMAND handling ----

reset_mac
for first in '.mac-env/dispatch.sh' '~/.mac-env/dispatch.sh' '$HOME/.mac-env/dispatch.sh' "$HOME/.mac-env/dispatch.sh" ''; do
  set +e
  out=$(SSH_ORIGINAL_COMMAND="$first status my-app" bash "$dispatch" 2>"$tmp/err" </dev/null)
  rc=$?
  set -e
  check "SSH_ORIGINAL_COMMAND '$first status my-app' runs status" equals "$rc/$(printf '%s' "$out" | head -n 1)" "0/WORKDIR: no"
done
set +e
out=$(SSH_ORIGINAL_COMMAND=$'status my-app\nclean my-app' bash "$dispatch" 2>/dev/null </dev/null)
rc=$?
set -e
check "a newline in SSH_ORIGINAL_COMMAND is refused" equals "$rc" 2
set +e
out=$(SSH_ORIGINAL_COMMAND='' bash "$dispatch" status my-app 2>/dev/null </dev/null)
rc=$?
set -e
check "an empty SSH_ORIGINAL_COMMAND falls back to argv" equals "$rc" 0
set +e
out=$(SSH_ORIGINAL_COMMAND='   ' bash "$dispatch" 2>/dev/null </dev/null)
rc=$?
set -e
check "a blank SSH_ORIGINAL_COMMAND has no verb" equals "$rc" 2
set +e
out=$(SSH_ORIGINAL_COMMAND='.mac-env/dispatch.sh' bash "$dispatch" 2>/dev/null </dev/null)
rc=$?
set -e
check "only the path word has no verb" equals "$rc" 2
set +e
out=$(SSH_ORIGINAL_COMMAND='.mac-env/dispatch.sh status my-app' bash "$dispatch" clean other 2>/dev/null </dev/null)
rc=$?
set -e
check "SSH_ORIGINAL_COMMAND wins over argv (a forced command ignores the client argv)" equals "$out" "$(printf 'WORKDIR: no\nSIM: none\nLOCK: none\nLAST: none\nJOB: none')"

# ---- .mac-env parsing ----

cfg_refused() {
  local desc=$1
  shift
  reset_mac
  mkwork cfg "$@"
  run_d build cfg
  check "config refused: $desc" equals "$rc" 2
  check "config refused: $desc (no simulator, no xcodebuild, no lock)" equals "$(rec_count xcodebuild)$(rec_count create)$(ls "$root/locks" 2>/dev/null | wc -l | tr -d ' ')" 000
}
cfg_refused 'unknown key' 'workspace=MyApp.xcworkspace' 'scheme=MyApp' 'configuration=Debug'
cfg_refused 'duplicate key' 'workspace=MyApp.xcworkspace' 'scheme=MyApp' 'scheme=Other'
cfg_refused 'line without =' 'workspace=MyApp.xcworkspace' 'scheme=MyApp' 'garbage'
cfg_refused 'no scheme' 'workspace=MyApp.xcworkspace'
cfg_refused 'workspace and project' 'workspace=MyApp.xcworkspace' 'project=MyApp.xcodeproj' 'scheme=MyApp'
cfg_refused 'neither workspace nor project' 'scheme=MyApp'
cfg_refused 'semicolon' 'workspace=MyApp.xcworkspace' 'scheme=My;App'
cfg_refused 'command substitution' 'workspace=MyApp.xcworkspace' 'scheme=$(id)'
cfg_refused 'backtick' 'workspace=MyApp.xcworkspace' 'scheme=`id`'
cfg_refused 'dollar variable' 'workspace=MyApp.xcworkspace' 'scheme=$HOME'
cfg_refused 'quote' 'workspace=MyApp.xcworkspace' 'scheme=My"App'
cfg_refused 'dotdot in workspace' 'workspace=a/../MyApp.xcworkspace' 'scheme=MyApp'
cfg_refused 'absolute workspace' 'workspace=/etc' 'scheme=MyApp'
cfg_refused 'leading dash' 'workspace=MyApp.xcworkspace' 'scheme=-MyApp'
cfg_refused 'empty value' 'workspace=MyApp.xcworkspace' 'scheme=MyApp' 'testplan='
cfg_refused 'spaces-only value' 'workspace=MyApp.xcworkspace' 'scheme=MyApp' 'device=   '
cfg_refused 'missing workspace file' 'workspace=Other.xcworkspace' 'scheme=MyApp'
cfg_refused 'missing project file' 'project=Other.xcodeproj' 'scheme=MyApp'
cfg_refused 'bad device value' 'workspace=MyApp.xcworkspace' 'scheme=MyApp' "device=iPhone'x"
cfg_refused 'bad destination_os value' 'workspace=MyApp.xcworkspace' 'scheme=MyApp' 'destination_os=18.0;x'
reset_mac
mkwork cfg 'workspace=Link.xcworkspace' 'scheme=MyApp'
ln -s /etc "$root/work/cfg/Link.xcworkspace"
run_d build cfg
check "config refused: workspace is a symlink" equals "$rc" 2
reset_mac
run_d build nowork
check "build without a workdir exits 1" equals "$rc/$(contains "$err" 'run sync first' && echo y)" 1/y
mkdir -p "$root/work/nofile"
run_d build nofile
check "build without a .mac-env file exits 1" equals "$rc/$(contains "$err" '.mac-env' && echo y)" 1/y

reset_mac
mkwork cfg '# a comment' '' '  workspace = MyApp.xcworkspace  ' 'scheme=My App' 'testplan=Smoke Tests' '   # indented comment'
run_d build cfg
check "comments, blank lines, padding and spaces in values are accepted" equals "$rc" 0
check "a value with spaces reaches xcodebuild as one argument" contains "$(rec_line 'xcodebuild -')" "-scheme My App -testPlan Smoke Tests -destination"
reset_mac
mkwork cfg 'project=MyApp.xcodeproj' 'scheme=MyApp'
run_d build cfg
check "project key gives -project" contains "$(rec_line 'xcodebuild -')" "xcodebuild -project MyApp.xcodeproj -scheme MyApp -destination"
check "project key gives no -workspace" lacks "$(rec_line 'xcodebuild -')" "-workspace"

# ---- build ----

reset_mac
mkwork myapp-main
run_d build myapp-main
stamp=$(stamp_of "$out")
udid=$(udid_of myapp-main)
check "build passes with exit 0" equals "$rc" 0
check "stamp has the documented shape" test -n "$(printf '%s' "$stamp" | grep -E '^[0-9]{8}T[0-9]{6}Z-[0-9]+$' || true)"
check "build runs xcodebuild with the fixed flags" equals "$(rec_line 'xcodebuild -')" \
  "xcodebuild -workspace MyApp.xcworkspace -scheme MyApp -destination id=$udid -derivedDataPath $root/derived/myapp-main -resultBundlePath $root/results/myapp-main/$stamp.xcresult build-for-testing"
check "xcodebuild runs in the workdir" equals "$(rec_line xcodebuild-cwd)" "xcodebuild-cwd $root/work/myapp-main"
check "the last five lines are STAMP LOG SUMMARY XCRESULT RESULT" equals "$(printf '%s\n' "$out" | tail -n 5)" \
  "$(printf 'STAMP: %s\nLOG: %s\nSUMMARY: %s\nXCRESULT: %s\nRESULT: PASS' "$stamp" "$root/results/myapp-main/$stamp.log" "$root/results/myapp-main/$stamp.summary" "$root/results/myapp-main/$stamp.xcresult")"
check "RESULT is the final line" equals "$(last_line "$out")" "RESULT: PASS"
check "the full log is saved" contains "$(cat "$root/results/myapp-main/$stamp.log")" "** TEST SUCCEEDED **"
check "the summary is saved" test -f "$root/results/myapp-main/$stamp.summary"
check "state/ID.last holds the stamp and result" equals "$(cat "$root/state/myapp-main.last")" "$stamp PASS"
check "the lock is released after build" test ! -e "$root/locks/myapp-main.lock"
check "the simulator is created with the newest generation and the newest available iOS runtime" equals "$(rec_line 'simctl create')" \
  "xcrun simctl create mac-env-myapp-main iPhone 18 Pro com.apple.CoreSimulator.SimRuntime.iOS-18-0"
check "the device list holds the created udid under the id's name" contains "$(cat "$SIM_DIR/devices")" "mac-env-myapp-main|$udid|"
run_d build myapp-main
check "a second build reuses the simulator" equals "$(rec_count 'simctl create')/$(udid_of myapp-main)" "1/$udid"
grep -v "|$udid|" "$SIM_DIR/devices" >"$SIM_DIR/devices.new" || true
mv "$SIM_DIR/devices.new" "$SIM_DIR/devices"
run_d build myapp-main
check "a udid simctl no longer lists is replaced by a new simulator" equals "$(rec_count 'simctl create')/$([ "$(udid_of myapp-main)" != "$udid" ] && echo new)" "2/new"
check "no simctl call touched the other simulator" equals "$(rec_count "$other_udid")" 0

reset_mac
mkwork dev 'workspace=MyApp.xcworkspace' 'scheme=MyApp' 'device=iPhone 15 Pro' 'destination_os=17.5'
run_d build dev
check "device and destination_os pick the device type and runtime" equals "$(rec_line 'simctl create')" \
  "xcrun simctl create mac-env-dev iPhone 15 Pro com.apple.CoreSimulator.SimRuntime.iOS-17-5"
reset_mac
mkwork t2
echo "iPhone 18 Pro" >"$SIM_DIR/create.fail"
run_d build t2
check "a refused newest type falls back to the next one" equals "$rc/$(rec_count 'simctl create')/$(grep -F 'simctl create' "$REC" | tail -n 1)" \
  "0/2/xcrun simctl create mac-env-t2 iPhone 18 Pro Max com.apple.CoreSimulator.SimRuntime.iOS-18-0"
check "the fallback simulator is stored" contains "$(cat "$SIM_DIR/devices")" "mac-env-t2|$(udid_of t2)|"
reset_mac
mkwork t3
printf 'iPhone 18 Pro\niPhone 18 Pro Max\n' >"$SIM_DIR/create.fail"
run_d build t3
check "refused types are skipped in the sorted order, not the listed order" equals "$rc/$(grep -F 'simctl create' "$REC" | tail -n 1)" \
  "0/xcrun simctl create mac-env-t3 iPhone 17 com.apple.CoreSimulator.SimRuntime.iOS-18-0"
reset_mac
mkwork t3
: >"$SIM_DIR/create.fail"
for n in "iPhone 18 Pro" "iPhone 18 Pro Max" "iPhone 17" "iPhone 17 Pro" "iPhone 17 Pro Max" "iPhone 16" "iPhone 16 Pro" "iPhone 16 Pro Max" "iPhone 16 Plus" "iPhone 15" "iPhone 15 Pro"; do
  echo "$n" >>"$SIM_DIR/create.fail"
done
run_d build t3
check "every type refused: exit 1, no xcodebuild" equals "$rc/$(rec_count 'xcodebuild -')" 1/0
check "the failure names the 10 types tried in the sorted order" contains "$err" \
  "(device types tried: iPhone 18 Pro, iPhone 18 Pro Max, iPhone 17, iPhone 17 Pro, iPhone 17 Pro Max, iPhone 16, iPhone 16 Pro, iPhone 16 Pro Max, iPhone 16 Plus, iPhone 15)"
check "the tried list has no SE, Air, Duo or e-model" equals "$(printf '%s' "$err" | grep -cE 'SE|Air|Duo|17e|16e|Xʀ' || true)" 0
check "no more than 10 types are tried" equals "$(rec_count 'simctl create')" 10
reset_mac
mkwork t5
printf 'iPhone 6s Plus\niPhone 6s\niPhone 7\niPhone SE (1st generation)\niPhone 16 Pro\niPhone 16\niPhone Air\niPhone 17 Pro\n' >"$SIM_DIR/devicetypes.names"
sed -E 's/^(.*)$/\1 (com.apple.CoreSimulator.SimDeviceType.x)/' "$SIM_DIR/devicetypes.names" >"$SIM_DIR/devicetypes"
run_d build t5
check "a stub listing the oldest first still picks the newest" equals "$rc/$(grep -F 'simctl create' "$REC" | tail -n 1)" \
  "0/xcrun simctl create mac-env-t5 iPhone 17 Pro com.apple.CoreSimulator.SimRuntime.iOS-18-0"
reset_mac
mkwork t6
printf 'iPhone SE (3rd generation) (x.y)\niPhone Air (x.y)\niPhone Duo (x.y)\niPhone 16e (x.y)\n' >"$SIM_DIR/devicetypes"
run_d build t6
check "only SE, Air, Duo and e-models listed: no iPhone device type is available" equals "$rc/$(rec_count 'simctl create')/$(contains "$err" 'no iPhone device type is available' && echo msg)" 1/0/msg
check "the failed setup releases the lock" test ! -e "$root/locks/t3.lock"
reset_mac
mkwork t4 'workspace=MyApp.xcworkspace' 'scheme=MyApp' 'device=iPhone 15'
echo "iPhone 15" >"$SIM_DIR/create.fail"
run_d build t4
check "an explicit device is tried alone" equals "$rc/$(rec_count 'simctl create')" 1/1
reset_mac
mkwork dev 'workspace=MyApp.xcworkspace' 'scheme=MyApp' 'device=iPhone 99'
run_d build dev
check "an unknown device type exits 1 before xcodebuild" equals "$rc/$(rec_count 'xcodebuild -')" 1/0
check "a failed setup releases the lock" test ! -e "$root/locks/dev.lock"
reset_mac
mkwork dev 'workspace=MyApp.xcworkspace' 'scheme=MyApp' 'destination_os=12.0'
run_d build dev
check "an unknown runtime exits 1 before xcodebuild" equals "$rc/$(rec_count 'xcodebuild -')" 1/0

# ---- test ----

reset_mac
mkwork t1 'workspace=MyApp.xcworkspace' 'scheme=MyApp' 'testplan=MyPlan'
run_d test t1 --only MyAppTests/FooTests/testBar --only MyAppTests/BazTests
stamp=$(stamp_of "$out")
udid=$(udid_of t1)
check "test passes with exit 0 and RESULT: PASS" equals "$rc/$(last_line "$out")" "0/RESULT: PASS"
check "test passes the fixed flags, -testPlan and one -only-testing per --only" equals "$(rec_line 'xcodebuild -')" \
  "xcodebuild -workspace MyApp.xcworkspace -scheme MyApp -testPlan MyPlan -destination id=$udid -derivedDataPath $root/derived/t1 -resultBundlePath $root/results/t1/$stamp.xcresult -only-testing:MyAppTests/FooTests/testBar -only-testing:MyAppTests/BazTests test"
reset_mac
mkwork t2
run_d test t2
check "test without --only passes no -only-testing" equals "$(rec_count -only-testing)" 0
check "test ends with the test action" contains "$(rec_line 'xcodebuild -')" "$(stamp_of "$out").xcresult test"

reset_mac
mkwork f1
XB_MODE=fail run_d build f1
stamp=$(stamp_of "$out")
check "a failing build exits 1" equals "$rc" 1
check "RESULT: FAIL is the final line" equals "$(last_line "$out")" "RESULT: FAIL"
check "the trimmed view has the error line" contains "$out" "Foo.swift:10:5: error: cannot find 'x' in scope"
check "the trimmed view has the failing test case" contains "$out" "Test Case '-[MyAppTests.FooTests testBar]' failed (0.003 seconds)."
check "the trimmed view has the failing test marker line" contains "$out" "✘ Test testBaz() failed after 0.1 seconds"
check "the trimmed view has the last log lines" contains "$out" "tail-line-0060"
check "the trimmed view drops the early noise" lacks "$out" "noise-line-0001"
check "the full log keeps the early noise" contains "$(cat "$root/results/f1/$stamp.log")" "noise-line-0001"
check "the summary file is the trimmed view without the path lines" equals "$(cat "$root/results/f1/$stamp.summary")" "$(printf '%s\n' "$out" | sed -n '1,/^tail-line-0060$/p')"
check "the failing result is recorded" equals "$(cat "$root/state/f1.last")" "$stamp FAIL"
check "the lock is released after a failed build" test ! -e "$root/locks/f1.lock"
check "the path lines still follow a failure in order" equals "$(printf '%s\n' "$out" | tail -n 5 | cut -d: -f1 | tr '\n' ' ')" "STAMP LOG SUMMARY XCRESULT RESULT "

# ---- lock ----

reset_mac
mkwork l1
sleep 60 &
holder=$!
bgpids="$bgpids $holder"
mkdir -p "$root/locks/l1.lock"
echo "$holder" >"$root/locks/l1.lock/pid"
run_d build l1
check "a lock held by a live pid exits 4" equals "$rc" 4
check "the message names the holder" contains "$err" "locked by pid $holder"
check "nothing ran while locked" equals "$(rec_count xcodebuild)$(rec_count simctl)" 00
check "the foreign lock stays in place" equals "$(cat "$root/locks/l1.lock/pid")" "$holder"
run_d test l1 --only X
check "test is refused while locked" equals "$rc" 4
kill "$holder"
sleep 0 &
deadpid=$!
wait "$deadpid"
echo "$deadpid" >"$root/locks/l1.lock/pid"
run_d build l1
check "a stale lock (dead pid) is cleared and the build runs" equals "$rc/$(rec_count 'xcodebuild -')" 0/1
check "the stale lock is gone after the build" test ! -e "$root/locks/l1.lock"
check "clearing a stale lock leaves nothing behind in locks" equals "$(ls "$root/locks" | wc -l | tr -d ' ')" 0

# the reaper guard: a late reaper never removes a live lock, and a reap dir is cleaned up
reset_mac
mkwork k1
sleep 60 &
livepid=$!
bgpids="$bgpids $livepid"
mkdir -p "$root/locks/k1.lock"
echo "$livepid" >"$root/locks/k1.lock/pid"
mkdir -p "$root/locks/k1.lock.reap.$deadpid"
run_d build k1
check "a live lock with a stray reap dir exits 4 and is kept" equals "$rc/$(cat "$root/locks/k1.lock/pid")" "4/$livepid"
rm -rf "$root/locks/k1.lock.reap.$deadpid"
# a late reaper read the dead pid earlier, then another process took the lock: under the reap dir it
# re-reads the pid, sees the live one and removes nothing (lock_reap sourced from the dispatcher)
reap_out=$(
  eval "$(sed -n '/^path_mtime() {/,/^}/p;/^lock_dir_old() {/,/^}/p;/^lock_reap() {/,/^}/p' "$dispatch")"
  REAP_DIR=''
  LOCK_DIR=$root/locks/k1.lock
  lock_reap "$deadpid" "$deadpid"
  cat "$LOCK_DIR/pid"
  ls "$root/locks" | tr '\n' ' '
)
check "a late reaper never removes a live lock and leaves no reap dir" equals "$reap_out" "$livepid
k1.lock "
# stale lock and a leftover reap dir for the same dead pid: the reaper is blocked, the lock stays, exit 4
echo "$deadpid" >"$root/locks/k1.lock/pid"
mkdir -p "$root/locks/k1.lock.reap.$deadpid"
run_d build k1
check "a stale lock behind a fresh reap dir exits 4 and stays" equals "$rc/$(cat "$root/locks/k1.lock/pid")/$(rec_count xcodebuild)" "4/$deadpid/0"
# a reap dir older than 10 s is a dead reaper's: it is cleared, the stale lock is reaped and the build runs
touch -t 200001010000 "$root/locks/k1.lock.reap.$deadpid"
run_d build k1
check "a stale lock behind an old reap dir is cleared and the build runs" equals "$rc/$(rec_count 'xcodebuild -')/$(ls "$root/locks" | wc -l | tr -d ' ')" 0/1/0
mkdir -p "$root/locks/k1.lock"
echo "$deadpid" >"$root/locks/k1.lock/pid"
run_d build k1
check "a stale lock without a reap dir is cleared and the build runs" equals "$rc/$(rec_count 'xcodebuild -')" 0/2
check "no lock or reap dir is left after the build" equals "$(ls "$root/locks" | wc -l | tr -d ' ')" 0
# clean removes reap leftovers
mkdir -p "$root/locks/k1.lock.reap.12345" "$root/locks/k1.lock.reap.empty"
run_d clean k1
check "clean removes reap leftovers" equals "$rc/$(ls "$root/locks" | wc -l | tr -d ' ')" 0/0
kill "$livepid"

# a lock with no pid: younger than 10 s exits 4 (holder may be between mkdir and the pid write), older is cleared
reset_mac
mkwork e1
mkdir -p "$root/locks/e1.lock"
run_d build e1
check "an empty-pid lock younger than 10 s exits 4 naming unknown" equals "$rc/$(contains "$err" 'locked by pid unknown' && echo y)/$(test -d "$root/locks/e1.lock" && echo kept)" 4/y/kept
check "nothing ran behind a young empty-pid lock" equals "$(rec_count xcodebuild)$(rec_count simctl)" 00
: >"$root/locks/e1.lock/pid"
run_d build e1
check "an empty pid file in a young lock exits 4" equals "$rc" 4
touch -t 202001010000 "$root/locks/e1.lock"
run_d build e1
check "an empty-pid lock older than 10 s is cleared and the build runs" equals "$rc/$(rec_count 'xcodebuild -')" 0/1
check "nothing is left in locks after clearing an empty-pid lock" equals "$(ls "$root/locks" | wc -l | tr -d ' ')" 0
# an old lock that gets a live pid is not touched
mkdir -p "$root/locks/e1.lock"
sleep 60 &
livepid=$!
bgpids="$bgpids $livepid"
echo "$livepid" >"$root/locks/e1.lock/pid"
touch -t 202001010000 "$root/locks/e1.lock"
run_d build e1
check "an old lock with a live pid is kept" equals "$rc/$(cat "$root/locks/e1.lock/pid")" "4/$livepid"
kill "$livepid"

# lock_release removes only a lock whose pid file is ours: source the release function and run it on a foreign lock
reset_mac
mkdir -p "$root/locks/o1.lock"
echo 1 >"$root/locks/o1.lock/pid"
release_out=$(
  eval "$(sed -n '/^lock_release() {/,/^}/p' "$dispatch")"
  LOCK_HELD=1
  LOCK_DIR=$root/locks/o1.lock
  lock_release
  test -d "$LOCK_DIR" && echo kept
  echo $$ >"$LOCK_DIR/pid"
  LOCK_HELD=1
  lock_release
  test -d "$LOCK_DIR" || echo removed
)
check "lock_release keeps a lock with a foreign pid and removes our own" equals "$release_out" "kept
removed"

# run and sim take the lock for their duration
reset_mac
mkwork r1
run_d build r1
mkdir -p "$root/derived/r1/Build/Products/Debug-iphonesimulator/MyApp.app"
echo plist >"$root/derived/r1/Build/Products/Debug-iphonesimulator/MyApp.app/Info.plist"
run_d run r1
check "run succeeds and releases the lock" equals "$rc/$(test -e "$root/locks/r1.lock" || echo gone)" 0/gone
run_d sim r1 boot
check "sim boot succeeds and releases the lock" equals "$rc/$(test -e "$root/locks/r1.lock" || echo gone)" 0/gone

# the lock is taken before .mac-env is parsed: a build started during a sync gets exit 4, not a parse error
reset_mac
mkwork l2 'bogus=1'
run_d build l2
check "without a lock a bad .mac-env is a usage error" equals "$rc" 2
sleep 60 &
holder=$!
bgpids="$bgpids $holder"
mkdir -p "$root/locks/l2.lock"
echo "$holder" >"$root/locks/l2.lock/pid"
run_d build l2
check "a locked id exits 4 before .mac-env is parsed" equals "$rc/$(contains "$err" "locked by pid $holder" && echo y)" 4/y
run_d test l2
check "test is locked before .mac-env is parsed" equals "$rc" 4

# sim reset|delete|shutdown and run are refused while a live pid holds the lock
reset_mac
mkwork l3
run_d build l3
: >"$REC"
holder3=$holder
mkdir -p "$root/locks/l3.lock"
echo "$holder3" >"$root/locks/l3.lock/pid"
for act in boot shutdown reset delete; do
  run_d sim l3 "$act"
  check "sim $act is refused while locked (exit 4, names the holder)" equals "$rc/$(contains "$err" "locked by pid $holder3" && echo y)" 4/y
done
run_d run l3
check "run is refused while locked" equals "$rc/$(contains "$err" "locked by pid $holder3" && echo y)" 4/y
check "nothing touched the simulator while locked" equals "$(rec_count 'simctl')" 0
run_d sim l3 boot
check "sim boot is refused while locked" equals "$rc/$(contains "$err" "locked by pid $holder3" && echo y)" 4/y
kill "$holder"

for sig in TERM HUP; do
  reset_mac
  mkwork sig
  XB_MODE=slow bash "$dispatch" build sig >"$tmp/sig.out" 2>&1 </dev/null &
  dpid=$!
  bgpids="$bgpids $dpid"
  check "$sig: the slow xcodebuild started" wait_for "$XB_PID_FILE"
  xpid=$(cat "$XB_PID_FILE")
  gpid=$(cat "$XB_CHILD_FILE")
  check "$sig: the xcodebuild stand-in has a live grandchild" kill -0 "$gpid"
  check "$sig: the lock holds the dispatcher pid during the build" equals "$(cat "$root/locks/sig.lock/pid")" "$dpid"
  run_d build sig
  check "$sig: a second dispatcher is refused with exit 4 naming the holder" equals "$rc/$(contains "$err" "locked by pid $dpid" && echo y)" 4/y
  kill -"$sig" "$dpid"
  set +e
  wait "$dpid"
  drc=$?
  set -e
  if [ "$sig" = TERM ]; then want=143; else want=129; fi
  check "$sig: the dispatcher exits $want" equals "$drc" "$want"
  check "$sig: the lock is released" test ! -e "$root/locks/sig.lock"
  check "$sig: the xcodebuild child is killed, no orphan" dead "$xpid"
  check "$sig: the xcodebuild grandchild is killed too (process group)" dead "$gpid"
done

# a signal during a slow simctl call (bootstatus in run) releases the lock and stops the call
reset_mac
mkwork sigb
mkdir -p "$root/derived/sigb/Build/Products/Debug-iphonesimulator/MyApp.app"
echo plist >"$root/derived/sigb/Build/Products/Debug-iphonesimulator/MyApp.app/Info.plist"
BS_MODE=slow bash "$dispatch" run sigb >"$tmp/sigb.out" 2>&1 </dev/null &
dpid=$!
bgpids="$bgpids $dpid"
check "sim signal: the slow bootstatus started" wait_for "$XB_PID_FILE"
xpid=$(cat "$XB_PID_FILE")
gpid=$(cat "$XB_CHILD_FILE")
check "sim signal: the lock holds the dispatcher pid" equals "$(cat "$root/locks/sigb.lock/pid")" "$dpid"
kill -TERM "$dpid"
set +e
wait "$dpid"
drc=$?
set -e
check "sim signal: the dispatcher exits 143" equals "$drc" 143
check "sim signal: the lock is released" test ! -e "$root/locks/sigb.lock"
check "sim signal: the simctl child is killed" dead "$xpid"
check "sim signal: the simctl grandchild is killed" dead "$gpid"
check "sim signal: install never ran" equals "$(rec_count 'simctl install')" 0

# ---- fetch ----

reset_mac
mkwork fe
run_d build fe
stamp=$(stamp_of "$out")
for kind in log summary xcresult; do
  run_to_file "$tmp/o.tar" fetch fe "$kind" "$stamp"
  check "fetch $kind exits 0" equals "$rc" 0
  check "fetch $kind returns a tar of exactly $stamp.$kind" equals "$(tar -tf "$tmp/o.tar" | head -n 1 | sed 's:/$::')" "$stamp.$kind"
done
mkdir -p "$root/results/fe/shots"
echo png >"$root/results/fe/shots/home.png"
run_to_file "$tmp/o.tar" fetch fe shot home
check "fetch shot returns shots/NAME.png" equals "$rc/$(tar -tf "$tmp/o.tar")" "0/shots/home.png"
check "the fetched file has the content" equals "$(tar -xOf "$tmp/o.tar")" png
for bad in 'log ../fe/x' 'log /etc/passwd' 'log -x' 'log 20250101T000000Z' 'log 20250101T000000Z-1/../../x' 'log 20250101t000000Z-1' \
  'bogus 20250101T000000Z-1' 'shot ../../x' 'shot a/b' 'shot /etc/passwd' 'shot -x' 'shot .hidden' 'shot a..b'; do
  # shellcheck disable=SC2086
  run_to_file "$tmp/o.tar" fetch fe $bad
  check "fetch refuses: $bad" equals "$rc/$(size_of "$tmp/o.tar")" 2/0
done
run_to_file "$tmp/o.tar" fetch ../etc log "$stamp"
check "fetch refuses an id with .." equals "$rc/$(size_of "$tmp/o.tar")" 2/0
run_to_file "$tmp/o.tar" fetch fe log 20250101T000000Z-1
check "fetch of a missing result exits 1" equals "$rc/$(size_of "$tmp/o.tar")" 1/0
ln -s /etc/hostname "$root/results/fe/20250101T000000Z-2.log"
run_to_file "$tmp/o.tar" fetch fe log 20250101T000000Z-2
check "fetch refuses a symlink" equals "$rc/$(size_of "$tmp/o.tar")" 1/0
mkdir -p "$root/results/other"
echo secret >"$root/results/other/20250101T000000Z-3.log"
run_to_file "$tmp/o.tar" fetch fe log 20250101T000000Z-3
check "fetch never reads another id's results" equals "$rc/$(size_of "$tmp/o.tar")" 1/0

# ---- clean ----

reset_mac
mkwork c1
mkwork c2
run_d build c1
run_d build c2
mkdir -p "$root/derived/c1" "$root/derived/c2" "$root/repos/app.git"
udid=$(udid_of c1)
udid2=$(udid_of c2)
echo x >"$root/state/c1.synced"
echo x >"$root/state/c1.index"
sleep 60 &
holder=$!
bgpids="$bgpids $holder"
mkdir -p "$root/locks/c1.lock"
echo "$holder" >"$root/locks/c1.lock/pid"
run_d clean c1
check "clean refuses while locked (exit 4)" equals "$rc" 4
check "a refused clean removes nothing" test -d "$root/work/c1" -a -d "$root/derived/c1" -a -d "$root/results/c1" -a -f "$root/state/c1.udid"
check "a refused clean keeps the simulator" contains "$(cat "$SIM_DIR/devices")" "$udid"
kill "$holder"
rm -rf "$root/locks/c1.lock"
xcrun simctl boot "$udid" >/dev/null
: >"$REC"
run_d clean c1
check "clean exits 0" equals "$rc" 0
check "clean removes work, derived, results and state of the id" equals "$(ls -d "$root/work/c1" "$root/derived/c1" "$root/results/c1" "$root"/state/c1.* 2>/dev/null | wc -l | tr -d ' ')" 0
check "clean removes the id's simulator" lacks "$(cat "$SIM_DIR/devices")" "$udid"
check "clean shuts a booted simulator down before deleting it" equals "$(grep -F 'simctl' "$REC" | grep -E 'shutdown|delete' | tr '\n' '|')" "xcrun simctl shutdown $udid|xcrun simctl delete $udid|"
check "clean leaves the other id alone" test -d "$root/work/c2" -a -d "$root/derived/c2" -a -f "$root/state/c2.udid" -a -d "$root/results/c2"
check "clean leaves the other simulators alone" contains "$(cat "$SIM_DIR/devices")" "$udid2"
check "clean leaves the shared bare repos alone" test -d "$root/repos/app.git"
check "clean releases its lock" test ! -e "$root/locks/c1.lock"
run_d clean c1
check "clean is idempotent" equals "$rc" 0
check "no clean call touched the other simulators" equals "$(rec_count "$other_udid")$(rec_count "$udid2")" 00

# ---- sim ----

reset_mac
mkwork s1
mkwork s2
run_d build s1
run_d build s2
udid=$(udid_of s1)
udid2=$(udid_of s2)
: >"$REC"
run_d sim s1 boot
check "sim boot boots the id's simulator" equals "$rc/$(rec_line 'simctl boot')" "0/xcrun simctl boot $udid"
run_d sim s1 boot
check "sim boot on a booted simulator does not boot again" equals "$rc/$(rec_count 'simctl boot')" 0/1
run_d sim s1 shutdown
check "sim shutdown shuts it down" equals "$rc/$(rec_line 'simctl shutdown')" "0/xcrun simctl shutdown $udid"
run_d sim s1 shutdown
check "sim shutdown on a shut down simulator does nothing" equals "$rc/$(rec_count 'simctl shutdown')" 0/1
run_d sim s1 boot
run_d sim s1 reset
check "sim reset shuts down then erases" equals "$rc/$(grep -E 'simctl (shutdown|erase)' "$REC" | tail -n 2 | tr '\n' '|')" "0/xcrun simctl shutdown $udid|xcrun simctl erase $udid|"
run_d sim s1 delete
check "sim delete deletes the simulator and the udid file" equals "$rc/$(rec_line 'simctl delete')/$(test -e "$root/state/s1.udid" || echo gone)" "0/xcrun simctl delete $udid/gone"
check "every mutating simctl call named the id's own udid" equals "$(grep -E 'simctl (boot|shutdown|erase|delete)' "$REC" | grep -vc "$udid" || true)" 0
check "no simctl call named the other simulators" equals "$(rec_count "$other_udid")$(rec_count "$udid2")" 00
run_d sim s1 shutdown
check "sim shutdown without a simulator exits 1" equals "$rc" 1
run_d sim s1 reset
check "sim reset without a simulator exits 1" equals "$rc" 1
run_d sim s1 delete
check "sim delete without a simulator exits 0" equals "$rc" 0
rm -rf "$root/work/s1"
run_d sim s1 boot
check "sim boot without a workdir exits 1" equals "$rc" 1

# ---- port-free ----

reset_mac
run_d port-free 8080
check "port-free exits 0 when nothing listens" equals "$rc" 0
check "port-free asks lsof for a listener on any address" equals "$(rec_line lsof)" "lsof -nP -iTCP:8080 -sTCP:LISTEN"
: >"$LSOF_BUSY"
run_d port-free 8080
check "port-free exits 1 when something listens" equals "$rc" 1
rm -f "$LSOF_BUSY"
: >"$REC"
for p in 0 00 070 65536 123456 abc '80;x' -1 '' '8 0' 8080.5; do
  run_d port-free "$p"
  check "port-free refuses '$p'" equals "$rc" 2
done
check "a refused port never reaches lsof" equals "$(rec_count lsof)" 0
run_d port-free 1
check "port 1 is valid" equals "$rc" 0
run_d port-free 65535
check "port 65535 is valid" equals "$rc" 0

# ---- status ----

reset_mac
mkwork st
run_d build st
udid=$(udid_of st)
echo "abc123" >"$root/state/st.synced"
echo "2026-01-02T03:04:05Z" >"$root/state/st.synced_at"
sleep 60 &
holder=$!
bgpids="$bgpids $holder"
mkdir -p "$root/locks/st.lock"
echo "$holder" >"$root/locks/st.lock/pid"
stamp=$(cut -d' ' -f1 "$root/state/st.last")
before=$(snapshot)
: >"$REC"
run_d status st
check "status exits 0" equals "$rc" 0
check "status shows the workdir and the sync time" contains "$out" "$(printf 'WORKDIR: yes\nSYNCED_AT: 2026-01-02T03:04:05Z\nSYNCED: abc123')"
check "status shows the simulator state" contains "$out" "SIM: $udid Shutdown"
check "status shows the lock holder" contains "$out" "LOCK: $holder"
check "status shows the last result" contains "$out" "LAST: $stamp PASS"
check "status changed nothing under ~/.mac-env" equals "$(snapshot)" "$before"
check "status only listed simulators" equals "$(rec_count xcrun)/$(rec_count 'simctl list devices')" 1/1
kill "$holder"
sleep 0 &
deadpid=$!
wait "$deadpid"
echo "$deadpid" >"$root/locks/st.lock/pid"
before=$(snapshot)
run_d status st
check "status reports a stale lock as none and does not clear it" equals "$(contains "$out" 'LOCK: none' && echo y)/$([ "$(snapshot)" = "$before" ] && echo same)" y/same
run_d status never-synced
check "status of an unknown id reports no workdir, no simulator" equals "$out" "$(printf 'WORKDIR: no\nSIM: none\nLOCK: none\nLAST: none\nJOB: none')"
check "status of an unknown id creates nothing" test ! -e "$root/work/never-synced" -a ! -e "$root/state/never-synced.udid"

# ---- sync ----

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@localhost GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@localhost
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

# sync_d ID REPO BUNDLE: runs the dispatcher with the bundle on stdin (argv entry). ssync_d: same via SSH_ORIGINAL_COMMAND.
sync_d() {
  set +e
  out=$(bash "$dispatch" sync "$1" "$2" 2>"$tmp/err" <"$3")
  rc=$?
  set -e
  err=$(cat "$tmp/err")
}
ssync_d() {
  set +e
  out=$(SSH_ORIGINAL_COMMAND=".mac-env/dispatch.sh sync $1 $2" bash "$dispatch" 2>"$tmp/err" <"$3")
  rc=$?
  set -e
  err=$(cat "$tmp/err")
}
# src_commit ID MESSAGE: commits the working tree of $tmp/src and points refs/mac-env/ID at it.
src_commit() {
  git -C "$tmp/src" add -A
  git -C "$tmp/src" commit -q -m "$2" --allow-empty
  git -C "$tmp/src" update-ref "refs/mac-env/$1" HEAD
}

reset_mac
rm -rf "$tmp/src"
git init -q "$tmp/src"
mkdir -p "$tmp/src/Sources"
echo one >"$tmp/src/Sources/a.swift"
echo two >"$tmp/src/Sources/gone.swift"
echo cfg >"$tmp/src/.mac-env"
src_commit appa first
c1=$(git -C "$tmp/src" rev-parse HEAD)
git -C "$tmp/src" bundle create "$tmp/full1.bundle" refs/mac-env/appa 2>/dev/null

sync_d appa myrepo "$tmp/full1.bundle"
check "sync of a full bundle exits 0" equals "$rc" 0
check "sync prints SYNCED: <sha>" equals "$out" "SYNCED: $c1"
check "sync checks out the tree into work/ID" equals "$(cat "$root/work/appa/Sources/a.swift")" one
check "sync writes state/ID.synced" equals "$(cat "$root/state/appa.synced")" "$c1"
check "sync writes state/ID.synced_at" test -s "$root/state/appa.synced_at"
check "sync keeps the ref in the bare repo" equals "$(git --git-dir="$root/repos/myrepo.git" rev-parse refs/mac-env/appa)" "$c1"
head_before=$(cat "$root/repos/myrepo.git/HEAD")
check "sync created no temp files behind" equals "$(ls "$root" | grep -c '^sync\.' || true)" 0
check "sync called no build tool" equals "$(wc -c <"$REC" | tr -d ' ')" 0

echo built >"$root/work/appa/mac-created.o"
mkdir -p "$root/work/appa/Build"
echo out >"$root/work/appa/Build/out.bin"
git -C "$tmp/src" rm -q Sources/gone.swift
echo three >"$tmp/src/Sources/b.swift"
echo changed >"$tmp/src/Sources/a.swift"
src_commit appa second
c2=$(git -C "$tmp/src" rev-parse HEAD)
git -C "$tmp/src" bundle create "$tmp/inc2.bundle" refs/mac-env/appa "^$c1" 2>/dev/null
sync_d appa myrepo "$tmp/inc2.bundle"
check "an incremental bundle (^prev) is accepted" equals "$rc/$out" "0/SYNCED: $c2"
check "(a) a file deleted from the tree disappears from work/ID" test ! -e "$root/work/appa/Sources/gone.swift"
check "a changed file is updated" equals "$(cat "$root/work/appa/Sources/a.swift")" changed
check "a new file appears" equals "$(cat "$root/work/appa/Sources/b.swift")" three
check "(b) a file the Mac created stays" equals "$(cat "$root/work/appa/mac-created.o")" built
check "(b) build output the Mac created stays" equals "$(cat "$root/work/appa/Build/out.bin")" out
check "(h) the bare repo HEAD is unchanged" equals "$(cat "$root/repos/myrepo.git/HEAD")" "$head_before"
check "the synced sha moved" equals "$(cat "$root/state/appa.synced")" "$c2"

echo four >"$tmp/src/Sources/c.swift"
src_commit appa third
c3=$(git -C "$tmp/src" rev-parse HEAD)
git -C "$tmp/src" bundle create "$tmp/inc3.bundle" refs/mac-env/appa "^$c2" 2>/dev/null
rm -rf "$root/repos/myrepo.git" "$root/state/appa.synced"
sync_d appa myrepo "$tmp/inc3.bundle"
check "(d) a bundle whose prerequisite the Mac lacks exits 3" equals "$rc" 3
check "(d) the exit-3 message names the missing prerequisite" contains "$err" "prerequisite"
check "(d) nothing was checked out on exit 3" test ! -e "$root/work/appa/Sources/c.swift"
check "(d) no temp file is left after exit 3" equals "$(ls "$root" | grep -c '^sync\.' || true)" 0
git -C "$tmp/src" bundle create "$tmp/full3.bundle" refs/mac-env/appa 2>/dev/null
sync_d appa myrepo "$tmp/full3.bundle"
check "a full bundle after exit 3 is accepted" equals "$rc/$out" "0/SYNCED: $c3"

echo 'this is not a bundle' >"$tmp/garbage.bundle"
sync_d appa myrepo "$tmp/garbage.bundle"
check "(e) a garbage bundle exits 1" equals "$rc" 1
check "(e) a garbage bundle says so, not 'prerequisite'" equals "$(contains "$err" corrupt && echo y)/$(contains "$err" prerequisite && echo y)" y/
: >"$tmp/empty.bundle"
sync_d appa myrepo "$tmp/empty.bundle"
check "an empty stdin exits 1" equals "$rc" 1
check "after refused bundles the tree is intact" equals "$(cat "$root/work/appa/Sources/c.swift")" four

git -C "$tmp/src" update-ref refs/mac-env/other HEAD
git -C "$tmp/src" bundle create "$tmp/wrongref.bundle" refs/mac-env/other 2>/dev/null
sync_d appa myrepo "$tmp/wrongref.bundle"
check "a bundle without the id's ref exits 1" equals "$rc" 1

mkdir -p "$root/locks/appa.lock"
sleep 30 &
holder=$!
bgpids="$bgpids $holder"
echo "$holder" >"$root/locks/appa.lock/pid"
before=$(snapshot)
sync_d appa myrepo "$tmp/inc3.bundle"
check "(f) sync while locked exits 4" equals "$rc" 4
check "(f) the lock message names the holder" contains "$err" "locked by pid $holder"
check "(f) a refused sync changes nothing" equals "$(snapshot)" "$before"
kill "$holder"
wait "$holder" 2>/dev/null || true
rm -rf "$root/locks/appa.lock"

# (g) two ids from one REPO
echo other >"$tmp/src/Sources/only-b.swift"
src_commit appb "second id"
cb=$(git -C "$tmp/src" rev-parse HEAD)
git -C "$tmp/src" bundle create "$tmp/appb.bundle" refs/mac-env/appb 2>/dev/null
sync_d appb myrepo "$tmp/appb.bundle"
check "(g) the second id syncs into the same bare repo" equals "$rc/$out" "0/SYNCED: $cb"
check "(g) the second id has its own workdir" equals "$(cat "$root/work/appb/Sources/only-b.swift")" other
check "(g) the first id's workdir is undisturbed" equals "$(test -e "$root/work/appa/Sources/only-b.swift" && echo leak || echo clean)" clean
check "(g) the first id's sha is undisturbed" equals "$(cat "$root/state/appa.synced")" "$c3"
check "(g) each id has its own index file" test -f "$root/state/appa.index" -a -f "$root/state/appb.index"
check "(g) one bare repo serves both ids" equals "$(ls "$root/repos")" myrepo.git
check "(g) both refs live in the bare repo" equals "$(git --git-dir="$root/repos/myrepo.git" for-each-ref --format='%(refname)' refs/mac-env | tr '\n' ' ')" "refs/mac-env/appa refs/mac-env/appb "
check "(h) the bare repo HEAD is still unchanged" equals "$(cat "$root/repos/myrepo.git/HEAD")" "$head_before"

echo five >"$tmp/src/Sources/d.swift"
src_commit appa fourth
c4=$(git -C "$tmp/src" rev-parse HEAD)
git -C "$tmp/src" bundle create "$tmp/inc4.bundle" refs/mac-env/appa "^$c3" 2>/dev/null
ssync_d appa myrepo "$tmp/inc4.bundle"
check "sync via SSH_ORIGINAL_COMMAND with the bundle on stdin" equals "$rc/$out" "0/SYNCED: $c4"
check "sync via SSH_ORIGINAL_COMMAND updated the workdir" equals "$(cat "$root/work/appa/Sources/d.swift")" five
ssync_d appa myrepo "$tmp/garbage.bundle"
check "garbage via SSH_ORIGINAL_COMMAND exits 1" equals "$rc" 1

# ---- run ----

reset_mac
mkwork runid
run_d run runid
check "run without a built .app exits 1" equals "$rc" 1
check "run without a built .app says to build first" contains "$err" "build"
check "run without a built .app called no tool" equals "$(wc -c <"$REC" | tr -d ' ')" 0
mkdir -p "$root/derived/runid/Build/Products/Debug-iphonesimulator/MyApp.app" "$root/derived/runid/Build/Products/Debug-iphoneos/Device.app"
echo plist >"$root/derived/runid/Build/Products/Debug-iphonesimulator/MyApp.app/Info.plist"
run_d run runid
app=$root/derived/runid/Build/Products/Debug-iphonesimulator/MyApp.app
check "run exits 0" equals "$rc" 0
udid=$(udid_of runid)
check "run prints the BUNDLE_ID line" contains "$out" "BUNDLE_ID: com.example.MyApp"
check "run extracts the bundle id with plutil" equals "$(rec_line plutil)" "plutil -extract CFBundleIdentifier raw $app/Info.plist"
check "run boots the id's simulator" equals "$(rec_count "xcrun simctl boot $udid")" 1
check "run waits for the boot to finish before install" equals "$(grep -n 'simctl bootstatus\|simctl install' "$REC" | sed 's/^[0-9]*://' | tr '\n' '|')" "xcrun simctl bootstatus $udid -b|xcrun simctl install $udid $app|"
check "run installs the simulator .app" equals "$(rec_line 'simctl install')" "xcrun simctl install $udid $app"
check "run launches the bundle id with no extra args" equals "$(rec_line 'simctl launch')" "xcrun simctl launch $udid com.example.MyApp"
check "run never touches another simulator" equals "$(grep -F "$other_udid" "$REC" | head -n 1 || true)" ""
: >"$REC"
run_d run runid
check "run does not boot an already booted simulator" equals "$(rec_count 'simctl boot ')" 0
check "run still runs bootstatus on an already booted simulator" equals "$(rec_count 'simctl bootstatus')" 1
: >"$REC"
run_d run runid -- -AppleLanguages '(en)'
check "a launch arg with parentheses is refused" equals "$rc" 2
run_d run runid -- -AppleLanguages en_US -key=a/b.c+d:e -- x
check "run with launch args (leading dash) exits 0" equals "$rc" 0
check "launch args follow the bundle id, dashes included" equals "$(rec_line 'simctl launch')" "xcrun simctl launch $udid com.example.MyApp -AppleLanguages en_US -key=a/b.c+d:e -- x"
: >"$REC"
ssh_d run runid -- -AppleLanguages en
check "run via SSH_ORIGINAL_COMMAND passes the dash arg" equals "$rc/$(rec_line 'simctl launch')" "0/xcrun simctl launch $udid com.example.MyApp -AppleLanguages en"
run_d run runid -- ../x
check "a launch arg with .. is refused" equals "$rc" 2
run_d run runid -- 'a b'
check "a launch arg with a space is refused" equals "$rc" 2
ssh_d run runid -- 'a;b'
check "a launch arg with a shell char via ssh is refused" equals "$rc" 2
run_d run runid -- -x \$HOME
check "a launch arg with a dollar sign is refused" equals "$rc" 2
run_d run runid -- en_US
check "run accepts an underscore in a launch arg" equals "$rc" 0
run_d run runid -- =x
check "a launch arg with a leading = is refused" equals "$rc" 2
ssh_d run runid -- =x
check "a launch arg with a leading = via ssh is refused" equals "$rc" 2
run_d run runid -- -key=x
check "an = inside a launch arg is accepted" equals "$rc" 0
run_d test runid --only MyAppTests/LoginTests/test_login_fails
check "a test identifier with an underscore is accepted" equals "$rc" 0
check "the underscore test identifier reaches xcodebuild" contains "$(rec_line 'xcodebuild -')" "-only-testing:MyAppTests/LoginTests/test_login_fails"
run_d status runid -x
check "a dash arg is still refused outside the launch list" equals "$rc" 2
run_d build -x
check "other verbs keep the no-leading-dash rule" equals "$rc" 2

# the scheme's .app wins over a UI test runner that sorts first
reset_mac
mkwork pick
pdir=$root/derived/pick/Build/Products/Debug-iphonesimulator
mkdir -p "$pdir/AAUITests-Runner.app" "$pdir/MyApp.app"
run_d run pick
check "run prefers <scheme>.app over a test runner" contains "$(rec_line 'simctl install')" "$pdir/MyApp.app"
# without <scheme>.app: skip -Runner.app and *Tests* names
reset_mac
mkwork pick2 'workspace=MyApp.xcworkspace' 'scheme=Other'
pdir=$root/derived/pick2/Build/Products/Debug-iphonesimulator
mkdir -p "$pdir/AAUITests-Runner.app" "$pdir/BTests.app" "$pdir/Real.app"
run_d run pick2
check "run without <scheme>.app skips runners and test bundles" contains "$(rec_line 'simctl install')" "$pdir/Real.app"
rm -rf "$pdir/Real.app"
: >"$REC"
run_d run pick2
check "run with only runner and test apps exits 1" equals "$rc" 1
check "run with only runner and test apps installs nothing" equals "$(rec_count 'simctl install')" 0

# an existing device named mac-env-ID is reused when the udid file is gone; a lookalike name is not
reset_mac
mkwork reuse
printf 'mac-env-reuse-2|AAAA0000-0000-0000-0000-000000000002|Shutdown\nmac-env-reuse|AAAA0000-0000-0000-0000-000000000001|Shutdown\n' >>"$SIM_DIR/devices"
run_d build reuse
check "build reuses the existing mac-env-ID device" equals "$rc/$(cat "$root/state/reuse.udid")/$(rec_count 'simctl create')" "0/AAAA0000-0000-0000-0000-000000000001/0"
# a create that prints something that is not a udid: the raw output is shown and no udid file is left
reset_mac
mkwork badc
CREATE_BAD=1 run_d build badc
check "an unusable create output dies, shows the raw output and leaves no udid file" equals "$rc/$(contains "$err" 'unexpected value: not a udid' && echo y)/$(test -e "$root/state/badc.udid" || echo none)" 1/y/none

# ---- screenshot ----

reset_mac
mkwork shotid
run_d screenshot shotid
check "screenshot with no simulator exits 1" equals "$rc" 1
check "screenshot with no simulator says to boot or build first" contains "$err" "sim boot"
check "screenshot with no simulator called no simctl io" equals "$(rec_count 'simctl io')" 0
run_d sim shotid boot
udid=$(udid_of shotid)
: >"$REC"
run_d screenshot shotid
check "screenshot exits 0" equals "$rc" 0
shot=$(printf '%s\n' "$out" | sed -n 's/^SHOT: //p')
check "screenshot prints SHOT: under results/ID/shots" contains "$shot" "$root/results/shotid/shots/"
check "the default name is a STAMP" equals "$(basename "$shot" .png | grep -cE '^[0-9]{8}T[0-9]{6}Z-[0-9]+$')" 1
check "screenshot records the simctl io argv" equals "$(rec_line 'simctl io')" "xcrun simctl io $udid screenshot $shot"
check "the png exists" test -f "$shot"
run_d screenshot shotid --name login.v2
check "--name names the file" equals "$out" "SHOT: $root/results/shotid/shots/login.v2.png"
check "--name png exists" test -f "$root/results/shotid/shots/login.v2.png"
ssh_d screenshot shotid --name viassh
check "screenshot via SSH_ORIGINAL_COMMAND" equals "$rc/$out" "0/SHOT: $root/results/shotid/shots/viassh.png"
run_to_file "$tmp/shot.tar" fetch shotid shot viassh
check "a taken screenshot can be fetched" equals "$rc" 0
rm -f "$root/state/shotid.udid"
: >"$REC"
run_d screenshot shotid
check "screenshot after the udid file is gone exits 1" equals "$rc" 1
for n in '.hidden' '-x' 'a..b' 'a b' 'a/b' "$(printf 'n%.0s' $(seq 1 61))"; do
  run_d screenshot shotid --name "$n"
  check "screenshot name '$n' is refused" equals "$rc" 2
done
check "refused screenshots never reached simctl" equals "$(rec_count 'simctl io')" 0

# ---- git environment and shared package cache ----

default_ssh='ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=15 -o ServerAliveCountMax=4'
reset_mac
mkwork gitenv
: >"$REC.env2"
run_d build gitenv
check "foreground build: git fails fast by default" equals "$(cat "$REC.env")" "GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND=$default_ssh"
: >"$REC.env"
run_d build gitenv --detach
check "detached build starts" equals "$rc" 0
run_d wait gitenv --timeout 30
check "detached build ends with PASS" equals "$rc" 0
check "detached job: git fails fast by default" equals "$(cat "$REC.env")" "GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND=$default_ssh"
: >"$REC.env"
set +e
out=$(GIT_SSH_COMMAND='ssh -p 2222' bash "$dispatch" build gitenv 2>"$tmp/err" </dev/null)
rc=$?
set -e
check "a preset GIT_SSH_COMMAND is kept (foreground)" equals "$(cat "$REC.env")" "GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND=ssh -p 2222"
: >"$REC.env"
set +e
out=$(GIT_SSH_COMMAND='ssh -p 2222' bash "$dispatch" build gitenv --detach 2>"$tmp/err" </dev/null)
set -e
run_d wait gitenv --timeout 30
check "a preset GIT_SSH_COMMAND is kept (detached)" equals "$(cat "$REC.env")" "GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND=ssh -p 2222"
check "the dispatcher leaves GIT_CONFIG_GLOBAL and GIT_SSH as the suite set them" equals "$(sort -u "$REC.env2")" "GIT_CONFIG_GLOBAL=/dev/null GIT_SSH=unset"
: >"$REC.env"
set +e
out=$(GIT_SSH=/bin/true bash "$dispatch" build gitenv 2>"$tmp/err" </dev/null)
set -e
check "a preset GIT_SSH gets no default GIT_SSH_COMMAND" equals "$(cat "$REC.env")" "GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND=unset"
check "a preset GIT_SSH is passed on unchanged" equals "$(tail -n 1 "$REC.env2")" "GIT_CONFIG_GLOBAL=/dev/null GIT_SSH=/bin/true"
printf '[core]\n\tsshCommand = ssh -p 2222\n' >"$tmp/gitcfg-ssh"
: >"$REC.env"
set +e
out=$(GIT_CONFIG_GLOBAL="$tmp/gitcfg-ssh" bash "$dispatch" build gitenv 2>"$tmp/err" </dev/null)
set -e
check "a core.sshCommand in the git config gets no default GIT_SSH_COMMAND" equals "$(cat "$REC.env")" "GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND=unset"
: >"$REC.env"
set +e
out=$(GIT_CONFIG_SYSTEM="$tmp/gitcfg-ssh" bash "$dispatch" build gitenv 2>"$tmp/err" </dev/null)
set -e
check "a core.sshCommand in the system git config gets no default GIT_SSH_COMMAND" equals "$(cat "$REC.env")" "GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND=unset"

# the package cache: state/ID.repo is written by sync and read by every xcodebuild job
reset_mac
mkwork appa
sync_d appa myrepo "$tmp/full1.bundle"
mkwork appa
check "sync records the repo of the id" equals "$(cat "$root/state/appa.repo")" myrepo
check "sync leaves no temp file for the repo state" test ! -e "$root/state/appa.repo.tmp"
run_d build appa
check "build passes the shared package cache dir" contains "$(rec_line 'xcodebuild -')" "-clonedSourcePackagesDirPath $root/packages/myrepo build-for-testing"
check "the package cache dir exists" test -d "$root/packages/myrepo"
check "derived data stays per id" contains "$(rec_line 'xcodebuild -')" "-derivedDataPath $root/derived/appa "
: >"$REC"
run_d test appa --only MyAppTests/FooTests/testBar
check "test passes the shared package cache dir" contains "$(rec_line 'xcodebuild -')" "-clonedSourcePackagesDirPath $root/packages/myrepo -only-testing:MyAppTests/FooTests/testBar test"
: >"$REC"
run_d build appa --detach
run_d wait appa --timeout 30
check "a detached job passes the shared package cache dir" contains "$(rec_line 'xcodebuild -')" "-clonedSourcePackagesDirPath $root/packages/myrepo"

reset_mac
mkwork oldid
run_d build oldid
stamp=$(stamp_of "$out")
check "an id without state/ID.repo still builds" equals "$rc" 0
check "an id without state/ID.repo gets no package cache flag" lacks "$(rec_line 'xcodebuild -')" "-clonedSourcePackagesDirPath"
check "the log notes that the package cache is not shared" contains "$(cat "$root/results/oldid/$stamp.log")" "package cache is not shared"
check "no packages dir is created without a repo" test ! -e "$root/packages"
: >"$REC"
run_d build oldid --detach
stamp=$(stamp_of "$out")
run_d wait oldid --timeout 30
check "a detached job without state/ID.repo has no flag and a note in the log" equals "$(rec_count -clonedSourcePackagesDirPath)/$(grep -c 'package cache is not shared' "$root/results/oldid/$stamp.log")" 0/1

# clean: the shared cache survives a plain clean, --packages removes it unless another id of the repo is busy
mk_pkg_ids() {
  reset_mac
  mkwork pa
  mkwork pb
  mkwork pc
  run_d build pa
  run_d build pb
  run_d build pc
  mkdir -p "$root/packages/repo-x/checkouts" "$root/packages/repo-y/checkouts"
  echo x >"$root/packages/repo-x/checkouts/f"
  echo repo-x >"$root/state/pa.repo"
  echo repo-x >"$root/state/pb.repo"
  echo repo-y >"$root/state/pc.repo"
}
mk_pkg_ids
run_d clean pa
check "plain clean exits 0" equals "$rc" 0
check "plain clean leaves the shared package cache" test -f "$root/packages/repo-x/checkouts/f"
check "plain clean removes state/ID.repo" test ! -e "$root/state/pa.repo"
check "plain clean prints no packages line" lacks "$out" "PACKAGES"

mk_pkg_ids
run_d clean pa --packages
check "clean --packages exits 0" equals "$rc" 0
check "clean --packages removes the package cache of the repo" test ! -e "$root/packages/repo-x"
check "clean --packages prints both lines" equals "$out" "$(printf 'CLEANED: pa\nCLEANED PACKAGES: repo-x')"
check "clean --packages removes the id's dirs" equals "$(ls -d "$root/work/pa" "$root/derived/pa" "$root/results/pa" "$root"/state/pa.* 2>/dev/null | wc -l | tr -d ' ')" 0
check "clean --packages leaves other repos' caches" test -d "$root/packages/repo-y"
check "clean --packages leaves the other ids" test -d "$root/work/pb" -a -d "$root/work/pc"

mk_pkg_ids
sleep 60 &
holder=$!
bgpids="$bgpids $holder"
mkdir -p "$root/locks/pb.lock"
echo "$holder" >"$root/locks/pb.lock/pid"
run_d clean pa --packages
check "clean --packages refuses while another id of the repo holds a live lock (exit 4)" equals "$rc" 4
check "the refusal names the other id" contains "$err" "'pb'"
check "a refused clean --packages removes nothing" test -f "$root/packages/repo-x/checkouts/f" -a -d "$root/work/pa" -a -f "$root/state/pa.repo" -a -f "$root/state/pa.udid"
check "a refused clean --packages releases its own lock" test ! -e "$root/locks/pa.lock"
rm -rf "$root/locks/pb.lock/pid"
mkdir -p "$root/locks/pb.lock"
run_d clean pa --packages
check "a fresh lock dir without a pid also counts as held" equals "$rc" 4
echo abc >"$root/locks/pb.lock/pid"
run_d clean pa --packages
check "a garbled pid file counts as held (exit 4)" equals "$rc" 4
check "a refused clean --packages with a garbled pid removes nothing" test -f "$root/packages/repo-x/checkouts/f" -a -d "$root/work/pa" -a -f "$root/state/pa.repo"
rm -f "$root/locks/pb.lock/pid"
touch -d '2000-01-01' "$root/locks/pb.lock" 2>/dev/null || touch -t 200001010000 "$root/locks/pb.lock"
run_d clean pa --packages
check "an old lock dir without a pid does not block" equals "$rc/$([ -e "$root/packages/repo-x" ] && echo kept || echo gone)" 0/gone

mk_pkg_ids
mkdir -p "$root/locks/pc.lock"
echo "$holder" >"$root/locks/pc.lock/pid"
run_d clean pa --packages
check "a locked id of a different repo does not block clean --packages" equals "$rc/$([ -e "$root/packages/repo-x" ] && echo kept || echo gone)" 0/gone
check "the other repo's cache is untouched" test -d "$root/packages/repo-y"
kill "$holder" 2>/dev/null || true

mk_pkg_ids
rm -f "$root/state/pa.repo"
run_d clean pa --packages
check "clean --packages without state/ID.repo exits 1" equals "$rc" 1
check "clean --packages without state/ID.repo removes nothing" test -d "$root/packages/repo-x" -a -d "$root/work/pa" -a -f "$root/state/pa.udid"
check "clean --packages without state/ID.repo says why" contains "$err" "no known repo"
run_d clean pa --bogus
check "clean ID --bogus is a usage error" equals "$rc" 2
run_d clean pa --packages extra
check "clean ID --packages extra is a usage error" equals "$rc" 2
check "the usage names --packages" contains "$err" "clean ID [--packages]"

mk_pkg_ids
ssh_d clean pa --packages
check "clean ID --packages works via SSH_ORIGINAL_COMMAND" equals "$rc/$([ -e "$root/packages/repo-x" ] && echo kept || echo gone)/$(printf '%s' "$out" | tail -n 1)" "0/gone/CLEANED PACKAGES: repo-x"

# ---- client: bin/mac-env against a stub ssh that scripts the answers ----
# A subshell with its own HOME, PATH and temp dir, so the sandbox below cannot leak into the sections around it. Its
# totals are handed back through a file.

(
  set +e
  CLIENT=$here/../bin/mac-env
  W=$tmp/client
  DECOY_PID=''
  mkdir -p "$W"
  client_cleanup() {
    local p
    for p in "$(cat "$W/stub/tunnel.stubpid" 2>/dev/null || true)" "$DECOY_PID"; do
      [ -z "$p" ] || kill "$p" 2>/dev/null || true
    done
  }
  trap client_cleanup EXIT

  ok() { passes=$((passes + 1)); }
  bad() { fails=$((fails + 1)); echo "FAIL client: $*"; }
  assert_eq() { if [ "$2" = "$3" ]; then ok; else bad "$1: expected [$2] got [$3]"; fi; }
  assert_contains() { if contains "$3" "$2"; then ok; else bad "$1: [$3] lacks [$2]"; fi; }
  assert_not_contains() { if lacks "$3" "$2"; then ok; else bad "$1: [$3] holds [$2]"; fi; }
  assert_file() { if [ -e "$2" ]; then ok; else bad "$1: missing $2"; fi; }
  assert_ok() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok; else bad "$d"; fi; }
  assert_fails() { local d=$1; shift; if "$@" >/dev/null 2>&1; then bad "$d"; else ok; fi; }
  before_checks=$((passes + fails))

# ---- sandbox: fake HOME, no user git config, stub ssh first on PATH ----
export HOME=$W/home XDG_RUNTIME_DIR=$W/run XDG_CACHE_HOME=$W/cache
cd "$W" || exit 1
mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$W/bin" "$W/stub" "$W/work"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset MAC_ENV_HOST_FALLBACK MAC_ENV_KEY MAC_ENV_TUNNEL_PORTS MAC_ENV_OUT REMOTE_SESSION_HOST REMOTE_SESSION_HOST_FALLBACK
export MAC_ENV_HOST=u@mac
export STUB_DIR=$W/stub

cat >"$W/bin/ssh" <<'STUB'
#!/usr/bin/env bash
d=$STUB_DIR
n=$(( $(cat "$d/n" 2>/dev/null || echo 0) + 1 ))
echo "$n" >"$d/n"
printf '%s\n' "$*" >>"$d/calls"
for a in "$@"; do
  if [ "$a" = -N ]; then
    echo $$ >"$d/tunnel.stubpid"
    while :; do sleep 0.2; done
  fi
done
args=("$@")
cmd=${args[$# - 1]}
host=${args[$# - 2]}
cat >"$d/stdin.$n"
if [ -n "${STUB_DOWN_HOST:-}" ] && case " $STUB_DOWN_HOST " in *" $host "*) true ;; *) false ;; esac; then
  echo "${STUB_DOWN_MSG:-ssh: connect to host x port 22: Connection timed out}" >&2
  exit 255
fi
verb=''
if [ "$cmd" = true ] && [ -f "$d/probe_fail" ] && [ "$(cat "$d/probe_fail")" -gt 0 ]; then
  echo $(($(cat "$d/probe_fail") - 1)) >"$d/probe_fail"
  [ ! -f "$d/sleep.probe" ] || sleep "$(cat "$d/sleep.probe")"
  echo "${STUB_DOWN_MSG:-ssh: connect to host x port 22: Connection timed out}" >&2
  exit 255
fi
case $cmd in
  true) verb=probe ;;
  'umask 077 && mkdir -p ~/.mac-env'*) verb=install ;;
  .mac-env/dispatch.sh*) set -- $cmd; verb=$2 ;;
esac
[ -z "$verb" ] || [ ! -f "$d/out.$verb" ] || cat "$d/out.$verb"
[ -z "$verb" ] || [ ! -f "$d/sleep.$verb" ] || sleep "$(cat "$d/sleep.$verb")"
[ "$verb" != probe ] || [ ! -f "$d/sleep.probe.$host" ] || sleep "$(cat "$d/sleep.probe.$host")"
if [ "$verb" = fetch ]; then
  set -- $cmd
  [ ! -f "$d/tar.$4" ] || cat "$d/tar.$4"
fi
rc=0
rcf=$d/rc.$verb
[ -z "$verb" ] || [ ! -f "$rcf.$host" ] || rcf=$rcf.$host
if [ -n "$verb" ] && [ -f "$rcf" ]; then
  rc=$(head -n 1 "$rcf")
  if [ "$(wc -l <"$rcf")" -gt 1 ]; then tail -n +2 "$rcf" >"$rcf.t"; mv "$rcf.t" "$rcf"; fi
fi
exit "$rc"
STUB
chmod +x "$W/bin/ssh"
export PATH=$W/bin:$PATH

SA="-o ServerAliveInterval=15 -o ServerAliveCountMax=4"
SC="$SA -o ConnectTimeout=15"
SW="-o ConnectTimeout=15 -o ServerAliveInterval=5 -o ServerAliveCountMax=3"
SP="-o ConnectTimeout=4 -o ServerAliveInterval=2 -o ServerAliveCountMax=2"
reset_stub() { rm -rf "$W/stub"; mkdir -p "$W/stub"; }
calls_count() { if [ -f "$W/stub/calls" ]; then wc -l <"$W/stub/calls" | tr -d " "; else echo 0; fi; }
call_line() { sed -n "${1}p" "$W/stub/calls"; }
last_call() { tail -n 1 "$W/stub/calls"; }

OUT='' ERR='' RC=0
run_client() {
  OUT=$("$CLIENT" "$@" 2>"$W/err" </dev/null)
  RC=$?
  ERR=$(cat "$W/err")
}

refuse() {
  local desc=$1 before
  shift
  before=$(calls_count)
  run_client "$@"
  assert_eq "$desc: exit 2" 2 "$RC"
  assert_eq "$desc: no ssh call" "$before" "$(calls_count)"
}

# ---- help ----
run_client --help
assert_eq "help exit" 0 "$RC"
for v in sync build test sim run screenshot status clean install tunnel; do assert_contains "help lists $v" "$v" "$OUT"; done

# ---- validation and injection: nothing reaches ssh ----
reset_stub
long61=$(printf 'a%.0s' $(seq 1 61))
for v in 'a;b' 'a b' '$(id)' '`id`' '-x' 'a..b' 'A' 'a_b' '' "$long61"; do
  refuse "--id [$v]" --id "$v" status
done
for v in 'T;x' 'T x' 'T$(id)' 'T`id`' '..' '-x' 'a/../b' '' 'a|b'; do
  refuse "--only [$v]" --id my-id test --only "$v"
done
for v in 'a;b' 'a b' '$(id)' 'x`id`' '.hid' 'a..b' '-x' '/x' 'a/b' "$long61"; do
  refuse "--name [$v]" --id my-id screenshot --name "$v"
done
for v in 'a;b' '$(id)' 'a b' '' 'x`id`' 'a|b' 'a..b' '-x;y' '-x y' '-$(id)'; do
  refuse "launch arg [$v]" --id my-id run -- "$v"
done
refuse "sim action injection" --id my-id sim 'boot;id'
refuse "sim unknown action" --id my-id sim halt
refuse "sim no action" --id my-id sim
refuse "tunnel unknown action" tunnel sideways
refuse "unknown verb" --id my-id frob
refuse "no verb" --id my-id
refuse "extra arg to status" --id my-id status extra
refuse "--only on build" --id my-id build --only X
refuse "--id without value" --id
refuse "run without --" --id my-id run foo
refuse "unknown option on build" --id my-id build --bogus
refuse "no git repo and no --id" status
for h in 'a;b@h' 'u@h h' '-o@h' 'nohost' 'u@h$(id)' 'u@' '@h' 'u@h`id`'; do
  export MAC_ENV_HOST=$h
  refuse "host [$h]" --id my-id status
done
export MAC_ENV_HOST=u@mac
for h in 'x;y@h' 'u@h h' 'nohost'; do
  export MAC_ENV_HOST_FALLBACK=$h
  refuse "fallback host [$h]" --id my-id status
done
unset MAC_ENV_HOST_FALLBACK
export MAC_ENV_HOST=''
refuse "no host configured" --id my-id status
export MAC_ENV_HOST=u@mac
for p in '70;01' '0' '99999' 'a' '-1'; do
  export MAC_ENV_TUNNEL_PORTS=$p
  refuse "port [$p]" --id my-id status
done
unset MAC_ENV_TUNNEL_PORTS
export MAC_ENV_KEY=/nonexistent/key
refuse "missing key file" --id my-id status
export MAC_ENV_KEY=-x
refuse "key leading dash" --id my-id status
unset MAC_ENV_KEY

# ---- ssh argv with and without MAC_ENV_KEY ----
reset_stub
run_client --id my-app-main status
assert_eq "status exit" 0 "$RC"
assert_eq "argv without key" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh status my-app-main" "$(last_call)"
printf '' >"$W/key"
printf 'ssh-ed25519 AAAATESTKEY comment\n' >"$W/key.pub"
export MAC_ENV_KEY=$W/key
run_client --id my-app-main status
assert_eq "argv with key" "-i $W/key -o IdentitiesOnly=yes -o BatchMode=yes $SC u@mac .mac-env/dispatch.sh status my-app-main" "$(last_call)"
run_client --id my-app-main sim reset
assert_eq "sim argv" "-i $W/key -o IdentitiesOnly=yes -o BatchMode=yes $SC u@mac .mac-env/dispatch.sh sim my-app-main reset" "$(last_call)"
run_client --id my-app-main run -- flag=1 x:y
assert_eq "run argv" "-i $W/key -o IdentitiesOnly=yes -o BatchMode=yes $SC u@mac .mac-env/dispatch.sh run my-app-main -- flag=1 x:y" "$(last_call)"
run_client --id my-app-main run -- -AppleLanguages en -x=1 --
assert_eq "run with dash launch args exit" 0 "$RC"
assert_eq "dash launch args argv" "-i $W/key -o IdentitiesOnly=yes -o BatchMode=yes $SC u@mac .mac-env/dispatch.sh run my-app-main -- -AppleLanguages en -x=1 --" "$(last_call)"
unset MAC_ENV_KEY

# ---- remote exit code is passed through ----
reset_stub
echo 4 >"$W/stub/rc.clean"
run_client --id my-app-main clean
assert_eq "clean passes exit 4" 4 "$RC"

# clean passes --packages to the dispatcher, once and nothing else
reset_stub
run_client --id my-app-main clean --packages
assert_eq "clean --packages exit" 0 "$RC"
assert_eq "clean --packages argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh clean my-app-main --packages" "$(last_call)"
reset_stub
run_client --id my-app-main clean
assert_eq "clean argv has no --packages" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh clean my-app-main" "$(last_call)"
refuse "clean --packages twice" --id my-app-main clean --packages --packages
refuse "clean --bogus" --id my-app-main clean --bogus
refuse "clean extra argument" --id my-app-main clean extra
refuse "clean --packages extra" --id my-app-main clean --packages extra

# ---- host fallback ----
reset_stub
export MAC_ENV_HOST_FALLBACK=u@fallback
STUB_DOWN_HOST=u@mac run_client --id my-app-main status
assert_eq "fallback exit" 0 "$RC"
assert_eq "fallback: primary probed" "-o BatchMode=yes $SP u@mac true" "$(call_line 1)"
assert_eq "fallback: fallback probed" "-o BatchMode=yes $SP u@fallback true" "$(call_line 2)"
assert_eq "fallback: real call on fallback" "-o BatchMode=yes $SC u@fallback .mac-env/dispatch.sh status my-app-main" "$(call_line 3)"
assert_contains "fallback notice" "fallback" "$ERR"

# a probe is answered only by a command that completed: exit 255 moves to the fallback, whatever the message
for msg in 'ssh: Permission denied (publickey).' 'Timeout, server x not responding.'; do
  reset_stub
  STUB_DOWN_HOST=u@mac STUB_DOWN_MSG=$msg run_client --id my-app-main status
  assert_eq "probe 255 [$msg]: the fallback takes over" 0 "$RC"
  assert_eq "probe 255 [$msg]: two probes and the call" 3 "$(calls_count)"
  assert_eq "probe 255 [$msg]: the call goes to the fallback" "-o BatchMode=yes $SC u@fallback .mac-env/dispatch.sh status my-app-main" "$(last_call)"
done
reset_stub
STUB_DOWN_HOST='u@mac u@fallback' STUB_DOWN_MSG='Timeout, server x not responding.' run_client --id my-app-main status
assert_eq "both probes stall: exit 255" 255 "$RC"
assert_contains "both probes stall: the primary text is kept" "u@mac: Timeout, server x not responding." "$ERR"
assert_contains "both probes stall: the fallback text is kept" "u@fallback: Timeout, server x not responding." "$ERR"
reset_stub
echo 2 >"$W/stub/rc.probe.u@mac"
echo 255 >"$W/stub/rc.probe.u@fallback"
run_client --id my-app-main status
assert_contains "probe exit 2 on the primary counts even when the fallback is down" "u@mac .mac-env/dispatch.sh status" "$(last_call)"

reset_stub
run_client --id my-app-main status
assert_eq "reachable primary: probe then call" 2 "$(calls_count)"
assert_eq "reachable primary used" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh status my-app-main" "$(last_call)"

reset_stub
echo 2 >"$W/stub/rc.probe"
run_client --id my-app-main status
assert_contains "probe exit 2 still means reachable" "u@mac .mac-env/dispatch.sh status" "$(last_call)"
unset MAC_ENV_HOST_FALLBACK

reset_stub
unset MAC_ENV_HOST
export REMOTE_SESSION_HOST=r@remote-session REMOTE_SESSION_HOST_FALLBACK=r@rs-fallback
STUB_DOWN_HOST=r@remote-session run_client --id my-app-main status
assert_eq "REMOTE_SESSION_HOST default: fallback used" "-o BatchMode=yes $SC r@rs-fallback .mac-env/dispatch.sh status my-app-main" "$(last_call)"
unset REMOTE_SESSION_HOST REMOTE_SESSION_HOST_FALLBACK
export MAC_ENV_HOST=u@mac

# ---- id derivation ----
export GIT_AUTHOR_NAME=t
mkrepo() {
  rm -rf "$1"
  mkdir -p "$1"
  git -C "$1" init -q -b main
  printf 'one\n' >"$1/a.txt"
  git -C "$1" add a.txt
  git -C "$1" commit -q -m init
}
mkrepo "$W/work/My_App.Repo"
git -C "$W/work/My_App.Repo" checkout -q -b feature/Cool-Thing
reset_stub
(cd "$W/work/My_App.Repo" && "$CLIENT" status </dev/null >/dev/null 2>&1)
assert_contains "id from repo dir and branch" ".mac-env/dispatch.sh status my-app-repo-feature-cool-thing" "$(last_call)"
git -C "$W/work/My_App.Repo" checkout -q --detach
(cd "$W/work/My_App.Repo" && "$CLIENT" status </dev/null >/dev/null 2>&1)
assert_contains "detached id" ".mac-env/dispatch.sh status my-app-repo-detached" "$(last_call)"
git -C "$W/work/My_App.Repo" checkout -q feature/Cool-Thing
(cd "$W/work/My_App.Repo" && "$CLIENT" --id explicit-id status </dev/null >/dev/null 2>&1)
assert_contains "--id overrides" "status explicit-id" "$(last_call)"
mkdir -p "$W/work/My_App.Repo/sub/dir"
(cd "$W/work/My_App.Repo/sub/dir" && "$CLIENT" status </dev/null >/dev/null 2>&1)
assert_contains "id from a subdirectory" "status my-app-repo-feature-cool-thing" "$(last_call)"

longname=$(printf 'abcdefghi-%.0s' 1 2 3 4 5 6 7)
mkrepo "$W/work/$longname"
reset_stub
(cd "$W/work/$longname" && "$CLIENT" status </dev/null >/dev/null 2>&1)
longid=$(last_call | awk '{print $NF}')
[ "${#longid}" -le 60 ] && ok || bad "long id is at most 60 chars: [$longid]"
case $longid in *-) bad "long id has a trailing dash: [$longid]" ;; *) ok ;; esac

# worktree shares REPO, has its own id
git -C "$W/work/My_App.Repo" worktree add -q "$W/work/wt-dir" -b other
reset_stub
(cd "$W/work/wt-dir" && "$CLIENT" sync </dev/null >/dev/null 2>&1)
assert_eq "worktree sync argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh sync wt-dir-other my-app-repo" "$(last_call)"
reset_stub
git -C "$W/work/My_App.Repo" checkout -q feature/Cool-Thing
(cd "$W/work/My_App.Repo" && "$CLIENT" sync </dev/null >/dev/null 2>&1)
assert_eq "main tree sync argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh sync my-app-repo-feature-cool-thing my-app-repo" "$(last_call)"

# ---- install ----
mkdir -p "$W/tree/bin" "$W/tree/mac-env"
cp "$CLIENT" "$W/tree/bin/mac-env"
chmod +x "$W/tree/bin/mac-env"
printf '#!/usr/bin/env bash\necho dispatcher\n' >"$W/tree/mac-env/dispatch.sh"
reset_stub
echo 'MAC_ENV_HOME=/Users/tester' >"$W/stub/out.install"
OUT=$("$W/tree/bin/mac-env" install 2>"$W/err" </dev/null); RC=$?
assert_eq "install without key exit" 0 "$RC"
prefix="-o BatchMode=yes $SC u@mac umask 077 && mkdir -p ~/.mac-env && cat > ~/.mac-env/dispatch.sh.tmp && chmod 700 ~/.mac-env/dispatch.sh.tmp && mv ~/.mac-env/dispatch.sh.tmp ~/.mac-env/dispatch.sh &&"
assert_eq "install without key argv prefix" "$prefix" "$(last_call | cut -c1-"${#prefix}")"
assert_eq "install sends the dispatcher on stdin" "$(cat "$W/tree/mac-env/dispatch.sh")" "$(cat "$W/stub/stdin.1")"
assert_contains "install without key: message" "no restricted key" "$OUT"
assert_not_contains "install without key: no authorized_keys line" "permitlisten" "$OUT"

reset_stub
echo 'MAC_ENV_HOME=/Users/tester' >"$W/stub/out.install"
OUT=$(MAC_ENV_KEY=$W/key MAC_ENV_TUNNEL_PORTS='7001 7002' "$W/tree/bin/mac-env" install 2>"$W/err" </dev/null); RC=$?
assert_eq "install with key exit" 0 "$RC"
assert_not_contains "install never uses the key" "-i" "$(call_line 1 | cut -d' ' -f1)"
assert_not_contains "install never uses IdentitiesOnly" "IdentitiesOnly" "$(call_line 1)"
assert_eq "install makes one ssh call" 1 "$(calls_count)"
assert_contains "authorized_keys line" 'restrict,port-forwarding,permitlisten="127.0.0.1:7001",permitlisten="127.0.0.1:7002",permitopen="127.0.0.1:1",command="/Users/tester/.mac-env/dispatch.sh" ssh-ed25519 AAAATESTKEY comment' "$OUT"
assert_not_contains "no literal \$HOME in the line" '$HOME' "$OUT"

reset_stub
OUT=$(MAC_ENV_KEY=$W/key "$W/tree/bin/mac-env" install 2>"$W/err" </dev/null); RC=$?
assert_eq "install: a Mac that reports no HOME fails with a key" 1 "$RC"

# ---- sync ----
mkrepo "$W/work/proj"
P=$W/work/proj
printf 'two\n' >"$P/b.txt"
printf 'build/\n' >"$P/.gitignore"
git -C "$P" add b.txt .gitignore
git -C "$P" commit -q -m two
mkdir -p "$P/build"
echo x >"$P/build/out.o"
echo changed >>"$P/a.txt"
echo staged >"$P/c.txt"
git -C "$P" add c.txt
echo new >"$P/d.txt"
reset_stub
echo 'SYNCED: abc123' >"$W/stub/out.sync"
snapshot_user_state() {
  git -C "$P" rev-parse HEAD
  git -C "$P" branch -a
  git -C "$P" ls-files -s
  git -C "$P" status --porcelain
  git -C "$P" for-each-ref --format='%(refname)' | grep -v '^refs/mac-env/' || true
}
before=$(snapshot_user_state)
REF=refs/mac-env/proj-main

(cd "$P" && "$CLIENT" sync </dev/null >"$W/out" 2>"$W/err"); RC=$?
assert_eq "first sync exit" 0 "$RC"
assert_contains "first sync prints the remote line" "SYNCED: abc123" "$(cat "$W/out")"
assert_eq "first sync argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh sync proj-main proj" "$(last_call)"
c1=$(git -C "$P" rev-parse -q --verify "$REF^{commit}" || true)
[ -n "$c1" ] && ok || bad "ref $REF exists after a successful sync"
assert_eq "first snapshot has no parent" 1 "$(git -C "$P" rev-list --parents -n 1 "$c1" | wc -w | tr -d ' ')"
files=$(git -C "$P" ls-tree -r --name-only "$c1" | tr '\n' ' ')
assert_eq "snapshot holds tracked, staged, unstaged, untracked; not ignored" ".gitignore a.txt b.txt c.txt d.txt " "$files"
assert_eq "snapshot holds the unstaged edit" "$(printf 'one\nchanged')" "$(git -C "$P" show "$c1:a.txt")"
assert_eq "snapshot author" "mac-env <mac-env@localhost>" "$(git -C "$P" log -1 --format='%an <%ae>' "$c1")"
assert_eq "user state untouched after sync 1" "$before" "$(snapshot_user_state)"
mkdir -p "$W/bare1"
git init -q --bare "$W/bare1"
assert_ok "first bundle verifies in a fresh bare repo" git -C "$W/bare1" bundle verify "$W/stub/stdin.1"
assert_eq "first bundle has no prerequisite" 0 "$(head -c 400 "$W/stub/stdin.1" | grep -a -c '^-[0-9a-f]\{40\}')"
git -C "$W/bare1" fetch -q "$W/stub/stdin.1" "+$REF:$REF"

rm "$P/b.txt"
echo more >"$P/e.txt"
(cd "$P" && "$CLIENT" sync </dev/null >"$W/out" 2>"$W/err"); RC=$?
assert_eq "second sync exit" 0 "$RC"
c2=$(git -C "$P" rev-parse "$REF")
assert_eq "second snapshot parent is the first" "$c1" "$(git -C "$P" rev-parse "$c2^")"
assert_eq "deletion mirrored in the snapshot" ".gitignore a.txt c.txt d.txt e.txt " "$(git -C "$P" ls-tree -r --name-only "$c2" | tr '\n' ' ')"
assert_eq "second bundle has a prerequisite" 1 "$(head -c 400 "$W/stub/stdin.2" | grep -a -c '^-[0-9a-f]\{40\}')"
git init -q --bare "$W/bare2"
assert_fails "incremental bundle needs its prerequisite" git -C "$W/bare2" bundle verify "$W/stub/stdin.2"
assert_ok "incremental bundle verifies where the first snapshot is" git -C "$W/bare1" bundle verify "$W/stub/stdin.2"
assert_eq "user state untouched after sync 2" "$(snapshot_user_state | sed -n '1,2p')" "$(echo "$before" | sed -n '1,2p')"

# no change: a new commit on the same tree, sent incrementally (the bundle never grows with the history)
(cd "$P" && "$CLIENT" sync </dev/null >"$W/out" 2>"$W/err"); RC=$?
assert_eq "no-change sync exit" 0 "$RC"
c2n=$(git -C "$P" rev-parse "$REF")
[ "$c2n" != "$c2" ] && ok || bad "no-change sync makes a new commit"
assert_eq "no-change snapshot keeps the tree" "$(git -C "$P" rev-parse "$c2^{tree}")" "$(git -C "$P" rev-parse "$c2n^{tree}")"
assert_eq "no-change snapshot parent is the last snapshot" "$c2" "$(git -C "$P" rev-parse "$c2n^")"
assert_eq "no-change bundle has a prerequisite" 1 "$(head -c 400 "$W/stub/stdin.3" | grep -a -c '^-[0-9a-f]\{40\}')"
assert_eq "no-change bundle lists one head" 1 "$(git -C "$P" bundle list-heads "$W/stub/stdin.3" | wc -l | tr -d ' ')"
git -C "$W/bare1" fetch -q "$W/stub/stdin.2" "+$REF:$REF"
assert_ok "no-change bundle verifies where the last snapshot is" git -C "$W/bare1" bundle verify "$W/stub/stdin.3"
git -C "$W/bare1" fetch -q "$W/stub/stdin.3" "+$REF:$REF"
assert_eq "no-change bundle adds exactly one commit" 1 "$(git -C "$W/bare1" rev-list --count "$REF" "^$c2")"

# failure: the ref does not move
echo edit1 >>"$P/e.txt"
echo 1 >"$W/stub/rc.sync"
n0=$(calls_count)
(cd "$P" && "$CLIENT" sync </dev/null >"$W/out" 2>"$W/err"); RC=$?
assert_eq "failed sync exit" 1 "$RC"
assert_eq "failed sync keeps the ref" "$c2n" "$(git -C "$P" rev-parse "$REF")"
assert_eq "failed sync: one call" $((n0 + 1)) "$(calls_count)"
rm "$W/stub/rc.sync"
(cd "$P" && "$CLIENT" sync </dev/null >"$W/out" 2>"$W/err"); RC=$?
assert_eq "sync after the failure exit" 0 "$RC"
c3=$(git -C "$P" rev-parse "$REF")
[ "$c3" != "$c2" ] && ok || bad "ref moved after the successful retry"
assert_eq "parent is the last successful snapshot" "$c2n" "$(git -C "$P" rev-parse "$c3^")"

# exit 3: full bundle on the retry
echo edit2 >>"$P/e.txt"
printf '3\n0\n' >"$W/stub/rc.sync"
n0=$(calls_count)
(cd "$P" && "$CLIENT" sync </dev/null >"$W/out" 2>"$W/err"); RC=$?
assert_eq "exit-3 retry exit" 0 "$RC"
assert_eq "exit-3 retry makes two sync calls" $((n0 + 2)) "$(calls_count)"
assert_eq "first attempt is incremental" 1 "$(head -c 400 "$W/stub/stdin.$((n0 + 1))" | grep -a -c '^-[0-9a-f]\{40\}')"
assert_eq "retry bundle is full" 0 "$(head -c 400 "$W/stub/stdin.$((n0 + 2))" | grep -a -c '^-[0-9a-f]\{40\}')"
git init -q --bare "$W/bare4"
assert_ok "retry bundle verifies in a fresh bare repo" git -C "$W/bare4" bundle verify "$W/stub/stdin.$((n0 + 2))"
c4=$(git -C "$P" rev-parse "$REF")
[ "$c4" != "$c3" ] && ok || bad "ref moved after the exit-3 retry"
git init -q --bare "$W/bare5"
git -C "$W/bare5" fetch -q "$W/stub/stdin.$((n0 + 2))" "+$REF:$REF"
assert_eq "retry bundle holds exactly one commit" 1 "$(git -C "$W/bare5" rev-list --count "$REF")"
assert_eq "retry snapshot is parentless" 1 "$(git -C "$P" rev-list --parents -n 1 "$c4" | wc -w | tr -d ' ')"
assert_eq "the ref holds the retried snapshot" "$(git -C "$W/bare5" rev-parse "$REF")" "$c4"
rm "$W/stub/rc.sync"
n0=$(calls_count)
(cd "$P" && "$CLIENT" sync </dev/null >"$W/out" 2>"$W/err"); RC=$?
assert_eq "sync after the exit-3 retry exit" 0 "$RC"
assert_eq "sync after the exit-3 retry makes one call" $((n0 + 1)) "$(calls_count)"
assert_eq "sync after the exit-3 retry has exactly one prerequisite" 1 "$(head -c 400 "$W/stub/stdin.$((n0 + 1))" | grep -a -c '^-[0-9a-f]\{40\}')"

# history cap (lowered through MAC_ENV_HISTORY_MAX): at the cap the chain restarts with a full parentless snapshot
n0=$(calls_count)
count=$(git -C "$P" rev-list --count "$REF")
export MAC_ENV_HISTORY_MAX=$((count + 1))
(cd "$P" && "$CLIENT" sync </dev/null >"$W/out" 2>"$W/err"); RC=$?
assert_eq "below the cap the sync is incremental" "0/1/$((count + 1))" "$RC/$(head -c 400 "$W/stub/stdin.$((n0 + 1))" | grep -a -c '^-[0-9a-f]\{40\}')/$(git -C "$P" rev-list --count "$REF")"
(cd "$P" && "$CLIENT" sync </dev/null >"$W/out" 2>"$W/err"); RC=$?
assert_eq "at the cap the sync exit" 0 "$RC"
assert_eq "at the cap the bundle is full" 0 "$(head -c 400 "$W/stub/stdin.$((n0 + 2))" | grep -a -c '^-[0-9a-f]\{40\}')"
assert_eq "at the cap the snapshot is parentless and the chain is reset" "1/1" "$(git -C "$P" rev-list --parents -n 1 "$REF" | wc -w | tr -d ' ')/$(git -C "$P" rev-list --count "$REF")"
git init -q --bare "$W/bare6"
git -C "$W/bare6" fetch -q "$W/stub/stdin.$((n0 + 2))" "+$REF:$REF"
assert_eq "the capped bundle holds one commit" 1 "$(git -C "$W/bare6" rev-list --count "$REF")"
assert_eq "the capped bundle holds one tree" 1 "$(git -C "$W/bare6" rev-list --objects "$REF" | awk '{print $1}' | while read -r o; do git -C "$W/bare6" cat-file -t "$o"; done | grep -c '^tree$')"
n0=$(calls_count)
(cd "$P" && "$CLIENT" sync </dev/null >"$W/out" 2>"$W/err"); RC=$?
assert_eq "the sync after a capped reset exit" 0 "$RC"
assert_eq "the sync after a capped reset has exactly one prerequisite" 1 "$(head -c 400 "$W/stub/stdin.$((n0 + 1))" | grep -a -c '^-[0-9a-f]\{40\}')"
assert_eq "the chain grows again after the reset" 2 "$(git -C "$P" rev-list --count "$REF")"
old_ref=$(git -C "$P" rev-parse "$REF")
echo 1 >"$W/stub/rc.sync"
(cd "$P" && "$CLIENT" sync </dev/null >"$W/out" 2>"$W/err"); RC=$?
assert_eq "a failed capped sync passes the stub exit" 1 "$RC"
assert_eq "a failed capped sync leaves the ref on the old chain" "$old_ref/2" "$(git -C "$P" rev-parse "$REF")/$(git -C "$P" rev-list --count "$REF")"
rm "$W/stub/rc.sync"
for bad in abc 0 -3 007 1.5 ''; do
  export MAC_ENV_HISTORY_MAX=$bad
  n0=$(calls_count)
  (cd "$P" && "$CLIENT" sync </dev/null >"$W/out" 2>"$W/err"); RC=$?
  assert_eq "MAC_ENV_HISTORY_MAX='$bad' is ignored (incremental, no error)" "0/1/" "$RC/$(head -c 400 "$W/stub/stdin.$((n0 + 1))" | grep -a -c '^-[0-9a-f]\{40\}')/$(cat "$W/err")"
done
unset MAC_ENV_HISTORY_MAX
assert_eq "HEAD untouched at the end" "$(echo "$before" | sed -n '1p')" "$(git -C "$P" rev-parse HEAD)"
assert_eq "no branch added" "" "$(git -C "$P" branch --list | grep -v main || true)"

# ---- pull after build / test / screenshot ----
mk_tar() { # dest relpath content-file-or-dir-name
  local src=$W/tarsrc
  rm -rf "$src"
  mkdir -p "$src/$(dirname "$2")"
  if [ "$3" = dir ]; then
    mkdir -p "$src/$2/Info"
    echo x >"$src/$2/Info/data"
  else
    echo "$3" >"$src/$2"
  fi
  tar -cf "$1" -C "$src" "$2"
}
STAMP=20260101T000000Z-123
export MAC_ENV_OUT=$W/out-dir
reset_stub
mk_tar "$W/stub/tar.log" "$STAMP.log" "full log"
mk_tar "$W/stub/tar.summary" "$STAMP.summary" "summary text"
mk_tar "$W/stub/tar.xcresult" "$STAMP.xcresult" dir
printf 'error: boom\nSTAMP: %s\nLOG: /Users/tester/.mac-env/results/my-id/%s.log\nRESULT: PASS\n' "$STAMP" "$STAMP" >"$W/stub/out.build"
run_client --id my-id build
assert_eq "build exit" 0 "$RC"
assert_contains "build prints the remote output" "RESULT: PASS" "$OUT"
assert_contains "LOCAL log line" "LOCAL: $W/out-dir/my-id/$STAMP/$STAMP.log" "$OUT"
assert_contains "LOCAL summary line" "LOCAL: $W/out-dir/my-id/$STAMP/$STAMP.summary" "$OUT"
assert_not_contains "no xcresult without the flag" "xcresult" "$OUT"
assert_eq "log pulled" "full log" "$(cat "$W/out-dir/my-id/$STAMP/$STAMP.log")"
assert_eq "summary pulled" "summary text" "$(cat "$W/stub/tarsrc/$STAMP.summary" 2>/dev/null || cat "$W/out-dir/my-id/$STAMP/$STAMP.summary")"
assert_eq "build: 1 build + 2 fetch calls" 3 "$(calls_count)"
assert_eq "build argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh build my-id" "$(call_line 1)"
assert_eq "fetch log argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh fetch my-id log $STAMP" "$(call_line 2)"
assert_eq "fetch summary argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh fetch my-id summary $STAMP" "$(call_line 3)"

reset_stub
mk_tar "$W/stub/tar.log" "$STAMP.log" "full log"
mk_tar "$W/stub/tar.summary" "$STAMP.summary" "summary text"
mk_tar "$W/stub/tar.xcresult" "$STAMP.xcresult" dir
printf 'Test Case failed\nSTAMP: %s\nRESULT: FAIL\n' "$STAMP" >"$W/stub/out.test"
echo 1 >"$W/stub/rc.test"
rm -rf "$W/out-dir"
run_client --id my-id test --only 'MyAppTests/FooTests/testBar' --only Other --xcresult
assert_eq "failing test exit is the remote one" 1 "$RC"
assert_eq "test argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh test my-id --only MyAppTests/FooTests/testBar --only Other" "$(call_line 1)"
assert_contains "failure still pulls the log" "LOCAL: $W/out-dir/my-id/$STAMP/$STAMP.log" "$OUT"
assert_contains "xcresult pulled with --xcresult" "LOCAL: $W/out-dir/my-id/$STAMP/$STAMP.xcresult" "$OUT"
assert_file "xcresult content" "$W/out-dir/my-id/$STAMP/$STAMP.xcresult/Info/data"
assert_eq "test: 1 test + 3 fetch calls" 4 "$(calls_count)"

reset_stub
printf 'locked by pid 9\n' >"$W/stub/out.build"
echo 4 >"$W/stub/rc.build"
run_client --id my-id build
assert_eq "locked build exit" 4 "$RC"
assert_eq "locked build pulls nothing" 1 "$(calls_count)"

reset_stub
printf 'STAMP: not-a-stamp/../x\nRESULT: PASS\n' >"$W/stub/out.build"
run_client --id my-id build
assert_eq "malformed STAMP is not fetched" 1 "$(calls_count)"

reset_stub
mk_tar "$W/stub/tar.shot" "shots/home.png" "pngdata"
printf 'SHOT: /Users/tester/.mac-env/results/my-id/shots/home.png\n' >"$W/stub/out.screenshot"
run_client --id my-id screenshot --name home
assert_eq "screenshot exit" 0 "$RC"
assert_eq "screenshot argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh screenshot my-id --name home" "$(call_line 1)"
assert_eq "screenshot fetch argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh fetch my-id shot home" "$(call_line 2)"
localpng=$(printf '%s\n' "$OUT" | sed -n 's/^LOCAL: //p' | head -n 1)
assert_eq "screenshot LOCAL file content" "pngdata" "$(cat "$localpng" 2>/dev/null)"
assert_contains "screenshot lands under the id dir" "$W/out-dir/my-id/" "$localpng"
reset_stub
run_client --id my-id screenshot
assert_eq "screenshot without name argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh screenshot my-id" "$(call_line 1)"
unset MAC_ENV_OUT

# ---- keepalive, detached jobs, wait, cancel ----
export MAC_ENV_OUT=$W/out-dir2
wait_calls() { grep -c 'dispatch.sh wait' "$W/stub/calls" || true; }
fill_pull_stub() {
  mk_tar "$W/stub/tar.log" "$STAMP.log" "full log"
  mk_tar "$W/stub/tar.summary" "$STAMP.summary" "summary text"
  mk_tar "$W/stub/tar.xcresult" "$STAMP.xcresult" dir
}

# every client ssh call carries both keepalive options, the probe and the fetches included
reset_stub
export MAC_ENV_HOST_FALLBACK=u@fallback
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.build"
run_client --id my-id build
assert_eq "keepalive: build exit" 0 "$RC"
assert_eq "keepalive: probe, build and two fetches" 4 "$(calls_count)"
assert_contains "keepalive: the probe has the short ServerAlive values" "-o ServerAliveInterval=2 -o ServerAliveCountMax=2 " "$(call_line 1)"
for i in 2 3 4; do
  assert_contains "keepalive: call $i has ServerAliveInterval" "-o ServerAliveInterval=15 " "$(call_line "$i")"
  assert_contains "keepalive: call $i has ServerAliveCountMax" "-o ServerAliveCountMax=4 " "$(call_line "$i")"
done
reset_stub
run_client --id my-id status
run_client --id my-id sim boot
run_client --id my-id cancel
unset MAC_ENV_HOST_FALLBACK
for i in 2 4 6; do
  assert_contains "keepalive: status, sim, cancel call $i has both options" "-o ServerAliveInterval=15 -o ServerAliveCountMax=4 " "$(call_line "$i")"
done

# detached start: the flag reaches the dispatcher, nothing is pulled
reset_stub
fill_pull_stub
printf 'STAMP: %s\nSTARTED\n' "$STAMP" >"$W/stub/out.build"
run_client --id my-id build --detach
assert_eq "build --detach exit" 0 "$RC"
assert_eq "build --detach argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh build my-id --detach" "$(call_line 1)"
assert_contains "build --detach passes STAMP through" "STAMP: $STAMP" "$OUT"
assert_contains "build --detach passes STARTED through" "STARTED" "$OUT"
assert_not_contains "build --detach prints no LOCAL line" "LOCAL:" "$OUT"
assert_eq "build --detach: no fetch call" 1 "$(calls_count)"
reset_stub
fill_pull_stub
printf 'STAMP: %s\nSTARTED\n' "$STAMP" >"$W/stub/out.test"
run_client --id my-id test --only X --detach
assert_eq "test --detach exit" 0 "$RC"
assert_eq "test --only X --detach argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh test my-id --only X --detach" "$(call_line 1)"
assert_contains "test --detach passes STARTED through" "STARTED" "$OUT"
assert_eq "test --detach: no fetch call" 1 "$(calls_count)"

# wait: still running
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRUNNING: elapsed 12s\nlast log line\n' "$STAMP" >"$W/stub/out.wait"
echo 5 >"$W/stub/rc.wait"
run_client --id my-id wait
assert_eq "wait running exit" 5 "$RC"
assert_contains "wait running passes RUNNING through" "RUNNING: elapsed 12s" "$OUT"
assert_eq "wait running: no fetch call" 1 "$(calls_count)"
assert_eq "wait running: no retry" 1 "$(wait_calls)"

# wait: finished
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
run_client --id my-id wait
assert_eq "wait PASS exit" 0 "$RC"
assert_eq "wait PASS: wait, fetch log, fetch summary" 3 "$(calls_count)"
assert_eq "wait argv" "-o BatchMode=yes $SW u@mac .mac-env/dispatch.sh wait my-id" "$(call_line 1)"
assert_eq "wait PASS fetch log argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh fetch my-id log $STAMP" "$(call_line 2)"
assert_eq "wait PASS fetch summary argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh fetch my-id summary $STAMP" "$(call_line 3)"
assert_contains "wait PASS LOCAL log" "LOCAL: $W/out-dir2/my-id/$STAMP/$STAMP.log" "$OUT"
assert_not_contains "wait PASS: no xcresult without the flag" "xcresult" "$OUT"
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
run_client --id my-id wait --xcresult
assert_eq "wait --xcresult exit" 0 "$RC"
assert_eq "wait --xcresult: wait and three fetches" 4 "$(calls_count)"
assert_eq "wait --xcresult fetch argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh fetch my-id xcresult $STAMP" "$(call_line 4)"
assert_contains "wait --xcresult LOCAL" "LOCAL: $W/out-dir2/my-id/$STAMP/$STAMP.xcresult" "$OUT"
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: FAIL\n' "$STAMP" >"$W/stub/out.wait"
echo 1 >"$W/stub/rc.wait"
run_client --id my-id wait
assert_eq "wait FAIL exit" 1 "$RC"
assert_eq "wait FAIL still fetches log and summary" 3 "$(calls_count)"
assert_contains "wait FAIL LOCAL summary" "LOCAL: $W/out-dir2/my-id/$STAMP/$STAMP.summary" "$OUT"
for reason in cancelled 'job died'; do
  reset_stub
  fill_pull_stub
  printf 'STAMP: %s\nREASON: %s\nRESULT: FAIL\n' "$STAMP" "$reason" >"$W/stub/out.wait"
  echo 1 >"$W/stub/rc.wait"
  run_client --id my-id wait --xcresult
  assert_eq "wait REASON $reason exit" 1 "$RC"
  assert_contains "wait REASON $reason passes through" "REASON: $reason" "$OUT"
  assert_eq "wait REASON $reason: no fetch call" 1 "$(calls_count)"
done

# wait argv: --timeout and --stamp only when given
reset_stub
run_client --id my-id wait --timeout 30
assert_eq "wait --timeout argv" "-o BatchMode=yes $SW u@mac .mac-env/dispatch.sh wait my-id --timeout 30" "$(call_line 1)"
run_client --id my-id wait --stamp "$STAMP"
assert_eq "wait --stamp argv" "-o BatchMode=yes $SW u@mac .mac-env/dispatch.sh wait my-id --stamp $STAMP" "$(call_line 2)"
run_client --id my-id wait --stamp "$STAMP" --timeout 540
assert_eq "wait --stamp --timeout argv" "-o BatchMode=yes $SW u@mac .mac-env/dispatch.sh wait my-id --timeout 540 --stamp $STAMP" "$(call_line 3)"
run_client --id my-id wait --timeout 1
assert_eq "wait --timeout 1 argv" "-o BatchMode=yes $SW u@mac .mac-env/dispatch.sh wait my-id --timeout 1" "$(call_line 4)"

# wait retries once on ssh exit 255
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
printf '255\n0\n' >"$W/stub/rc.wait"
run_client --id my-id wait
assert_eq "wait retry: exit" 0 "$RC"
assert_eq "wait retry: exactly two wait calls" 2 "$(wait_calls)"
assert_eq "wait retry: two waits and two fetches" 4 "$(calls_count)"
rt=$(call_line 2 | sed -n 's/.* --timeout \([0-9]*\)$/\1/p')
assert_eq "wait retry: the retry is the first call plus the rest of the default timeout" y "$([ "$(call_line 2)" = "$(call_line 1) --timeout $rt" ] && [ "$rt" -le 240 ] && [ "$rt" -ge 238 ] && echo y)"
assert_contains "wait retry: notice on stderr" "retrying" "$ERR"
assert_eq "wait retry: fetch log after the retry" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh fetch my-id log $STAMP" "$(call_line 3)"
assert_eq "wait retry: fetch summary after the retry" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh fetch my-id summary $STAMP" "$(call_line 4)"
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
printf '255\n255\n' >"$W/stub/rc.wait"
run_client --id my-id wait
assert_eq "wait 255 twice: exit 255" 255 "$RC"
assert_eq "wait 255 twice: two wait calls and nothing else" 2 "$(calls_count)"
assert_eq "wait 255 twice: both are wait calls" 2 "$(wait_calls)"
assert_contains "wait 255 twice: notice on stderr" "retrying" "$ERR"
# the retry carries the rest of the wait time, never a fresh full timeout
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
printf '255\n0\n' >"$W/stub/rc.wait"
echo 1.2 >"$W/stub/sleep.wait"
run_client --id my-id wait
assert_eq "wait retry after elapsed time: exit" 0 "$RC"
assert_eq "wait retry after elapsed time: two wait calls" 2 "$(wait_calls)"
assert_eq "wait retry after elapsed time: the first call has no timeout" "-o BatchMode=yes $SW u@mac .mac-env/dispatch.sh wait my-id" "$(call_line 1)"
rt=$(call_line 2 | sed -n 's/.* --timeout \([0-9]*\)$/\1/p')
assert_eq "wait retry after elapsed time: the timeout is the rest, below the default" y "$([ -n "$rt" ] && [ "$rt" -lt 240 ] && [ "$rt" -ge 237 ] && echo y)"
reset_stub
fill_pull_stub
printf '255\n0\n' >"$W/stub/rc.wait"
echo 1.2 >"$W/stub/sleep.wait"
run_client --id my-id wait --timeout 100 --stamp "$STAMP"
rt=$(call_line 2 | sed -n 's/.* --timeout \([0-9]*\)\( .*\)\{0,1\}$/\1/p')
assert_eq "wait retry with --timeout: one timeout, the rest of 100" y "$([ -n "$rt" ] && [ "$rt" -lt 100 ] && [ "$rt" -ge 97 ] && echo y)"
assert_eq "wait retry with --timeout: the stamp is kept" 1 "$(call_line 2 | grep -c -- "--stamp $STAMP")"
assert_eq "wait retry with --timeout: --timeout appears once" 1 "$(call_line 2 | grep -o -- '--timeout' | wc -l | tr -d ' ')"
reset_stub
printf '255\n0\n' >"$W/stub/rc.wait"
echo 1.2 >"$W/stub/sleep.wait"
run_client --id my-id wait --timeout 1
assert_eq "wait 255 with the time used up: exit 255" 255 "$RC"
assert_eq "wait 255 with the time used up: no retry" 1 "$(wait_calls)"
assert_not_contains "wait 255 with the time used up: no retry notice" "retrying once" "$ERR"

# no host answered is a connection failure (255), not a build failure
reset_stub
export MAC_ENV_HOST_FALLBACK=u@fallback
STUB_DOWN_HOST='u@mac u@fallback' run_client --id my-id status
assert_eq "both hosts down: exit 255" 255 "$RC"
assert_contains "both hosts down: message" "no host answered" "$ERR"
assert_eq "both hosts down: only the two probes" 2 "$(calls_count)"

# wait retries the probe once, within the wait time budget
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
echo 2 >"$W/stub/probe_fail"
echo 1.2 >"$W/stub/sleep.probe"
run_client --id my-id wait --timeout 100 --stamp "$STAMP"
assert_eq "wait probe retry: exit per the wait call" 0 "$RC"
assert_eq "wait probe retry: one wait call" 1 "$(wait_calls)"
assert_contains "wait probe retry: notice" "probing once more" "$ERR"
rt=$(call_line 4 | sed -n 's/.* --timeout \([0-9]*\)\( .*\)\{0,1\}$/\1/p')
assert_eq "wait probe retry: the wait timeout is reduced" y "$([ -n "$rt" ] && [ "$rt" -lt 100 ] && [ "$rt" -ge 94 ] && echo y)"
reset_stub
fill_pull_stub
echo 4 >"$W/stub/probe_fail"
run_client --id my-id wait
assert_eq "wait probe fails twice: exit 255" 255 "$RC"
assert_eq "wait probe fails twice: four probes, no wait call" 4 "$(calls_count)"
assert_eq "wait probe fails twice: no wait call" 0 "$(wait_calls)"
reset_stub
echo 1 >"$W/stub/probe_fail"
STUB_DOWN_MSG='ssh: Permission denied (publickey).' run_client --id my-id wait
assert_eq "wait probe failure with another message: the fallback is tried" 0 "$RC"
assert_eq "wait probe failure with another message: two probes and the wait" 3 "$(calls_count)"
assert_contains "wait probe failure with another message: the wait runs on the fallback" "u@fallback .mac-env/dispatch.sh wait" "$(last_call)"
reset_stub
STUB_DOWN_HOST='u@mac u@fallback' run_client --id my-id build
assert_eq "non-wait verb, both hosts down: exit 255" 255 "$RC"
assert_eq "non-wait verb, both hosts down: two probes, no retry" 2 "$(calls_count)"
assert_not_contains "non-wait verb, both hosts down: no retry notice" "probing once more" "$ERR"
unset MAC_ENV_HOST_FALLBACK

# wait bounds a silent connection in seconds (5 x 3); other verbs keep 15 x 4, and ssh keeps the first value of an option
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
run_client --id my-id wait
assert_not_contains "wait argv has no 15 keepalive interval" "ServerAliveInterval=15" "$(call_line 1)"
assert_not_contains "wait argv has no 4 keepalive count" "ServerAliveCountMax=4" "$(call_line 1)"
assert_eq "wait argv has exactly one ServerAliveInterval" 1 "$(call_line 1 | grep -o 'ServerAliveInterval=' | wc -l | tr -d ' ')"
assert_contains "the fetches after a wait keep 15 x 4" "$SA" "$(call_line 2)"
assert_not_contains "the fetches after a wait do not use the wait values" "ServerAliveInterval=5" "$(call_line 2)"
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.build"
run_client --id my-id build
assert_not_contains "build argv has no wait keepalive values" "ServerAliveInterval=5" "$(call_line 1)"

# mid-wait switch: the wait call dies with 255 on the primary and the fallback answers
export MAC_ENV_HOST_FALLBACK=u@fallback
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
echo 0 >"$W/stub/rc.probe.u@mac"
echo 255 >"$W/stub/rc.wait.u@mac"
echo 1.2 >"$W/stub/sleep.wait"
run_client --id my-id wait --timeout 100 --stamp "$STAMP"
assert_eq "mid-wait switch: exit is the retry's" 0 "$RC"
assert_eq "mid-wait switch: probe, wait, re-probe, wait, two fetches" 6 "$(calls_count)"
assert_contains "mid-wait switch: the first wait goes to the primary" "u@mac .mac-env/dispatch.sh wait" "$(call_line 2)"
assert_contains "mid-wait switch: the fallback is probed" "u@fallback true" "$(call_line 3)"
assert_contains "mid-wait switch: the retry goes to the fallback" "u@fallback .mac-env/dispatch.sh wait" "$(call_line 4)"
rt=$(call_line 4 | sed -n 's/.* --timeout \([0-9]*\)\( .*\)\{0,1\}$/\1/p')
assert_eq "mid-wait switch: the timeout is the rest of 100" y "$([ -n "$rt" ] && [ "$rt" -lt 100 ] && [ "$rt" -ge 94 ] && echo y)"
assert_eq "mid-wait switch: --timeout appears once" 1 "$(call_line 4 | grep -o -- '--timeout' | wc -l | tr -d ' ')"
assert_contains "mid-wait switch: the retry keeps the wait keepalive values" "-o ServerAliveInterval=5 -o ServerAliveCountMax=3" "$(call_line 4)"
assert_contains "mid-wait switch: the results are pulled from the fallback" "u@fallback .mac-env/dispatch.sh fetch my-id log $STAMP" "$(call_line 5)"
assert_contains "mid-wait switch: notice names both hosts" "the connection to u@mac failed during wait, switching to u@fallback" "$ERR"
assert_eq "mid-wait switch: one retry, two wait calls" 2 "$(wait_calls)"

# the retry's own exit code passes through (5: still running, nothing pulled)
reset_stub
printf 'STAMP: %s\nRUNNING: elapsed 12s\n' "$STAMP" >"$W/stub/out.wait"
echo 255 >"$W/stub/rc.wait.u@mac"
echo 5 >"$W/stub/rc.wait.u@fallback"
run_client --id my-id wait --timeout 100
assert_eq "mid-wait switch: exit 5 passes through" 5 "$RC"
assert_eq "mid-wait switch, exit 5: probe, wait, re-probe, wait, no fetch" 4 "$(calls_count)"

# the primary died and the fallback answers the probe: the retry goes to the fallback, the dead primary is not re-probed
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
printf '255\n0\n' >"$W/stub/rc.wait.u@mac"
run_client --id my-id wait --timeout 100
assert_eq "mid-wait, fallback answers the probe: exit" 0 "$RC"
assert_contains "mid-wait, fallback answers the probe: the fallback is probed" "u@fallback true" "$(call_line 3)"
assert_contains "mid-wait, fallback answers the probe: the retry goes to the fallback" "u@fallback .mac-env/dispatch.sh wait" "$(call_line 4)"
assert_contains "mid-wait, fallback answers the probe: switch notice" "the connection to u@mac failed during wait, switching to u@fallback" "$ERR"
assert_eq "mid-wait, fallback answers the probe: two wait calls" 2 "$(wait_calls)"

# the primary died and the fallback does not answer: the retry stays on the primary
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
printf '255\n0\n' >"$W/stub/rc.wait.u@mac"
echo 255 >"$W/stub/rc.probe.u@fallback"
run_client --id my-id wait --timeout 100
assert_eq "mid-wait, fallback silent: exit" 0 "$RC"
assert_contains "mid-wait, fallback silent: the retry stays on the primary" "u@mac .mac-env/dispatch.sh wait" "$(call_line 4)"
assert_not_contains "mid-wait, fallback silent: no switch notice" "switching" "$ERR"
assert_contains "mid-wait, fallback silent: retry notice" "retrying once" "$ERR"
assert_eq "mid-wait, fallback silent: two wait calls" 2 "$(wait_calls)"

# a dead fallback hands back to a primary that answers again
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
printf '255\n0\n' >"$W/stub/rc.probe.u@mac"
echo 255 >"$W/stub/rc.wait.u@fallback"
run_client --id my-id wait --timeout 100
assert_eq "mid-wait on the fallback: exit" 0 "$RC"
assert_contains "mid-wait on the fallback: the first wait goes to the fallback" "u@fallback .mac-env/dispatch.sh wait" "$(call_line 3)"
assert_contains "mid-wait on the fallback: the primary is re-probed" "u@mac true" "$(call_line 4)"
assert_contains "mid-wait on the fallback: the retry goes to the primary" "u@mac .mac-env/dispatch.sh wait" "$(call_line 5)"
assert_contains "mid-wait on the fallback: notice" "the connection to u@fallback failed during wait, switching to u@mac" "$ERR"

# a dead fallback with a silent primary: retry once on the fallback
reset_stub
printf '255\n255\n' >"$W/stub/rc.probe.u@mac"
printf '255\n255\n' >"$W/stub/rc.wait.u@fallback"
run_client --id my-id wait --timeout 100
assert_eq "mid-wait, both hosts dead: exit 255" 255 "$RC"
assert_eq "mid-wait, both hosts dead: at most one retry" 2 "$(wait_calls)"
assert_not_contains "mid-wait, both hosts dead: no switch notice" "switching" "$ERR"

# no time left: neither a switch retry nor a second wait call
reset_stub
printf '0\n255\n' >"$W/stub/rc.probe.u@mac"
echo 255 >"$W/stub/rc.wait.u@mac"
echo 1.2 >"$W/stub/sleep.wait"
run_client --id my-id wait --timeout 1
assert_eq "mid-wait, budget used up: exit 255" 255 "$RC"
assert_eq "mid-wait, budget used up: one wait call" 1 "$(wait_calls)"
assert_eq "mid-wait, budget used up: no probe after the failed wait" 2 "$(calls_count)"
assert_not_contains "mid-wait, budget used up: no switch notice" "switching" "$ERR"
assert_contains "mid-wait, budget used up: message" "the wait time is used up" "$ERR"

# the probe of the other host takes time: the retry carries what is left after it
reset_stub
fill_pull_stub
printf 'STAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
printf '255\n0\n' >"$W/stub/rc.wait.u@mac"
echo 2 >"$W/stub/sleep.probe.u@fallback"
run_client --id my-id wait --timeout 4 --stamp "$STAMP"
assert_eq "mid-wait, slow probe: exit" 0 "$RC"
rt=$(call_line 4 | sed -n 's/.* --timeout \([0-9]*\)\( .*\)\{0,1\}$/\1/p')
assert_eq "mid-wait, slow probe: the probe time is deducted from the retry timeout" y "$([ -n "$rt" ] && [ "$rt" -lt 4 ] && [ "$rt" -ge 1 ] && echo y)"
# the probe uses the rest of the budget: no retry
reset_stub
printf '255\n0\n' >"$W/stub/rc.wait.u@mac"
echo 3 >"$W/stub/sleep.probe.u@fallback"
run_client --id my-id wait --timeout 2
assert_eq "mid-wait, probe used the budget: exit 255" 255 "$RC"
assert_eq "mid-wait, probe used the budget: one wait call" 1 "$(wait_calls)"
assert_contains "mid-wait, probe used the budget: message" "the wait time is used up" "$ERR"
assert_not_contains "mid-wait, probe used the budget: no retry notice" "retrying once" "$ERR"
unset MAC_ENV_HOST_FALLBACK

# a REASON line before the last STAMP is log text, not a reason
reset_stub
fill_pull_stub
printf 'REASON: from the log\nSTAMP: %s\nRESULT: PASS\n' "$STAMP" >"$W/stub/out.wait"
run_client --id my-id wait
assert_eq "REASON before STAMP: exit" 0 "$RC"
assert_eq "REASON before STAMP: the results are pulled" 3 "$(calls_count)"
reset_stub
fill_pull_stub
printf 'STAMP: %s\nREASON: job died\nRESULT: FAIL\n' "$STAMP" >"$W/stub/out.wait"
echo 1 >"$W/stub/rc.wait"
run_client --id my-id wait
assert_eq "REASON after STAMP: nothing is pulled" 1 "$(calls_count)"

# --xcresult belongs on wait
refuse "build --detach --xcresult" --id my-id build --detach --xcresult
refuse "test --xcresult --detach" --id my-id test --xcresult --detach
assert_contains "detach --xcresult: the message names wait" "pass it to wait" "$ERR"

for v in build 'build --detach' 'test --detach' status cancel; do
  reset_stub
  vb=$(printf '%s' "$v" | cut -d' ' -f1)
  echo 255 >"$W/stub/rc.$vb"
  run_client --id my-id $v
  assert_eq "[$v] 255 exit is passed through" 255 "$RC"
  assert_eq "[$v] 255 is not retried" 1 "$(calls_count)"
  assert_not_contains "[$v] 255 prints no retry notice" "retrying" "$ERR"
done

# validation: nothing reaches ssh
reset_stub
for v in abc 0 541 007 -1 1.5 '' 9999 '5 0'; do
  refuse "wait --timeout [$v]" --id my-id wait --timeout "$v"
done
refuse "wait --timeout without value" --id my-id wait --timeout
refuse "wait --timeout twice" --id my-id wait --timeout 5 --timeout 6
for v in bad '' '20260101T000000Z' '20260101T000000Z-1;id' '../x' '-x'; do
  refuse "wait --stamp [$v]" --id my-id wait --stamp "$v"
done
refuse "wait --stamp without value" --id my-id wait --stamp
refuse "wait --stamp twice" --id my-id wait --stamp "$STAMP" --stamp "$STAMP"
refuse "wait unknown option" --id my-id wait --bogus
refuse "wait extra argument" --id my-id wait extra
refuse "build --detach twice" --id my-id build --detach --detach
refuse "test --detach twice" --id my-id test --detach --detach
refuse "cancel with an argument" --id my-id cancel extra

# cancel
reset_stub
printf 'CANCELLED: %s\n' "$STAMP" >"$W/stub/out.cancel"
run_client --id my-id cancel
assert_eq "cancel exit" 0 "$RC"
assert_eq "cancel argv" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh cancel my-id" "$(call_line 1)"
assert_eq "cancel output passes through" "CANCELLED: $STAMP" "$OUT"
assert_eq "cancel makes one call" 1 "$(calls_count)"
unset MAC_ENV_OUT

# ---- tunnel ----
export MAC_ENV_TUNNEL_PORTS='7001 7002'
reset_stub
tdir=$XDG_RUNTIME_DIR/mac-env-$(id -u)
run_client tunnel status
assert_eq "tunnel status when down" 1 "$RC"
run_client tunnel down
assert_eq "tunnel down when not up is ok" 0 "$RC"

run_client tunnel up
assert_eq "tunnel up exit" 0 "$RC"
assert_eq "port-free 7001 first" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh port-free 7001" "$(call_line 1)"
assert_eq "port-free 7002 second" "-o BatchMode=yes $SC u@mac .mac-env/dispatch.sh port-free 7002" "$(call_line 2)"
assert_eq "tunnel ssh argv" "-N -o ExitOnForwardFailure=yes -o BatchMode=yes $SC -R 127.0.0.1:7001:127.0.0.1:7001 -R 127.0.0.1:7002:127.0.0.1:7002 u@mac" "$(call_line 3)"
assert_file "pid file" "$tdir/tunnel.pid"
mode=$(stat -c %a "$tdir" 2>/dev/null || stat -f %Lp "$tdir")
assert_eq "tunnel dir mode" 700 "$mode"
pid=$(cut -d' ' -f1 "$tdir/tunnel.pid")
assert_ok "tunnel process is alive" kill -0 "$pid"
assert_eq "pid file names the ssh stub" "$pid" "$(cat "$W/stub/tunnel.stubpid")"
assert_eq "the tunnel leads its own process group" "$pid" "$(ps -o pgid= -p "$pid" | tr -d ' ')"

run_client tunnel status
assert_eq "tunnel status when up" 0 "$RC"
assert_contains "status names the pid" "$pid" "$OUT"
n0=$(calls_count)
run_client tunnel up
assert_eq "second tunnel up exit" 0 "$RC"
assert_contains "second tunnel up says so" "already up" "$OUT"
assert_eq "second tunnel up makes no ssh call" "$n0" "$(calls_count)"
assert_eq "same pid after the second up" "$pid" "$(cut -d' ' -f1 "$tdir/tunnel.pid")"

run_client tunnel down
assert_eq "tunnel down exit" 0 "$RC"
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
assert_fails "tunnel process is gone after down" kill -0 "$pid"
[ ! -e "$tdir/tunnel.pid" ] && ok || bad "pid file removed by down"
run_client tunnel down
assert_eq "second down exit" 0 "$RC"

# down must not kill a process that is not our tunnel
sleep 300 &
DECOY_PID=$!
printf '%s 20260101T000000Z\n' "$DECOY_PID" >"$tdir/tunnel.pid"
run_client tunnel down
assert_eq "down with a foreign pid exit" 0 "$RC"
assert_ok "foreign process survives down" kill -0 "$DECOY_PID"
[ ! -e "$tdir/tunnel.pid" ] && ok || bad "stale pid file removed"
run_client tunnel status
assert_eq "foreign pid is not a tunnel" 1 "$RC"
kill "$DECOY_PID" 2>/dev/null
DECOY_PID=''

# a busy port refuses
reset_stub
echo 1 >"$W/stub/rc.port-free"
run_client tunnel up
assert_eq "busy port exit" 1 "$RC"
assert_not_contains "busy port: no tunnel started" "-N" "$(cat "$W/stub/calls")"
[ ! -e "$tdir/tunnel.pid" ] && ok || bad "no pid file for a refused tunnel"

# the key is used for the tunnel and the port checks
reset_stub
export MAC_ENV_KEY=$W/key
run_client tunnel up
assert_eq "keyed tunnel exit" 0 "$RC"
assert_eq "keyed port-free" "-i $W/key -o IdentitiesOnly=yes -o BatchMode=yes $SC u@mac .mac-env/dispatch.sh port-free 7001" "$(call_line 1)"
assert_eq "keyed tunnel argv" "-N -o ExitOnForwardFailure=yes -i $W/key -o IdentitiesOnly=yes -o BatchMode=yes $SC -R 127.0.0.1:7001:127.0.0.1:7001 -R 127.0.0.1:7002:127.0.0.1:7002 u@mac" "$(call_line 3)"
run_client tunnel down
pid=$(cat "$W/stub/tunnel.stubpid")
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
assert_fails "keyed tunnel stopped" kill -0 "$pid"
unset MAC_ENV_KEY

unset MAC_ENV_TUNNEL_PORTS
run_client tunnel up
assert_eq "tunnel up without ports" 2 "$RC"

  echo "$passes $fails" >"$tmp/client.counts"
  echo "client section: $((passes + fails - before_checks)) checks"
)
read -r passes fails <"$tmp/client.counts"

# ---- client end to end: bin/mac-env, a stub ssh, and the real dispatch.sh under the fake HOME ----
# The stub ssh runs the remote command the way sshd does: with a key (-i) the forced command runs
# ~/.mac-env/dispatch.sh with SSH_ORIGINAL_COMMAND set; without one the command words run as argv. stdin goes through
# (and is kept, so a test can read the bundle that was sent). The dispatcher is installed by the real "mac-env install".

(
  set +e
  E=$tmp/e2e
  CLIENT=$here/../bin/mac-env
  mkdir -p "$E/bin" "$E/ssh" "$E/run"
  export E2E_DIR=$E/ssh MAC_HOME_DIR=$HOME XDG_RUNTIME_DIR=$E/run MAC_ENV_OUT=$E/out MAC_ENV_HOST=u@mac
  unset MAC_ENV_HOST_FALLBACK MAC_ENV_KEY MAC_ENV_TUNNEL_PORTS REMOTE_SESSION_HOST REMOTE_SESSION_HOST_FALLBACK

  cat >"$E/bin/ssh" <<'STUB'
#!/usr/bin/env bash
d=$E2E_DIR
n=$(( $(cat "$d/n" 2>/dev/null || echo 0) + 1 ))
echo "$n" >"$d/n"
printf '%s\n' "$*" >>"$d/calls"
keyed=0
pos=()
while [ $# -gt 0 ]; do
  case $1 in
    -i) keyed=1; shift 2 ;;
    -o) shift 2 ;;
    *) pos+=("$1"); shift ;;
  esac
done
cmd=${pos[1]}
cat >"$d/stdin.$n"
export HOME=$MAC_HOME_DIR
cd "$HOME" || exit 255
case $cmd in
  .mac-env/dispatch.sh*)
    if [ "$keyed" = 1 ]; then
      echo key >>"$d/modes"
      SSH_ORIGINAL_COMMAND=$cmd exec "$HOME/.mac-env/dispatch.sh" <"$d/stdin.$n"
    fi
    echo argv >>"$d/modes"
    unset SSH_ORIGINAL_COMMAND
    set -f
    read -r -a words <<<"$cmd"
    exec "${words[@]}" <"$d/stdin.$n"
    ;;
  *)
    echo shell >>"$d/modes"
    exec bash -c "$cmd" <"$d/stdin.$n"
    ;;
esac
STUB
  chmod +x "$E/bin/ssh"
  export PATH=$E/bin:$PATH

  OUT='' ERR='' RC=0
  cl() {
    OUT=$("$CLIENT" "$@" 2>"$E/err" </dev/null)
    RC=$?
    ERR=$(cat "$E/err")
  }
  # raw_ssh [-i] COMMAND: the remote command string sent as is, the way a hostile client could.
  raw_ssh() {
    local key=''
    if [ "$1" = -i ]; then
      key=1
      shift
    fi
    if [ -n "$key" ]; then
      ssh -i "$E/key" -o IdentitiesOnly=yes -o BatchMode=yes u@mac "$1" 2>"$E/err" </dev/null
    else
      ssh -o BatchMode=yes u@mac "$1" 2>"$E/err" </dev/null
    fi
  }
  ssh_calls() { wc -l <"$E/ssh/calls" | tr -d ' '; }
  last_stdin() { echo "$E/ssh/stdin.$(cat "$E/ssh/n")"; }
  stdin_n() { echo "$E/ssh/stdin.$1"; }
  last_mode() { tail -n 1 "$E/ssh/modes"; }
  # Number of prerequisite lines ("-<sha>") in a bundle header.
  prereqs() { head -c 600 "$1" | grep -a -c '^-[0-9a-f]\{40\}' || true; }
  stamp_in() { printf '%s\n' "$1" | sed -n 's/^STAMP: //p'; }
  user_state() {
    git rev-parse HEAD
    git branch -a
    git ls-files -s
    git status --porcelain
    git for-each-ref --format='%(refname)' | grep -v '^refs/mac-env/' || true
  }
  tree_of() { (cd "$1" && find . -type f ! -path './.git/*' | sort | tr '\n' ' '); }

  # ---- install through the stub ----

  reset_mac
  cl install
  check "e2e install exits 0" equals "$RC" 0
  check "install puts the real dispatch.sh on the Mac" equals "$(cmp -s "$dispatch" "$root/dispatch.sh" && echo same)" same
  inst_mode=$(stat -c %a "$root/dispatch.sh" 2>/dev/null || stat -f %Lp "$root/dispatch.sh")
  check "the installed dispatcher is mode 700" equals "$inst_mode" 700
  check "install leaves no temp file" test ! -e "$root/dispatch.sh.tmp"
  check "install without a key says no restricted key is configured" contains "$OUT" "no restricted key"
  check "install ran through the login shell, not the dispatcher" equals "$(last_mode)" shell

  # ---- a repo with every kind of change ----

  R=$E/repo/proj
  mkdir -p "$R/MyApp.xcworkspace" "$R/Sources"
  git init -q -b main "$R"
  cd "$R" || exit 1
  echo data >MyApp.xcworkspace/contents.xcworkspacedata
  printf 'workspace=MyApp.xcworkspace\nscheme=MyApp\n' >.mac-env
  echo one >Sources/a.swift
  echo two >Sources/gone.swift
  echo keep >Sources/keep.swift
  printf 'build/\n*.o\n' >.gitignore
  git add -A
  git commit -q -m init
  echo changed >>Sources/a.swift
  echo staged >Sources/staged.swift
  git add Sources/staged.swift
  echo new >Sources/untracked.swift
  mkdir -p build
  echo x >build/out.o
  echo y >ignored.o
  work=$root/work/proj-main
  before=$(user_state)

  cl sync
  c1=$(git rev-parse -q --verify refs/mac-env/proj-main)
  check "e2e sync exits 0 and prints SYNCED with the snapshot sha" equals "$RC/$OUT" "0/SYNCED: $c1"
  check "sync went through the argv path without a key" equals "$(last_mode)" argv
  check "an unchanged tracked file arrives" equals "$(cat "$work/Sources/keep.swift")" keep
  check "an unstaged change arrives" equals "$(cat "$work/Sources/a.swift")" "$(printf 'one\nchanged')"
  check "a staged new file arrives" equals "$(cat "$work/Sources/staged.swift")" staged
  check "an untracked, not ignored file arrives" equals "$(cat "$work/Sources/untracked.swift")" new
  check "the .mac-env file arrives" test -f "$work/.mac-env"
  check "an ignored directory never reaches work/ID" test ! -e "$work/build"
  check "an ignored file never reaches work/ID" test ! -e "$work/ignored.o"
  check "the first bundle has no prerequisite" equals "$(prereqs "$(last_stdin)")" 0
  check "the first bundle names the id's ref" contains "$(git bundle list-heads "$(last_stdin)")" refs/mac-env/proj-main
  check "the Mac holds the snapshot under the id's ref" equals "$(git --git-dir="$root/repos/proj.git" rev-parse refs/mac-env/proj-main)" "$c1"
  check "the user's HEAD, branches, index and status are unchanged after sync 1" equals "$(user_state)" "$before"

  rm Sources/gone.swift
  rm Sources/untracked.swift
  echo more >Sources/more.swift
  before=$(user_state)
  cl sync
  c2=$(git rev-parse refs/mac-env/proj-main)
  check "the second sync exits 0 with the new sha" equals "$RC/$OUT" "0/SYNCED: $c2"
  check "the snapshot parent is the first snapshot" equals "$(git rev-parse "$c2^")" "$c1"
  check "the second bundle has a prerequisite (incremental)" equals "$(prereqs "$(last_stdin)")" 1
  check "a deletion is mirrored (tracked file)" test ! -e "$work/Sources/gone.swift"
  check "a deletion is mirrored (untracked file)" test ! -e "$work/Sources/untracked.swift"
  check "a new file arrives in the second sync" equals "$(cat "$work/Sources/more.swift")" more
  check "the workdir tree equals the snapshot tree" equals "$(tree_of "$work")" "$(git ls-tree -r --name-only "$c2" | sed 's|^|./|' | sort | tr '\n' ' ')"
  check "the user's state is unchanged after sync 2" equals "$(user_state)" "$before"
  check "ignored files still never reach work/ID" test ! -e "$work/ignored.o"

  cl sync
  c2n=$(git rev-parse refs/mac-env/proj-main)
  check "a sync with no change exits 0 with a new sha" equals "$RC/$OUT" "0/SYNCED: $c2n"
  check "a sync with no change sends an incremental bundle" equals "$(prereqs "$(last_stdin)")" 1
  check "a sync with no change makes a new commit on the same tree" equals "$(git rev-parse "$c2n^")/$(git rev-parse "$c2n^{tree}")" "$c2/$(git rev-parse "$c2^{tree}")"

  # a Mac whose bare repo is gone: exit 3, then the client resends a full bundle
  rm -rf "$root/repos"
  echo again >>Sources/more.swift
  before=$(user_state)
  n0=$(ssh_calls)
  cl sync
  c3=$(git rev-parse refs/mac-env/proj-main)
  check "a cleaned Mac: the sync still succeeds" equals "$RC/$OUT" "0/SYNCED: $c3"
  check "a cleaned Mac: the client made two sync calls" equals "$(ssh_calls)" $((n0 + 2))
  check "a cleaned Mac: the first bundle was incremental" equals "$(prereqs "$(stdin_n $((n0 + 1)))")" 1
  check "a cleaned Mac: the retry bundle is full" equals "$(prereqs "$(stdin_n $((n0 + 2)))")" 0
  rm -rf "$E/fb"
  git init -q --bare "$E/fb"
  git -C "$E/fb" fetch -q "$(stdin_n $((n0 + 2)))" "+refs/mac-env/proj-main:refs/mac-env/proj-main"
  check "a cleaned Mac: the retry bundle holds one commit and no history" equals "$(git -C "$E/fb" rev-list --count refs/mac-env/proj-main)" 1
  check "a cleaned Mac: the client says it sends a full bundle" contains "$ERR" "full bundle"
  check "a cleaned Mac: the ref moved to the new snapshot" equals "$c3" "$(git --git-dir="$root/repos/proj.git" rev-parse refs/mac-env/proj-main)"
  check "a cleaned Mac: the file is up to date" equals "$(cat "$work/Sources/more.swift")" "$(printf 'more\nagain')"
  check "the user's state is unchanged after the retry" equals "$(user_state)" "$before"
  n0=$(ssh_calls)
  cl sync
  c3n=$(git rev-parse refs/mac-env/proj-main)
  check "a sync after the retry exits 0" equals "$RC/$OUT" "0/SYNCED: $c3n"
  check "a sync after the retry makes one call with one prerequisite" equals "$(ssh_calls)/$(prereqs "$(stdin_n $((n0 + 1)))")" "$((n0 + 1))/1"

  # ---- build, test, run, screenshot ----

  cl build
  stamp=$(stamp_in "$OUT")
  check "e2e build passes with exit 0" equals "$RC" 0
  check "build prints RESULT: PASS" contains "$OUT" "RESULT: PASS"
  check "build prints a STAMP line" test -n "$stamp"
  check "build reports the pulled log with a LOCAL line" contains "$OUT" "LOCAL: $E/out/proj-main/$stamp/$stamp.log"
  check "build reports the pulled summary with a LOCAL line" contains "$OUT" "LOCAL: $E/out/proj-main/$stamp/$stamp.summary"
  check "the log is pulled into MAC_ENV_OUT/ID/STAMP" contains "$(cat "$E/out/proj-main/$stamp/$stamp.log")" "** TEST SUCCEEDED **"
  check "the summary is pulled" test -s "$E/out/proj-main/$stamp/$stamp.summary"
  check "no xcresult without --xcresult" lacks "$OUT" "LOCAL: $E/out/proj-main/$stamp/$stamp.xcresult"
  check "no xcresult directory without --xcresult" test ! -e "$E/out/proj-main/$stamp/$stamp.xcresult"
  check "build ran xcodebuild in the synced workdir" equals "$(rec_line xcodebuild-cwd)" "xcodebuild-cwd $work"
  check "build used build-for-testing" contains "$(rec_line 'xcodebuild -')" " build-for-testing"

  cl build --xcresult
  stamp=$(stamp_in "$OUT")
  check "build --xcresult exits 0" equals "$RC" 0
  check "--xcresult adds a LOCAL line" contains "$OUT" "LOCAL: $E/out/proj-main/$stamp/$stamp.xcresult"
  check "--xcresult pulls the bundle" test -f "$E/out/proj-main/$stamp/$stamp.xcresult/Info.plist"

  : >"$REC"
  cl test --only MyAppTests/testX
  stamp=$(stamp_in "$OUT")
  check "e2e test passes with exit 0" equals "$RC" 0
  check "test prints RESULT: PASS as the remote's last line" contains "$OUT" "RESULT: PASS"
  check "test passes the --only filter to xcodebuild" contains "$(rec_line 'xcodebuild -')" "-only-testing:MyAppTests/testX"
  check "test pulls the log" test -f "$E/out/proj-main/$stamp/$stamp.log"

  export XB_MODE=fail
  cl test --only MyAppTests/testX
  stamp=$(stamp_in "$OUT")
  check "a failing test exits 1" equals "$RC" 1
  check "a failing test prints RESULT: FAIL" contains "$OUT" "RESULT: FAIL"
  check "a failing test still pulls the log" contains "$(cat "$E/out/proj-main/$stamp/$stamp.log")" "error: cannot find"
  check "a failing test pulls the summary with the error line" contains "$(cat "$E/out/proj-main/$stamp/$stamp.summary")" "error: cannot find"
  cl build
  check "a failing build exits 1" equals "$RC" 1
  XB_MODE=pass
  export XB_MODE

  mkdir -p "$root/derived/proj-main/Build/Products/Debug-iphonesimulator/MyApp.app"
  echo plist >"$root/derived/proj-main/Build/Products/Debug-iphonesimulator/MyApp.app/Info.plist"
  : >"$REC"
  cl run -- -AppleLanguages en
  check "run with a launch arg that starts with a dash exits 0" equals "$RC" 0
  check "run prints the bundle id" contains "$OUT" "BUNDLE_ID: com.example.MyApp"
  check "the launch args reach simctl launch after the bundle id" contains "$(rec_line 'simctl launch')" "com.example.MyApp -AppleLanguages en"
  check "the e2e run waited for the boot" equals "$(rec_count 'simctl bootstatus')" 1
  cl run -- -AppleLocale en_US
  check "run with an underscore launch arg exits 0 end to end" equals "$RC" 0
  cl run -- =x
  check "run with a leading = launch arg is refused by the client" equals "$RC" 2
  : >"$REC"
  cl test --only MyAppTests/LoginTests/test_login_fails
  check "test with an underscore identifier passes end to end" equals "$RC" 0
  check "the underscore identifier reaches xcodebuild" contains "$(rec_line 'xcodebuild -')" "-only-testing:MyAppTests/LoginTests/test_login_fails"

  cl screenshot --name home
  shotlocal=$(printf '%s\n' "$OUT" | sed -n 's/^LOCAL: //p' | head -n 1)
  check "e2e screenshot exits 0" equals "$RC" 0
  check "screenshot prints SHOT" contains "$OUT" "SHOT: $root/results/proj-main/shots/home.png"
  check "the png is pulled under MAC_ENV_OUT/ID" contains "$shotlocal" "$E/out/proj-main/"
  check "the pulled png ends in shots/home.png" contains "$shotlocal" "/shots/home.png"
  check "the pulled png has the content" equals "$(cat "$shotlocal")" png

  cl status
  check "status through the stub reports the workdir" contains "$OUT" "WORKDIR: yes"

  # ---- fetch never leaves results/ID, even sent raw ----

  echo secret >"$root/secret.txt"
  mkdir -p "$root/results/proj-main/shots"
  ln -s "$root/secret.txt" "$root/results/proj-main/shots/link.png"
  for hostile in 'shot ../../../secret.txt' 'shot a/../../x' 'shot ..' 'shot /etc/passwd' 'shot .hidden' 'log ../../secret.txt' \
    'log 20250101T000000Z-1/../../secret.txt' 'summary ../secret.txt' 'xcresult ../../secret.txt' 'log secret.txt'; do
    raw_out=$(raw_ssh "$(printf '.mac-env/dispatch.sh fetch proj-main %s' "$hostile")")
    raw_rc=$?
    check "raw fetch '$hostile' is refused (argv path)" equals "$raw_rc/$raw_out" "2/"
  done
  : >"$E/ssh/modes"
  : >"$E/key"
  for hostile in 'shot ../../../secret.txt' 'shot a/../../x' 'log ../../secret.txt' 'log 20250101T000000Z-1/../../secret.txt'; do
    raw_out=$(raw_ssh -i "$(printf '.mac-env/dispatch.sh fetch proj-main %s' "$hostile")")
    raw_rc=$?
    check "raw fetch '$hostile' is refused (forced-command path)" equals "$raw_rc/$raw_out" "2/"
  done
  check "the forced-command path was used for those" equals "$(sort -u "$E/ssh/modes")" key
  raw_out=$(raw_ssh '.mac-env/dispatch.sh fetch proj-main shot link')
  check "a symlink inside results never exposes the file it points to" lacks "$raw_out" secret

  # ---- clean ----

  before=$(user_state)
  cl clean
  check "e2e clean exits 0" equals "$RC" 0
  check "clean removes the workdir" test ! -e "$work"
  check "clean removes the id's state" equals "$(ls "$root/state" | grep -c '^proj-main\.' || true)" 0
  check "clean removes the id's results" test ! -e "$root/results/proj-main"
  cl sync
  check "a sync after clean exits 0" equals "$RC" 0
  check "a sync after clean repopulates the workdir" equals "$(cat "$work/Sources/keep.swift")" keep
  check "a sync after clean restores the whole tree" equals "$(tree_of "$work")" "$(git ls-tree -r --name-only refs/mac-env/proj-main | sed 's|^|./|' | sort | tr '\n' ' ')"
  check "the user's state is unchanged at the end" equals "$(user_state)" "$before"

  # ---- the same flow with MAC_ENV_KEY (the forced command carries the command in SSH_ORIGINAL_COMMAND) ----

  echo 'ssh-ed25519 AAAATESTKEY comment' >"$E/key.pub"
  export MAC_ENV_KEY=$E/key MAC_ENV_TUNNEL_PORTS=7001
  cl install
  check "keyed install exits 0" equals "$RC" 0
  check "keyed install does not use the key" equals "$(last_mode)" shell
  check "keyed install prints the authorized_keys line with the Mac's absolute HOME" contains "$OUT" \
    "restrict,port-forwarding,permitlisten=\"127.0.0.1:7001\",permitopen=\"127.0.0.1:1\",command=\"$HOME/.mac-env/dispatch.sh\" ssh-ed25519 AAAATESTKEY comment"
  unset MAC_ENV_TUNNEL_PORTS

  : >"$E/ssh/modes"
  echo more2 >>Sources/more.swift
  cl --id keyid sync
  ck=$(git rev-parse refs/mac-env/keyid)
  check "keyed sync exits 0" equals "$RC/$OUT" "0/SYNCED: $ck"
  check "keyed sync used the forced command" equals "$(last_mode)" key
  check "keyed sync reaches the workdir of its id" equals "$(cat "$root/work/keyid/Sources/more.swift")" "$(printf 'more\nagain\nmore2')"
  check "keyed sync shares the bare repo" equals "$(ls "$root/repos")" proj.git
  echo even-more >>Sources/more.swift
  cl --id keyid sync
  check "keyed second sync is incremental" equals "$RC/$(prereqs "$(last_stdin)")" "0/1"
  cl --id keyid build
  stamp=$(stamp_in "$OUT")
  check "keyed build passes" equals "$RC" 0
  check "keyed build pulls the log through the forced command" contains "$(cat "$E/out/keyid/$stamp/$stamp.log")" "** TEST SUCCEEDED **"
  cl --id keyid test --only MyAppTests/testX
  check "keyed test passes" equals "$RC" 0
  cl --id keyid screenshot --name keyed
  shotlocal=$(printf '%s\n' "$OUT" | sed -n 's/^LOCAL: //p' | head -n 1)
  check "keyed screenshot pulls the png" equals "$RC/$(cat "$shotlocal")" "0/png"
  check "every keyed call used the forced command" equals "$(sort -u "$E/ssh/modes")" key
  cl --id keyid clean
  check "keyed clean exits 0" equals "$RC" 0
  unset MAC_ENV_KEY

  echo "$passes $fails" >"$tmp/e2e.counts"
)
read -r passes fails <"$tmp/e2e.counts"

# ---- detached jobs: build --detach, wait, cancel, status ----

jp_of() { awk '{print $2}' "$root/state/$1.job"; }
reg_job() { bgpids="$bgpids $(jp_of "$1")"; }
gone() {
  local i=0
  while [ -e "$1" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ ! -e "$1" ]
}
pgid_of() { ps -o pgid= -p "$1" | tr -d ' '; }

# a detached build returns at once; the job leads its own group and holds the lock
reset_mac
mkwork dj
XB_MODE=gate
t0=$(date +%s)
run_d build dj --detach
t1=$(date +%s)
stamp=$(stamp_of "$out")
check "detach: returns within 3 s while the build runs on" test "$((t1 - t0))" -lt 3
check "detach: exit 0 and exactly STAMP then STARTED" equals "$rc/$out" "0/$(printf 'STAMP: %s\nSTARTED' "$stamp")"
jp=$(jp_of dj)
reg_job dj
check "detach: the job state file holds STAMP PID START_EPOCH" test -n "$(grep -E "^$stamp $jp [0-9]+$" "$root/state/dj.job" || true)"
check "detach: the lock pid is the job pid" equals "$(cat "$root/locks/dj.lock/pid")" "$jp"
check "detach: the job is alive and is not the dispatcher (the stamp carries the dispatcher pid)" equals "$(kill -0 "$jp" && echo alive)/$([ "${stamp##*-}" != "$jp" ] && echo y)" alive/y
check "detach: the job leads its own process group" equals "$(pgid_of "$jp")" "$jp"
check "detach: xcodebuild started" wait_for "$XB_PID_FILE"
check "detach: the stand-in is in the job's group (no group of its own)" equals "$(pgid_of "$(cat "$XB_PID_FILE")")" "$jp"
check "detach: the log has output" contains "$(cat "$root/results/dj/$stamp.log")" "compiling line 1"
size1=$(size_of "$root/results/dj/$stamp.log")
sleep 1.5
check "detach: the log grows while the build runs" test "$(size_of "$root/results/dj/$stamp.log")" -gt "$size1"
check "detach: no marker, no summary yet" test ! -e "$root/results/dj/$stamp.done" -a ! -e "$root/results/dj/$stamp.summary"
run_d status dj
check "detach: status shows the running job and the lock" equals "$(contains "$out" "JOB: $stamp running pid $jp elapsed" && contains "$out" "LOCK: $jp" && echo y)" y
run_d clean dj
check "detach: clean is refused while the job runs (exit 4)" equals "$rc/$(contains "$err" "locked by pid $jp" && echo y)" 4/y
run_d sync dj somerepo
check "detach: sync is refused while the job runs (exit 4)" equals "$rc" 4
run_d build dj
check "detach: a second build is refused while the job runs (exit 4)" equals "$rc" 4
run_d build dj --detach
check "detach: a second detached build is refused (exit 4)" equals "$rc" 4
run_d wait dj --timeout 1
check "wait: a running job gives exit 5" equals "$rc" 5
check "wait: prints STAMP, RUNNING with the elapsed time, then the last log lines" equals "$(printf '%s\n' "$out" | head -n 2 | sed -E 's/[0-9]+s$/Ns/')" "$(printf 'STAMP: %s\nRUNNING: elapsed Ns' "$stamp")"
check "wait: the log tail follows RUNNING" contains "$(printf '%s\n' "$out" | tail -n +3)" "progress"
check "wait: a timeout is not a failure of the job (nothing finished)" test ! -e "$root/results/dj/$stamp.done"
touch "$XB_GATE"
check "detach: the marker appears" wait_for "$root/results/dj/$stamp.done"
check "detach: the marker holds the exit status" equals "$(cat "$root/results/dj/$stamp.done")" 0
check "detach: the summary and the result bundle exist with the marker" test -f "$root/results/dj/$stamp.summary" -a -d "$root/results/dj/$stamp.xcresult"
check "detach: state/ID.last is updated" equals "$(cat "$root/state/dj.last")" "$stamp PASS"
check "detach: the lock is released at the end" gone "$root/locks/dj.lock"
check "detach: the job process ended" dead "$jp"
check "detach: no marker temp file is left" equals "$(ls -A "$root/results/dj" | grep -c 'tmp' || true)" 0
run_d wait dj
check "wait: a finished job gives exit 0 and RESULT: PASS" equals "$rc/$(last_line "$out")" "0/RESULT: PASS"
check "wait: prints the same trailer as a foreground run" equals "$(printf '%s\n' "$out" | tail -n 5)" \
  "$(printf 'STAMP: %s\nLOG: %s\nSUMMARY: %s\nXCRESULT: %s\nRESULT: PASS' "$stamp" "$root/results/dj/$stamp.log" "$root/results/dj/$stamp.summary" "$root/results/dj/$stamp.xcresult")"
check "wait: prints the summary contents first" contains "$out" "** TEST SUCCEEDED **"
run_d wait dj --timeout 540 --stamp "$stamp"
check "wait: --timeout 540 and --stamp are accepted, in any order" equals "$rc/$(last_line "$out")" "0/RESULT: PASS"
run_d wait dj --stamp "$stamp" --timeout 5
check "wait: --stamp before --timeout" equals "$rc" 0
run_d status dj
check "status: a finished job shows its status" contains "$out" "JOB: $stamp finished 0"
run_d cancel dj
check "cancel: nothing running after the job ended" equals "$rc/$out" "0/CANCEL: nothing running"
run_d clean dj
check "clean works again once the job ended" equals "$rc" 0

# a failing job
reset_mac
mkwork dj
XB_MODE=gatefail
touch "$XB_GATE"
run_d build dj --detach
stamp=$(stamp_of "$out")
reg_job dj
check "fail: the marker appears" wait_for "$root/results/dj/$stamp.done"
check "fail: marker content is the exit status" equals "$(cat "$root/results/dj/$stamp.done")" 65
run_d wait dj --timeout 30
check "fail: wait gives exit 1 and RESULT: FAIL" equals "$rc/$(last_line "$out")" "1/RESULT: FAIL"
check "fail: wait prints the error lines" contains "$out" "error: boom"
check "fail: state/ID.last records FAIL" equals "$(cat "$root/state/dj.last")" "$stamp FAIL"
run_d status dj
check "fail: status shows the failed status" contains "$out" "JOB: $stamp finished 65"

# a detached test passes its -only-testing flags
reset_mac
mkwork dj
XB_MODE=pass
run_d test dj --only MyAppTests/testA --detach --only Other
stamp=$(stamp_of "$out")
reg_job dj
check "detach test: --detach between --only pairs is accepted" equals "$rc/$(last_line "$out")" "0/STARTED"
check "detach test: the job finishes" wait_for "$root/results/dj/$stamp.done"
check "detach test: xcodebuild argv" contains "$(rec_line 'xcodebuild -')" "-only-testing:MyAppTests/testA -only-testing:Other test"
run_d test dj --detach --detach
check "detach test: a second --detach is a usage error" equals "$rc" 2
run_d build dj --detach --detach
check "detach build: a second --detach is a usage error" equals "$rc" 2
run_d build dj --nope
check "detach build: another flag is a usage error" equals "$rc" 2

# wait validation
reset_mac
mkwork dj
for bad in abc 0 541 1.5 -1 '' 00000 99999; do
  set +e
  out=$(bash "$dispatch" wait dj --timeout "$bad" 2>"$tmp/err" </dev/null)
  rc=$?
  set -e
  check "wait: --timeout '$bad' is a usage error" equals "$rc" 2
done
run_d wait dj --timeout
check "wait: --timeout without a value is a usage error" equals "$rc" 2
run_d wait dj --timeout 5 --timeout 6
check "wait: a repeated --timeout is a usage error" equals "$rc" 2
run_d wait dj --stamp nonsense
check "wait: an invalid stamp is a usage error" equals "$rc" 2
run_d wait dj --bogus 5
check "wait: an unknown flag is a usage error" equals "$rc" 2
run_d wait 'bad id'
check "wait: an invalid id is a usage error" equals "$rc" 2
before=$(snapshot)
run_d wait dj
check "wait: no job at all gives exit 1 and a message" equals "$rc/$err" "1/mac-env: no detached job for 'dj'"
run_d wait dj --stamp 20250101T000000Z-1
check "wait: an unknown stamp gives exit 1" equals "$rc/$(contains "$err" "no detached job for 'dj'" && echo y)" 1/y
check "wait: read-only, nothing changed under ~/.mac-env" equals "$(snapshot)" "$before"

# a wait that dies does not stop the job
reset_mac
mkwork dj
XB_MODE=gate
run_d build dj --detach
stamp=$(stamp_of "$out")
jp=$(jp_of dj)
reg_job dj
bash "$dispatch" wait dj --timeout 60 >"$tmp/wait.out" 2>&1 </dev/null &
wpid=$!
bgpids="$bgpids $wpid"
sleep 1
kill -TERM "$wpid"
set +e
wait "$wpid"
set -e
check "killed wait: the job keeps running" kill -0 "$jp"
check "killed wait: the lock is still held by the job" equals "$(cat "$root/locks/dj.lock/pid")" "$jp"
touch "$XB_GATE"
run_d wait dj --timeout 30
check "killed wait: a second wait still gets the result" equals "$rc/$(last_line "$out")" "0/RESULT: PASS"

# cancel kills the job and its helper processes and leaves the lock free
reset_mac
mkwork dj
mkwork other
XB_MODE=gate
XB_PID_FILE=$tmp/dj.xpid XB_CHILD_FILE=$tmp/dj.child run_d build dj --detach
stamp=$(stamp_of "$out")
jp=$(jp_of dj)
reg_job dj
XB_PID_FILE=$tmp/other.xpid XB_CHILD_FILE=$tmp/other.child run_d build other --detach
ostamp=$(stamp_of "$out")
ojp=$(jp_of other)
reg_job other
check "cancel: both stand-ins started" wait_for "$tmp/other.child"
check "cancel: the first stand-in started" wait_for "$tmp/dj.child"
xpid=$(cat "$tmp/dj.xpid")
gpid=$(cat "$tmp/dj.child")
run_d cancel dj
check "cancel: prints CANCELLED with the stamp, exit 0" equals "$rc/$out" "0/CANCELLED: $stamp"
check "cancel: the job is gone" dead "$jp"
check "cancel: the xcodebuild stand-in is gone" dead "$xpid"
check "cancel: its helper process is gone" dead "$gpid"
check "cancel: the marker says cancelled" equals "$(cat "$root/results/dj/$stamp.done")" cancelled
check "cancel: the lock is free" test ! -e "$root/locks/dj.lock"
run_d wait dj
check "cancel: wait prints REASON: cancelled, exit 1" equals "$rc/$out" "1/$(printf 'STAMP: %s\nREASON: cancelled\nRESULT: FAIL' "$stamp")"
run_d status dj
check "cancel: status shows finished cancelled" contains "$out" "JOB: $stamp finished cancelled"
run_d cancel dj
check "cancel: a second cancel is idempotent" equals "$rc/$out" "0/CANCEL: nothing running"
check "cancel on id A leaves the job of id B running" equals "$(kill -0 "$ojp" && echo alive)/$(cat "$root/locks/other.lock/pid")" "alive/$ojp"
check "cancel on id A leaves the stand-in of id B alive" kill -0 "$(cat "$tmp/other.child")"
check "cancel on id A writes no marker for id B" test ! -e "$root/results/other/$ostamp.done"
run_d cancel never-ran
check "cancel: an id that never ran has nothing to cancel" equals "$rc/$out" "0/CANCEL: nothing running"
# a state file naming a live process that is not a job of this id is never killed
sleep 60 &
victim=$!
bgpids="$bgpids $victim"
printf '%s %s %s\n' 20250101T000000Z-1 "$victim" "$(date +%s)" >"$root/state/never-ran.job"
mkdir -p "$root/locks/never-ran.lock"
echo "$victim" >"$root/locks/never-ran.lock/pid"
run_d cancel never-ran
check "cancel: a pid that is not a job of this id is not killed" equals "$rc/$out/$(kill -0 "$victim" && echo alive)" "0/CANCEL: nothing running/alive"
run_d wait never-ran --timeout 1
check "wait: a job file whose pid is not a job of this id reads as died" equals "$rc/$(contains "$out" 'REASON: job died' && echo y)" 1/y
# the job file of A names the pid of B's job: A's cancel does not touch B
printf '%s %s %s\n' 20250101T000001Z-2 "$ojp" "$(date +%s)" >"$root/state/dj.job"
run_d cancel dj
check "cancel: the pid must match the lock of A, so the job of B is not killed" equals "$rc/$out/$(kill -0 "$ojp" && echo alive)" "0/CANCEL: nothing running/alive"
touch "$XB_GATE"
run_d wait other --timeout 30
check "cancel: the job of B still finishes with PASS" equals "$rc/$(last_line "$out")" "0/RESULT: PASS"

# a job killed with KILL leaves no marker
reset_mac
mkwork dj
XB_MODE=gate
run_d build dj --detach
stamp=$(stamp_of "$out")
jp=$(jp_of dj)
reg_job dj
check "kill: the stand-in started" wait_for "$XB_PID_FILE"
kill -KILL -- "-$jp"
sleep 0.3
run_d wait dj --timeout 30
check "kill: wait prints REASON: job died, exit 1" equals "$rc/$out" "1/$(printf 'STAMP: %s\nREASON: job died\nRESULT: FAIL' "$stamp")"
check "kill: there is no marker" test ! -e "$root/results/dj/$stamp.done"
run_d status dj
check "kill: status shows died" contains "$out" "JOB: $stamp finished died"
check "kill: the stale lock shows as none" contains "$out" "LOCK: none"
XB_MODE=pass
run_d build dj
check "kill: a new build reaps the stale lock and passes" equals "$rc" 0

# forced-command path
reset_mac
mkwork dj
XB_MODE=gate
touch "$XB_GATE"
ssh_d __job dj build-for-testing 20250101T000000Z-1
check "forced command: the internal verb is refused (exit 2)" equals "$rc/$(contains "$err" 'unknown verb' && echo y)" 2/y
check "forced command: the refused verb started nothing" test ! -e "$root/locks/dj.lock" -a ! -e "$root/state/dj.job"
run_d __job dj bogus 20250101T000000Z-1
check "internal verb: an unknown action is refused (exit 2)" equals "$rc" 2
run_d __job dj build-for-testing notastamp
check "internal verb: an invalid stamp is refused (exit 2)" equals "$rc" 2
run_d __job 'bad id' build-for-testing 20250101T000000Z-1
check "internal verb: an invalid id is refused (exit 2)" equals "$rc" 2
run_d __job dj build-for-testing 20250101T000000Z-1 --only 'a;b'
check "internal verb: an invalid test identifier is refused (exit 2)" equals "$rc" 2
ssh_d build dj --detach
stamp=$(stamp_of "$out")
reg_job dj
check "forced command: build --detach works and the job runs without the command string" equals "$rc/$(last_line "$out")" "0/STARTED"
ssh_d wait dj --timeout 30
check "forced command: wait returns the result" equals "$rc/$(last_line "$out")" "0/RESULT: PASS"
ssh_d status dj
check "forced command: status shows the job" contains "$out" "JOB: $stamp finished 0"
rm -f "$XB_GATE"
ssh_d test dj --only MyAppTests/testA --detach
stamp=$(stamp_of "$out")
reg_job dj
check "forced command: test --detach works" equals "$rc/$(last_line "$out")" "0/STARTED"
ssh_d cancel dj
check "forced command: cancel works" equals "$rc/$out" "0/CANCELLED: $stamp"
ssh_d wait dj --timeout 5 --stamp "$stamp"
check "forced command: wait --stamp works" equals "$rc/$(last_line "$out")" "1/RESULT: FAIL"
ssh_d wait dj --timeout 0
check "forced command: a bad timeout is refused" equals "$rc" 2

# caffeinate: absent, then a recording stub on PATH
reset_mac
mkwork dj
XB_MODE=pass
run_d build dj
check "caffeinate absent: a foreground build runs xcodebuild directly" equals "$(rec_count caffeinate)/$rc" 0/0
run_d build dj --detach
stamp=$(stamp_of "$out")
reg_job dj
wait_for "$root/results/dj/$stamp.done" || true
check "caffeinate absent: a detached build runs without it" equals "$(rec_count caffeinate)/$(cat "$root/results/dj/$stamp.done")" 0/0
mkdir -p "$tmp/cafe"
cat >"$tmp/cafe/caffeinate" <<'EOF'
#!/bin/sh
echo "caffeinate $*" >>"$REC"
[ "$1" = -i ] && shift
if [ "$1" = -w ]; then
  while kill -0 "$2" 2>/dev/null; do sleep 0.2; done
  exit 0
fi
exec "$@"
EOF
chmod +x "$tmp/cafe/caffeinate"
oldpath=$PATH
PATH=$tmp/cafe:$PATH
: >"$REC"
run_d build dj
stamp=$(stamp_of "$out")
check "caffeinate present: a foreground build does not wrap xcodebuild" equals "$rc/$(rec_count 'caffeinate -i xcodebuild')" 0/0
check "caffeinate present: a foreground build starts caffeinate -i -w on the dispatcher pid" equals "$(rec_line 'caffeinate -i -w')" "caffeinate -i -w ${stamp##*-}"
check "caffeinate present: xcodebuild ran once with its flags" equals "$(rec_count 'xcodebuild -workspace MyApp.xcworkspace -scheme MyApp')" 1
i=0
while ps -eo command= | grep -q "[c]affeinate -i -w ${stamp##*-}" && [ "$i" -lt 50 ]; do
  sleep 0.2
  i=$((i + 1))
done
check "caffeinate present: the helper ends with the foreground run" equals "$(ps -eo command= | grep -c "[c]affeinate -i -w ${stamp##*-}" || true)" 0
XB_MODE=fail
run_d build dj
check "caffeinate present: a foreground FAIL is still exit 1 with RESULT: FAIL" equals "$rc/$(last_line "$out")" "1/RESULT: FAIL"
XB_MODE=pass
: >"$REC"
XB_MODE=gate
rm -f "$XB_GATE" "$XB_PID_FILE"
run_d build dj --detach
stamp=$(stamp_of "$out")
jp=$(jp_of dj)
reg_job dj
check "caffeinate present: the detached job started" wait_for "$XB_PID_FILE"
check "caffeinate present: the recorded arguments" equals "$(rec_line 'caffeinate -i -w')" "caffeinate -i -w $jp"
check "caffeinate present: xcodebuild itself is not wrapped in the job" equals "$(rec_count 'caffeinate -i xcodebuild')" 0
check "caffeinate present: the lock pid is still the job pid" equals "$(cat "$root/locks/dj.lock/pid")" "$jp"
check "caffeinate present: the helper is in the job's group" test -n "$(ps -eo pgid=,command= | grep -F "caffeinate -i -w $jp" | grep -v grep | awk -v p="$jp" '$1 == p' || true)"
touch "$XB_GATE"
check "caffeinate present: the job ends" wait_for "$root/results/dj/$stamp.done"
i=0
while ps -eo command= | grep -q "[c]affeinate -i -w $jp" && [ "$i" -lt 50 ]; do
  sleep 0.2
  i=$((i + 1))
done
check "caffeinate present: the helper ends with the job" equals "$(ps -eo command= | grep -c "[c]affeinate -i -w $jp" || true)" 0
PATH=$oldpath

# the job holds no descriptor of its caller
reset_mac
mkwork dj
XB_MODE=gate
t0=$(date +%s)
held=$(bash "$dispatch" build dj --detach </dev/null 2>&1)
t1=$(date +%s)
reg_job dj
check "detach: a capturing caller returns at once (the job keeps no stdout or stderr)" test "$((t1 - t0))" -lt 3
check "detach: the captured output ends with STARTED" equals "$(printf '%s\n' "$held" | tail -n 1)" STARTED
touch "$XB_GATE"
run_d wait dj --timeout 30
check "detach: the job finished after its caller ended" equals "$rc" 0

# cancel sweeps what ignores TERM
reset_mac
mkwork dj
XB_MODE=stubborn
rm -f "$tmp/dj.child" "$tmp/dj.xpid"
XB_PID_FILE=$tmp/dj.xpid XB_CHILD_FILE=$tmp/dj.child run_d build dj --detach
stamp=$(stamp_of "$out")
jp=$(jp_of dj)
reg_job dj
check "stubborn: the helper started" wait_for "$tmp/dj.child"
i=0
while [ ! -s "$tmp/dj.child" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
hp=$(cat "$tmp/dj.child")
bgpids="$bgpids $hp"
check "stubborn: the helper is in the job's group" equals "$(pgid_of "$hp")" "$jp"
run_d cancel dj
check "stubborn cancel: CANCELLED, exit 0" equals "$rc/$out" "0/CANCELLED: $stamp"
i=0
while kill -0 "$hp" 2>/dev/null && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
check "stubborn cancel: the helper that ignores TERM is dead" dead "$hp"
check "stubborn cancel: the job is dead" dead "$jp"
check "stubborn cancel: marker cancelled and lock free" equals "$(cat "$root/results/dj/$stamp.done")/$([ -e "$root/locks/dj.lock" ] && echo held || echo free)" cancelled/free

# a job that is not the leader of its process group still waits and cancels, and no foreign group is signalled
reset_mac
mkwork dj
mkdir -p "$root/results/dj" "$root/state" "$root/locks/dj.lock"
stamp=20250101T000000Z-77
bash -c 'while :; do sleep 1; done; :' __job dj build-for-testing "$stamp" &
npid=$!
bgpids="$bgpids $npid"
sleep 60 &
sibling=$!
bgpids="$bgpids $sibling"
printf '%s %s %s\n' "$stamp" "$npid" "$(date +%s)" >"$root/state/dj.job"
echo "$npid" >"$root/locks/dj.lock/pid"
check "not leader: the stand-in is in the group of the test, not a leader" test "$(pgid_of "$npid")" != "$npid"
run_d wait dj --timeout 2
check "not leader: wait reports it running (exit 5)" equals "$rc/$(contains "$out" 'RUNNING: elapsed' && echo y)" 5/y
run_d status dj
check "not leader: status shows it running" contains "$out" "JOB: $stamp running pid $npid"
run_d cancel dj
check "not leader: cancel works" equals "$rc/$out" "0/CANCELLED: $stamp"
set +e
wait "$npid" 2>/dev/null
set -e
check "not leader: the job pid got TERM" dead "$npid"
check "not leader: a process of the same foreign group survives" kill -0 "$sibling"
check "not leader: the marker says cancelled" equals "$(cat "$root/results/dj/$stamp.done")" cancelled
kill "$sibling" 2>/dev/null || true

# an error before xcodebuild reaches the log and wait's output
reset_mac
mkwork dj
mkdir -p "$root/results/dj" "$root/state" "$root/locks/dj.lock"
stamp=20250101T000000Z-88
set +e
bash -c 'echo $$ >"$1/jobpid"; echo $$ >"$1/home/.mac-env/locks/dj.lock/pid"; exec bash "$2" __job dj build-for-testing "$3"' _ "$tmp" "$dispatch" "$stamp" >/dev/null 2>&1 </dev/null
set -e
check "early failure: the error is in the log" contains "$(cat "$root/results/dj/$stamp.log")" "no simulator for 'dj'"
check "early failure: the marker says 1 and the lock is free" equals "$(cat "$root/results/dj/$stamp.done")/$([ -e "$root/locks/dj.lock" ] && echo held || echo free)" 1/free
printf '%s %s %s\n' "$stamp" "$(cat "$tmp/jobpid")" "$(date +%s)" >"$root/state/dj.job"
run_d wait dj --timeout 5
check "early failure: wait shows the reason, then RESULT: FAIL" equals "$rc/$(contains "$out" "no simulator for 'dj'" && echo y)/$(last_line "$out")" "1/y/RESULT: FAIL"

# ---- add new sections above this line ----

echo
echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
