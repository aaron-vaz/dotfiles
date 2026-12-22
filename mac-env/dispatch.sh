#!/usr/bin/env bash
#
# The Mac half of mac-env: a fixed set of verbs that make this Mac an iOS build and test host.
# Installed by "mac-env install" as ~/.mac-env/dispatch.sh (mode 700). Runs two ways:
#   - as the ssh forced command: the client's command string arrives in SSH_ORIGINAL_COMMAND,
#   - called directly (login shell): the verb and its arguments are in argv.
# Runs under macOS /bin/bash 3.2: no associative arrays, mapfile, lower-casing expansions, declare -n or pipe-ampersand.
# Nothing is eval'd and no client value is ever expanded unquoted. Everything lives under ~/.mac-env:
#   work/ID                 workdir (a checkout of the client tree)    repos/REPO.git  bare repo (shared by worktrees)
#   derived/ID              xcodebuild derived data
#   results/ID/STAMP.{log,summary,xcresult}, results/ID/shots/NAME.png
#   state/ID.{udid,index,synced,synced_at,last}                        locks/ID.lock/pid
#
# Exit codes: 0 ok or PASS, 1 failure or missing thing, 2 usage or validation, 3 sync prerequisite missing, 4 lock held.
set -euo pipefail
export LC_ALL=C
# Appended, so a stub or a user tool earlier on PATH wins. A non-interactive ssh shell has only the system dirs.
export PATH=$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/Applications/Xcode.app/Contents/Developer/usr/bin
umask 077

ROOT=$HOME/.mac-env

USAGE='usage: dispatch.sh VERB ARG...
  sync ID REPO                      (git bundle on stdin)
  build ID
  test ID [--only TEST]...
  sim ID boot|shutdown|reset|delete
  run ID [-- ARG...]
  screenshot ID [--name NAME]
  status ID
  clean ID
  port-free PORT
  fetch ID log|summary|xcresult STAMP
  fetch ID shot NAME'

ID=''
REPO=''
UDID=''
CHILD=''
LOCK_DIR=''
LOCK_HELD=0
REAP_DIR=''
RUN_ARGS=()
SHOT_NAME=''
SYNC_TMP=''

die() {
  echo "mac-env: $*" >&2
  exit 1
}

usage_error() {
  echo "mac-env: $*" >&2
  echo "$USAGE" >&2
  exit 2
}

# ---- validators (return 0 when valid) ----

# Every argv token: no spaces, no shell characters, no leading dash except the literal flags.
valid_token() {
  case $1 in
    --only | --name | --) return 0 ;;
    '' | -* | *[!A-Za-z0-9._/=+:-]*) return 1 ;;
  esac
}

# ID and REPO: lowercase slug, 1..60 chars, no leading dash.
valid_id() {
  case $1 in '' | -* | *[!a-z0-9-]*) return 1 ;; esac
  [ "${#1}" -le 60 ]
}

valid_stamp() {
  local re='^[0-9]{8}T[0-9]{6}Z-[0-9]+$'
  [[ $1 =~ $re ]]
}

valid_name() {
  case $1 in '' | -* | .* | *..* | *[!A-Za-z0-9._-]*) return 1 ;; esac
  [ "${#1}" -le 60 ]
}

valid_test() {
  case $1 in '' | -* | *..* | *[!A-Za-z0-9._/-]*) return 1 ;; esac
}

# A leading dash is allowed (-AppleLanguages): the arguments follow the bundle id in simctl launch.
# A leading = is refused: zsh expands =word to a command path when no key precedes it.
valid_launch_arg() {
  case $1 in '' | =* | *..* | *[!A-Za-z0-9._/=+:-]*) return 1 ;; esac
}

valid_port() {
  case $1 in '' | 0* | *[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 5 ] && [ "$1" -le 65535 ]
}

# A .mac-env value: spaces are allowed here because the file never travels over ssh.
valid_cfg_value() {
  case $1 in '' | -* | /* | *..*) return 1 ;; esac
  local stripped=${1// /}
  [ -n "$stripped" ] || return 1
  case $stripped in *[!A-Za-z0-9._/-]*) return 1 ;; esac
}

valid_udid() {
  case $1 in '' | *[!A-Fa-f0-9-]*) return 1 ;; esac
}

# ---- paths and state ----

ensure_dirs() {
  mkdir -p "$ROOT/state" "$ROOT/locks" "$ROOT/results/$ID"
}

read_udid() {
  UDID=''
  local file=$ROOT/state/$ID.udid line=''
  [ -f "$file" ] || return 0
  line=$(head -n 1 "$file") || true
  if valid_udid "$line"; then UDID=$line; fi
  return 0
}

# ---- .mac-env parser (no shell evaluation) ----

trim() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  printf '%s' "$s"
}

CFG_WORKSPACE='' CFG_PROJECT='' CFG_SCHEME='' CFG_DEVICE='' CFG_TESTPLAN='' CFG_OS=''

load_config() {
  local work=$ROOT/work/$ID file line key value seen=' ' target
  [ -d "$work" ] || die "no workdir for '$ID': run sync first"
  file=$work/.mac-env
  [ -f "$file" ] || die "no .mac-env file in the workdir of '$ID'"
  while IFS= read -r line || [ -n "$line" ]; do
    line=$(trim "$line")
    case $line in '' | '#'*) continue ;; esac
    case $line in *=*) ;; *) usage_error ".mac-env: line without '=' refused" ;; esac
    key=$(trim "${line%%=*}")
    value=$(trim "${line#*=}")
    case $seen in *" $key "*) usage_error ".mac-env: duplicate key refused" ;; esac
    seen="$seen$key "
    case $key in
      workspace | project | scheme | device | testplan | destination_os) ;;
      *) usage_error ".mac-env: unknown key refused" ;;
    esac
    valid_cfg_value "$value" || usage_error ".mac-env: invalid value for '$key'"
    case $key in
      workspace) CFG_WORKSPACE=$value ;;
      project) CFG_PROJECT=$value ;;
      scheme) CFG_SCHEME=$value ;;
      device) CFG_DEVICE=$value ;;
      testplan) CFG_TESTPLAN=$value ;;
      destination_os) CFG_OS=$value ;;
    esac
  done <"$file"
  [ -n "$CFG_SCHEME" ] || usage_error ".mac-env: scheme is required"
  if [ -n "$CFG_WORKSPACE" ] && [ -n "$CFG_PROJECT" ]; then
    usage_error ".mac-env: set workspace or project, not both"
  fi
  if [ -z "$CFG_WORKSPACE" ] && [ -z "$CFG_PROJECT" ]; then
    usage_error ".mac-env: workspace or project is required"
  fi
  target=$CFG_WORKSPACE
  [ -n "$target" ] || target=$CFG_PROJECT
  [ -e "$work/$target" ] || usage_error ".mac-env: '$target' does not exist in the workdir"
  [ ! -L "$work/$target" ] || usage_error ".mac-env: '$target' is a symlink"
}

# ---- lock ----

kill_child() {
  [ -n "$CHILD" ] || return 0
  local pid=$CHILD i=0
  CHILD=''
  # The child leads its own process group (set -m at launch): xcodebuild's helpers die with it.
  kill -TERM -- "-$pid" 2>/dev/null || kill "$pid" 2>/dev/null || return 0
  while kill -0 -- "-$pid" 2>/dev/null && [ "$i" -lt 50 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  kill -KILL -- "-$pid" 2>/dev/null || kill -9 "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

# Removes the lock only while its pid file still names this process: a lock another process took is not ours.
lock_release() {
  if [ "$LOCK_HELD" -eq 1 ] && [ -n "$LOCK_DIR" ]; then
    if [ "$(cat "$LOCK_DIR/pid" 2>/dev/null || true)" = "$$" ]; then
      rm -rf "$LOCK_DIR"
    fi
  fi
  LOCK_HELD=0
}

# shellcheck disable=SC2329
on_exit() {
  kill_child
  [ -z "$SYNC_TMP" ] || rm -f "$SYNC_TMP"
  [ -z "$REAP_DIR" ] || rmdir "$REAP_DIR" 2>/dev/null || true
  lock_release
}

# shellcheck disable=SC2329
on_signal() {
  trap - HUP INT TERM PIPE
  exit "$1"
}

install_traps() {
  trap on_exit EXIT
  trap 'on_signal 129' HUP
  trap 'on_signal 130' INT
  trap 'on_signal 143' TERM
  trap 'on_signal 141' PIPE
}

# Prints the pid in the lock when it is alive, else nothing. Never clears anything.
lock_holder() {
  local file=$ROOT/locks/$ID.lock/pid pid=''
  [ -d "$ROOT/locks/$ID.lock" ] || return 0
  pid=$(cat "$file" 2>/dev/null || true)
  if [ -z "$pid" ]; then
    # The holder may sit between mkdir and writing its pid.
    sleep 1
    pid=$(cat "$file" 2>/dev/null || true)
  fi
  case $pid in '' | *[!0-9]*) return 0 ;; esac
  if kill -0 "$pid" 2>/dev/null; then printf '%s' "$pid"; fi
  return 0
}

# Modification time of a path in epoch seconds, empty when it cannot be read. GNU stat first: on macOS
# its -c is refused, and on Linux "stat -f %m" would not fail.
path_mtime() {
  local m
  m=$(stat -c %Y "$1" 2>/dev/null) || m=$(stat -f %m "$1" 2>/dev/null) || m=''
  case $m in '' | *[!0-9]*) return 0 ;; esac
  printf '%s' "$m"
}

# True when the lock dir is older than 10 s.
lock_dir_old() {
  local m
  m=$(path_mtime "$LOCK_DIR")
  [ -n "$m" ] || return 1
  [ $(($(date +%s) - m)) -gt 10 ]
}

lock_refuse() {
  LOCK_DIR=''
  echo "mac-env: locked by pid $1" >&2
  exit 4
}

# Removes a stale lock dir. $1 is the reap key (the dead pid, or "empty"), $2 the pid read earlier (empty
# for a lock with no pid). The reap dir lets one reaper act at a time; the pid is read again under it, so a
# reaper that was late never removes a lock another process took in the meantime.
lock_reap() {
  local reap=$LOCK_DIR.reap.$1 current reap_mtime
  # A reap dir older than 10 s belongs to a reaper that died: clear it, or the id stays blocked for good.
  reap_mtime=$(path_mtime "$reap")
  if [ -n "$reap_mtime" ] && [ $(($(date +%s) - reap_mtime)) -gt 10 ]; then rm -rf "$reap"; fi
  mkdir "$reap" 2>/dev/null && REAP_DIR=$reap || return 0
  current=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
  if [ "$current" = "$2" ]; then
    if [ -n "$2" ] || lock_dir_old; then rm -rf "$LOCK_DIR"; fi
  fi
  rmdir "$reap" 2>/dev/null || true
  REAP_DIR=''
}

# One mkdir wins the lock. A lock of a dead pid, or with no pid for over 10 s, is cleared and taken once more.
lock_acquire() {
  local pid
  mkdir -p "$ROOT/locks"
  LOCK_DIR=$ROOT/locks/$ID.lock
  install_traps
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
    case $pid in
      '')
        if [ -d "$LOCK_DIR" ]; then
          lock_dir_old || lock_refuse unknown
          lock_reap empty ''
        fi
        ;;
      *[!0-9]*) lock_refuse unknown ;;
      *)
        if kill -0 "$pid" 2>/dev/null; then lock_refuse "$pid"; fi
        lock_reap "$pid" "$pid"
        ;;
    esac
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
      pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
      lock_refuse "${pid:-unknown}"
    fi
  fi
  LOCK_HELD=1
  echo $$ >"$LOCK_DIR/pid"
}

# run_child CMD ARG...: runs the command like a foreground one, but in the background and waited for, in its own
# process group, so a signal runs the trap while it still runs and kill_child stops it. Returns its status.
run_child() {
  local rc=0
  set -m
  "$@" </dev/null &
  CHILD=$!
  set +m
  wait "$CHILD" || rc=$?
  CHILD=''
  return "$rc"
}

# ---- simulator ----

sim_line() {
  [ -n "$UDID" ] || return 0
  xcrun simctl list devices | grep -F "($UDID)" | head -n 1 || true
}

# Prints the state (Booted, Shutdown, ...) of the id's simulator, nothing when it is gone.
sim_state() {
  local line
  line=$(sim_line)
  [ -n "$line" ] || return 0
  printf '%s' "$line" | sed -E 's/.*\(([^()]*)\)[[:space:]]*$/\1/'
}

# Sets UDID: reuses the stored one while simctl still lists it, else creates mac-env-ID.
ensure_sim() {
  read_udid
  if [ -n "$UDID" ] && [ -n "$(sim_line)" ]; then return 0; fi

  # A device named mac-env-ID that outlived its udid file (a failed run, a lost state dir) is reused, not duplicated.
  local existing
  existing=$(xcrun simctl list devices | grep -E "^[[:space:]]+mac-env-$ID \(" | head -n 1 | sed -E 's/^[^(]*\(([^()]*)\).*/\1/' || true)
  if [ -n "$existing" ] && valid_udid "$existing"; then
    UDID=$existing
    mkdir -p "$ROOT/state"
    echo "$UDID" >"$ROOT/state/$ID.udid"
    return 0
  fi

  local types runtimes device runtime created want devices tried='' count=0
  types=$(xcrun simctl list devicetypes)
  if [ -n "$CFG_DEVICE" ]; then
    device=$(printf '%s\n' "$types" | sed -E 's/ \([^()]*\)$//' | grep -Fx -- "$CFG_DEVICE" | head -n 1 || true)
    [ -n "$device" ] || die "device type '$CFG_DEVICE' is not available"
    devices=$device
  else
    # The order of the Xcode list is not relied on, and a pinned runtime may refuse the newest model: numbered iPhones
    # only (no SE, Air, Duo or 16e-style names), newest generation first, the plain model before its variants, then listed order.
    devices=$(printf '%s\n' "$types" | sed -E 's/ \([^()]*\)$//' | LC_ALL=C awk '
      /^iPhone [0-9]+( .*)?$/ { printf "%05d\t%d\t%05d\t%s\n", $2, (NF == 2 ? 0 : 1), NR, $0 }' |
      LC_ALL=C sort -t "$(printf '\t')" -k1,1nr -k2,2n -k3,3n | cut -f4- || true)
    [ -n "$devices" ] || die "no iPhone device type is available"
  fi

  runtimes=$(xcrun simctl list runtimes)
  want=${CFG_OS#iOS }
  runtime=$(printf '%s\n' "$runtimes" | awk -v os="$want" '
    $1 == "iOS" && !/unavailable/ {
      if (os != "" && $2 != os) next
      split($2, v, ".")
      key = v[1] * 1000000 + v[2] * 1000 + v[3]
      if (best == "" || key > best) { best = key; line = $0 }
    }
    END { print line }' | sed -E 's/.* - //')
  [ -n "$runtime" ] || die "no matching iOS runtime is available"

  created=''
  while IFS= read -r device; do
    [ -n "$device" ] || continue
    [ "$count" -lt 10 ] || break
    count=$((count + 1))
    tried="$tried${tried:+, }$device"
    if created=$(xcrun simctl create "mac-env-$ID" "$device" "$runtime" </dev/null); then break; fi
    created=''
  done <<EOF
$devices
EOF
  [ -n "$created" ] || die "simctl create failed (device types tried: $tried)"
  created=$(trim "$created")
  # The device now exists but its udid is unusable: it cannot be deleted by name, so it stays. No udid file is written.
  valid_udid "$created" || die "simctl create returned an unexpected value: $created"
  UDID=$created
  mkdir -p "$ROOT/state"
  echo "$UDID" >"$ROOT/state/$ID.udid"
}

sim_shutdown_if_booted() {
  local state
  state=$(sim_state)
  if [ "$state" = Booted ]; then
    run_child xcrun simctl shutdown "$UDID" || die "simctl shutdown failed"
  fi
  return 0
}

sim_delete() {
  read_udid
  [ -n "$UDID" ] || return 0
  if [ -n "$(sim_line)" ]; then
    sim_shutdown_if_booted
    run_child xcrun simctl delete "$UDID" || die "simctl delete failed"
  fi
  rm -f "$ROOT/state/$ID.udid"
}

# ---- verbs ----

# sync ID REPO: stdin is a git bundle with ref refs/mac-env/ID. Globals: ID, REPO.
# One bare repo per REPO (shared by the worktrees of a project), one workdir and one index file per ID.
# The bare repo's HEAD is never touched: read-tree runs with the per-id index and an explicit work tree.
cmd_sync() {
  local repo=$ROOT/repos/$REPO.git work=$ROOT/work/$ID ref=refs/mac-env/$ID sha verify
  lock_acquire
  mkdir -p "$ROOT/state" "$ROOT/repos"
  if [ ! -f "$repo/HEAD" ]; then
    git -c init.defaultBranch=main init --bare -q "$repo" || die "git init failed for the bare repo"
  fi

  SYNC_TMP=$(mktemp "$ROOT/sync.XXXXXX") || die "cannot create a temp file under $ROOT"
  cat >"$SYNC_TMP"
  [ -s "$SYNC_TMP" ] || die "empty bundle on stdin"

  if ! verify=$(git --git-dir="$repo" bundle verify "$SYNC_TMP" 2>&1); then
    case $verify in
      *prerequisite*)
        echo "mac-env: the bundle needs commits this Mac does not have (missing prerequisite): send a full bundle" >&2
        exit 3
        ;;
    esac
    echo "mac-env: the bundle is corrupt or not a git bundle" >&2
    exit 1
  fi

  git --git-dir="$repo" fetch -q "$SYNC_TMP" "+$ref:$ref" || die "the bundle has no $ref"
  sha=$(git --git-dir="$repo" rev-parse --verify "$ref^{commit}") || die "$ref is not a commit"

  mkdir -p "$work"
  # --reset -u against the per-id index removes files that left the tree and leaves files that were never in it.
  GIT_INDEX_FILE=$ROOT/state/$ID.index git -c core.bare=false --git-dir="$repo" --work-tree="$work" \
    read-tree --reset -u "$sha" || die "checkout of $sha failed"

  echo "$sha" >"$ROOT/state/$ID.synced"
  date -u +%Y-%m-%dT%H:%M:%SZ >"$ROOT/state/$ID.synced_at"
  echo "SYNCED: $sha"
}

# run ID [-- ARG...]: globals ID, RUN_ARGS (validated launch arguments, may start with a dash).
# The arguments follow the bundle id, so simctl never reads them as its own options.
cmd_run() {
  local app='' candidate bundle_id state
  lock_acquire
  load_config
  for candidate in "$ROOT/derived/$ID"/Build/Products/*-iphonesimulator/"$CFG_SCHEME.app"; do
    if [ -d "$candidate" ]; then
      app=$candidate
      break
    fi
  done
  if [ -z "$app" ]; then
    for candidate in "$ROOT/derived/$ID"/Build/Products/*-iphonesimulator/*.app; do
      case ${candidate##*/} in *-Runner.app | *Tests*) continue ;; esac
      if [ -d "$candidate" ]; then
        app=$candidate
        break
      fi
    done
  fi
  [ -n "$app" ] || die "no built .app for '$ID': run build first"
  ensure_dirs
  ensure_sim
  state=$(sim_state)
  if [ "$state" != Booted ]; then
    run_child xcrun simctl boot "$UDID" || die "simctl boot failed"
  fi
  # Install races the boot on a real Mac without this; it returns at once on a booted device.
  run_child xcrun simctl bootstatus "$UDID" -b >/dev/null || die "simctl bootstatus failed"
  bundle_id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist") || die "cannot read the bundle id of $app"
  case $bundle_id in '' | -* | *[!A-Za-z0-9.-]*) die "unexpected bundle id" ;; esac
  run_child xcrun simctl install "$UDID" "$app" || die "simctl install failed"
  echo "BUNDLE_ID: $bundle_id"
  run_child xcrun simctl launch "$UDID" "$bundle_id" ${RUN_ARGS[@]+"${RUN_ARGS[@]}"} || die "simctl launch failed"
}

# screenshot ID [--name NAME]: globals ID, SHOT_NAME (validated, empty for the default).
cmd_screenshot() {
  local name=$SHOT_NAME path
  read_udid
  if [ -z "$UDID" ] || [ -z "$(sim_line)" ]; then
    die "no simulator for '$ID' yet: run sim boot or build first"
  fi
  [ -n "$name" ] || name=$(date -u +%Y%m%dT%H%M%SZ)-$$
  mkdir -p "$ROOT/results/$ID/shots"
  path=$ROOT/results/$ID/shots/$name.png
  xcrun simctl io "$UDID" screenshot "$path" || die "simctl screenshot failed (is the simulator booted?)"
  echo "SHOT: $path"
}

# build and test: $1 is the xcodebuild action, the rest are test identifiers for -only-testing.
run_xcodebuild() {
  local action=$1
  shift
  local work=$ROOT/work/$ID stamp log summary xcresult result only rc=0
  lock_acquire
  load_config
  ensure_dirs
  ensure_sim

  stamp=$(date -u +%Y%m%dT%H%M%SZ)-$$
  log=$ROOT/results/$ID/$stamp.log
  summary=$ROOT/results/$ID/$stamp.summary
  xcresult=$ROOT/results/$ID/$stamp.xcresult

  local -a args
  if [ -n "$CFG_WORKSPACE" ]; then
    args=(-workspace "$CFG_WORKSPACE")
  else
    args=(-project "$CFG_PROJECT")
  fi
  args=("${args[@]}" -scheme "$CFG_SCHEME")
  if [ -n "$CFG_TESTPLAN" ]; then
    args=("${args[@]}" -testPlan "$CFG_TESTPLAN")
  fi
  args=("${args[@]}" -destination "id=$UDID" -derivedDataPath "$ROOT/derived/$ID" -resultBundlePath "$xcresult")
  for only in "$@"; do
    args=("${args[@]}" "-only-testing:$only")
  done
  args=("${args[@]}" "$action")

  # In the background and waited for, so a signal runs the trap while xcodebuild still runs and the trap kills it.
  # Its own process group (set -m), so the trap can kill xcodebuild together with its helper processes.
  set -m
  (cd "$work" && exec xcodebuild "${args[@]}") </dev/null >"$log" 2>&1 &
  CHILD=$!
  set +m
  wait "$CHILD" || rc=$?
  CHILD=''

  {
    grep -F 'error:' "$log" || true
    grep -E 'Test Case .* failed|✘|failed \(' "$log" || true
    tail -n 40 "$log"
  } >"$summary"

  if [ "$rc" -eq 0 ]; then result=PASS; else result=FAIL; fi
  printf '%s %s\n' "$stamp" "$result" >"$ROOT/state/$ID.last"

  cat "$summary"
  echo "STAMP: $stamp"
  echo "LOG: $log"
  echo "SUMMARY: $summary"
  echo "XCRESULT: $xcresult"
  echo "RESULT: $result"
  [ "$result" = PASS ]
}

cmd_build() {
  run_xcodebuild build-for-testing
}

# $@: validated test identifiers.
cmd_test() {
  run_xcodebuild test "$@"
}

cmd_sim() {
  case $1 in
    boot | shutdown | reset | delete) lock_acquire ;;
  esac
  case $1 in
    boot)
      load_config
      ensure_sim
      if [ "$(sim_state)" != Booted ]; then
        run_child xcrun simctl boot "$UDID" || die "simctl boot failed"
      fi
      ;;
    shutdown)
      read_udid
      [ -n "$UDID" ] || die "no simulator for '$ID'"
      sim_shutdown_if_booted
      ;;
    reset)
      read_udid
      [ -n "$UDID" ] || die "no simulator for '$ID'"
      sim_shutdown_if_booted
      run_child xcrun simctl erase "$UDID" || die "simctl erase failed"
      ;;
    delete)
      read_udid
      if [ -z "$UDID" ]; then
        echo "no simulator for '$ID'"
        return 0
      fi
      sim_delete
      ;;
  esac
  echo "SIM: $1 done"
}

cmd_status() {
  local work=$ROOT/work/$ID synced_at='' sha='' holder state last=none
  if [ -d "$work" ]; then
    echo "WORKDIR: yes"
    [ ! -f "$ROOT/state/$ID.synced_at" ] || synced_at=$(cat "$ROOT/state/$ID.synced_at")
    [ ! -f "$ROOT/state/$ID.synced" ] || sha=$(cat "$ROOT/state/$ID.synced")
    echo "SYNCED_AT: ${synced_at:-never}"
    echo "SYNCED: ${sha:-none}"
  else
    echo "WORKDIR: no"
  fi
  read_udid
  if [ -z "$UDID" ]; then
    echo "SIM: none"
  else
    state=$(sim_state)
    echo "SIM: $UDID ${state:-missing}"
  fi
  holder=$(lock_holder)
  echo "LOCK: ${holder:-none}"
  [ ! -f "$ROOT/state/$ID.last" ] || last=$(cat "$ROOT/state/$ID.last")
  echo "LAST: $last"
}

cmd_clean() {
  local leftover
  lock_acquire
  sim_delete
  # Leftovers of a reaper that died; we hold the lock, so none is live for this id.
  for leftover in "${ROOT:?}/locks/${ID:?}.lock.reap."*; do
    [ ! -e "$leftover" ] || rm -rf "$leftover"
  done
  rm -rf "${ROOT:?}/work/${ID:?}" "${ROOT:?}/derived/${ID:?}" "${ROOT:?}/results/${ID:?}"
  rm -f "${ROOT:?}/state/${ID:?}".*
  echo "CLEANED: $ID"
}

cmd_port_free() {
  local out
  out=$(lsof -nP "-iTCP:$1" -sTCP:LISTEN 2>/dev/null || true)
  [ -z "$out" ]
}

cmd_fetch() {
  local kind=$1 arg=$2 rel base=$ROOT/results/$ID
  case $kind in
    log | summary | xcresult)
      valid_stamp "$arg" || usage_error "invalid stamp"
      rel=$arg.$kind
      ;;
    shot)
      valid_name "$arg" || usage_error "invalid name"
      rel=shots/$arg.png
      ;;
    *) usage_error "unknown fetch kind" ;;
  esac
  { [ -e "$base/$rel" ] && [ ! -L "$base/$rel" ]; } || die "nothing to fetch: $kind $arg"
  tar -C "$base" -cf - "$rel"
}

# ---- entry ----

need_id() {
  valid_id "$1" || usage_error "invalid id"
  ID=$1
}

main() {
  local -a argv words only
  local token i verb
  argv=()
  if [ -n "${SSH_ORIGINAL_COMMAND:-}" ]; then
    case $SSH_ORIGINAL_COMMAND in
      *$'\n'* | *$'\r'*) usage_error "invalid command string" ;;
    esac
    words=()
    set -f
    read -r -a words <<<"$SSH_ORIGINAL_COMMAND"
    set +f
    i=0
    if [ "${#words[@]}" -gt 0 ]; then
      case ${words[0]} in
        .mac-env/dispatch.sh | '~/.mac-env/dispatch.sh' | '$HOME/.mac-env/dispatch.sh' | "$HOME/.mac-env/dispatch.sh") i=1 ;;
      esac
    fi
    while [ "$i" -lt "${#words[@]}" ]; do
      argv=(${argv[@]+"${argv[@]}"} "${words[$i]}")
      i=$((i + 1))
    done
  else
    argv=(${@+"$@"})
  fi

  # After "run ID --" every token is a launch argument, which may start with a dash.
  local in_launch=0 idx=0
  for token in ${argv[@]+"${argv[@]}"}; do
    if [ "$in_launch" -eq 1 ]; then
      valid_launch_arg "$token" || usage_error "invalid launch argument"
    else
      valid_token "$token" || usage_error "invalid argument"
      if [ "${argv[0]:-}" = run ] && [ "$token" = -- ] && [ "$idx" -ge 2 ]; then in_launch=1; fi
    fi
    idx=$((idx + 1))
  done
  set -- ${argv[@]+"${argv[@]}"}
  [ $# -gt 0 ] || usage_error "no verb"

  verb=$1
  shift
  case $verb in
    sync)
      [ $# -eq 2 ] || usage_error "sync ID REPO"
      need_id "$1"
      valid_id "$2" || usage_error "invalid repo"
      REPO=$2
      cmd_sync
      ;;
    build)
      [ $# -eq 1 ] || usage_error "build ID"
      need_id "$1"
      cmd_build
      ;;
    test)
      [ $# -ge 1 ] || usage_error "test ID [--only TEST]..."
      need_id "$1"
      shift
      only=()
      while [ $# -gt 0 ]; do
        { [ "$1" = --only ] && [ $# -ge 2 ]; } || usage_error "test ID [--only TEST]..."
        valid_test "$2" || usage_error "invalid test identifier"
        only=(${only[@]+"${only[@]}"} "$2")
        shift 2
      done
      cmd_test ${only[@]+"${only[@]}"}
      ;;
    sim)
      [ $# -eq 2 ] || usage_error "sim ID boot|shutdown|reset|delete"
      need_id "$1"
      case $2 in boot | shutdown | reset | delete) ;; *) usage_error "unknown sim action" ;; esac
      cmd_sim "$2"
      ;;
    run)
      [ $# -ge 1 ] || usage_error "run ID [-- ARG...]"
      need_id "$1"
      shift
      if [ $# -gt 0 ]; then
        [ "$1" = -- ] || usage_error "run ID [-- ARG...]"
        shift
        while [ $# -gt 0 ]; do
          valid_launch_arg "$1" || usage_error "invalid launch argument"
          RUN_ARGS=(${RUN_ARGS[@]+"${RUN_ARGS[@]}"} "$1")
          shift
        done
      fi
      cmd_run
      ;;
    screenshot)
      [ $# -ge 1 ] || usage_error "screenshot ID [--name NAME]"
      need_id "$1"
      shift
      if [ $# -gt 0 ]; then
        { [ $# -eq 2 ] && [ "$1" = --name ]; } || usage_error "screenshot ID [--name NAME]"
        valid_name "$2" || usage_error "invalid screenshot name"
        SHOT_NAME=$2
      fi
      cmd_screenshot
      ;;
    status)
      [ $# -eq 1 ] || usage_error "status ID"
      need_id "$1"
      cmd_status
      ;;
    clean)
      [ $# -eq 1 ] || usage_error "clean ID"
      need_id "$1"
      cmd_clean
      ;;
    port-free)
      [ $# -eq 1 ] || usage_error "port-free PORT"
      valid_port "$1" || usage_error "invalid port"
      cmd_port_free "$1"
      ;;
    fetch)
      [ $# -eq 3 ] || usage_error "fetch ID KIND ARG"
      need_id "$1"
      cmd_fetch "$2" "$3"
      ;;
    *) usage_error "unknown verb" ;;
  esac
}

main "$@"
