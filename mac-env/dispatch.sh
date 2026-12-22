#!/usr/bin/env bash
#
# The Mac half of mac-env: a fixed set of verbs that make this Mac an iOS build and test host.
# Installed by "mac-env install" as ~/.mac-env/dispatch.sh (mode 700). Runs two ways:
#   - as the ssh forced command: the client's command string arrives in SSH_ORIGINAL_COMMAND,
#   - called directly (login shell): the verb and its arguments are in argv.
# Runs under macOS /bin/bash 3.2: no associative arrays, mapfile, lower-casing expansions, declare -n or pipe-ampersand.
# Nothing is eval'd and no client value is ever expanded unquoted. Everything lives under ~/.mac-env:
#   work/ID                 workdir (a checkout of the client tree)    repos/REPO.git  bare repo (shared by worktrees)
#   derived/ID              xcodebuild derived data                    packages/REPO   SwiftPM clones shared by the ids of one repo
#   results/ID/STAMP.{log,summary,xcresult}, results/ID/shots/NAME.png
#   results/ID/STAMP.done   marker of a detached job: the xcodebuild exit status (decimal) or "cancelled", written last
#   state/ID.{udid,index,synced,synced_at,last,repo}                        locks/ID.lock/pid
#   state/ID.job            newest detached job of the id: "STAMP PID START_EPOCH" (one line)
# A detached job (build or test with --detach) is the internal verb "__job" re-executed as its own process: its pid is
# the pid in the lock and it tries to lead its own process group. wait polls the marker on the Mac (long polling),
# cancel signals the job's group when the job leads it, else the job pid alone. The job's stderr goes to the log of its stamp. "__job" is refused when the command string comes from ssh.
#
# Exit codes: 0 ok or PASS, 1 failure or missing thing, 2 usage or validation, 3 sync prerequisite missing, 4 lock held,
# 5 wait timed out and the job still runs (call wait again).
set -euo pipefail
export LC_ALL=C
SELF=${BASH_SOURCE[0]}
case $SELF in /*) ;; *) SELF=$PWD/$SELF ;; esac
# Appended, so a stub or a user tool earlier on PATH wins. A non-interactive ssh shell has only the system dirs.
export PATH=$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/Applications/Xcode.app/Contents/Developer/usr/bin
umask 077

ROOT=$HOME/.mac-env

USAGE='usage: dispatch.sh VERB ARG...
  sync ID REPO                      (git bundle on stdin)
  build ID [--detach]
  test ID [--only TEST]... [--detach]
  wait ID [--timeout SECONDS] [--stamp STAMP]   (SECONDS 1..540, default 240; exit 5 = still running)
  cancel ID
  sim ID boot|shutdown|reset|delete
  run ID [-- ARG...]
  screenshot ID [--name NAME]
  status ID
  clean ID [--packages]             (--packages also removes the shared package cache of its repo)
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
DETACH=0
JOB=0
JOB_DONE=0
JOB_SIGNALLED=0
WAIT_TIMEOUT=240
WAIT_STAMP=''
JOB_STAMP='' JOB_PID='' JOB_START='' JOB_STATE='' JOB_STATUS=''
XB_ARGS=() XB_LOG='' XB_SUMMARY='' XB_XCRESULT='' XB_NOTE=''
CLEAN_PACKAGES=0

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
    --only | --name | -- | --detach | --timeout | --stamp | --packages | __job) return 0 ;;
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

# Seconds for wait: an integer 1..540 (the tool call of the client is limited to 10 minutes).
valid_timeout() {
  case $1 in '' | *[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 4 ] || return 1
  [ "$((10#$1))" -ge 1 ] && [ "$((10#$1))" -le 540 ]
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
  caffeinate_stop
  if [ "$JOB" -eq 1 ] && [ "$JOB_DONE" -eq 0 ]; then
    job_abort
  else
    kill_child
  fi
  [ -z "$SYNC_TMP" ] || rm -f "$SYNC_TMP"
  [ -z "$REAP_DIR" ] || rmdir "$REAP_DIR" 2>/dev/null || true
  lock_release
}

# shellcheck disable=SC2329
on_signal() {
  JOB_SIGNALLED=1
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

# ---- detached jobs ----

now() { date +%s; }

# True for a live, non-zombie process with a plain numeric pid above 1.
pid_alive() {
  case $1 in '' | 0 | 1 | *[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 10 ] || return 1
  kill -0 "$1" 2>/dev/null || return 1
  local st
  st=$(ps -o stat= -p "$1" 2>/dev/null || true)
  case $st in *Z*) return 1 ;; esac
  return 0
}

# True when $1 is a live process that runs the __job of this id and, once read_job set JOB_STAMP, of that stamp.
# It need not lead its own process group: under bash 3.2 without a tty set -m may not make the job a leader.
job_pid_valid() {
  pid_alive "$1" || return 1
  local cmd
  cmd=$(ps -ww -o command= -p "$1" 2>/dev/null || true)
  case $cmd in *" __job $ID "*) ;; *) return 1 ;; esac
  [ -n "$JOB_STAMP" ] || return 0
  case $cmd in *" $JOB_STAMP" | *" $JOB_STAMP "*) return 0 ;; esac
  return 1
}

# True when $1 leads its own process group (its pgid is its pid): only then may a signal go to the group.
job_leads_group() {
  local pgid
  pgid=$(ps -o pgid= -p "$1" 2>/dev/null || true)
  [ "$(trim "$pgid")" = "$1" ]
}

# Kills what is left in the group this process leads, except itself: helpers that ignored TERM.
group_kill_others() {
  local pid pgid st found=''
  sleep 0.3
  while read -r pid pgid st; do
    [ "$pgid" = "$$" ] && [ "$pid" != "$$" ] || continue
    case $st in *Z*) continue ;; esac
    case $pid in '' | *[!0-9]*) continue ;; esac
    found="$found $pid"
  done <<EOF
$(ps -A -o pid=,pgid=,stat= 2>/dev/null || true)
EOF
  [ -z "$found" ] || kill -KILL $found 2>/dev/null || true
}

# The caffeinate helper of a run: it exits with the watched dispatcher pid and is stopped in on_exit as well. Its stdio is
# /dev/null, so it never holds the ssh channel open. Started outside job control, so it stays in the caller's group.
CAFFEINATE_PID=''
caffeinate_start() {
  CAFFEINATE_PID=''
  command -v caffeinate >/dev/null 2>&1 || return 0
  caffeinate -i -w "$$" </dev/null >/dev/null 2>&1 &
  CAFFEINATE_PID=$!
}

caffeinate_stop() {
  [ -z "$CAFFEINATE_PID" ] || kill "$CAFFEINATE_PID" 2>/dev/null || true
  CAFFEINATE_PID=''
}

# Reads state/ID.job into JOB_STAMP, JOB_PID, JOB_START. Returns 1 for none or an invalid file.
read_job() {
  JOB_STAMP='' JOB_PID='' JOB_START=''
  local file=$ROOT/state/$ID.job line='' a='' b='' c='' extra=''
  [ -f "$file" ] || return 1
  line=$(head -n 1 "$file") || true
  read -r a b c extra <<<"$line" || true
  valid_stamp "$a" || return 1
  case $b in '' | *[!0-9]*) return 1 ;; esac
  case $c in '' | *[!0-9]*) return 1 ;; esac
  [ -z "$extra" ] || return 1
  JOB_STAMP=$a JOB_PID=$b JOB_START=$c
}

# Prints the marker content of a stamp: a decimal status or "cancelled", else nothing.
marker_read() {
  local file=$ROOT/results/$ID/$1.done m=''
  [ -f "$file" ] || return 0
  m=$(head -n 1 "$file" 2>/dev/null || true)
  m=$(trim "$m")
  case $m in cancelled) printf '%s' "$m" ;; '' | *[!0-9]*) printf '1' ;; *) printf '%s' "$m" ;; esac
}

# Writes the marker atomically (temp file, then mv): $1 stamp, $2 content. Never replaces an existing marker.
marker_write() {
  local dir=$ROOT/results/$ID tmp
  [ -d "$dir" ] || return 0
  [ ! -e "$dir/$1.done" ] || return 0
  tmp=$dir/.$1.done.tmp.$$
  printf '%s\n' "$2" >"$tmp" && mv "$tmp" "$dir/$1.done"
}

# After read_job: sets JOB_STATE (running, done or died) and JOB_STATUS (the marker content when done).
job_probe() {
  local m
  JOB_STATUS=''
  m=$(marker_read "$JOB_STAMP")
  if [ -z "$m" ] && job_pid_valid "$JOB_PID"; then
    JOB_STATE=running
    return 0
  fi
  [ -n "$m" ] || m=$(marker_read "$JOB_STAMP")
  if [ -n "$m" ]; then
    JOB_STATE=done
    JOB_STATUS=$m
  else
    JOB_STATE=died
    JOB_STATUS=died
  fi
}

# Runs in the job when it ends without its marker (a signal or an error): stops the group, then marker and lock.
job_abort() {
  local i=0 pgid leads=0
  trap '' TERM INT PIPE
  pgid=$(ps -o pgid= -p "$$" 2>/dev/null || true)
  if [ "$(trim "$pgid")" = "$$" ]; then leads=1; fi
  if [ "$leads" -eq 1 ]; then
    kill -TERM -- "-$$" 2>/dev/null || true
  elif [ -n "$CHILD" ]; then
    kill -TERM "$CHILD" 2>/dev/null || true
  fi
  if [ -n "$CHILD" ]; then
    while kill -0 "$CHILD" 2>/dev/null && [ "$i" -lt 30 ]; do
      sleep 0.1
      i=$((i + 1))
    done
    kill -KILL "$CHILD" 2>/dev/null || true
    wait "$CHILD" 2>/dev/null || true
    CHILD=''
  fi
  if [ "$leads" -eq 1 ]; then group_kill_others; fi
  caffeinate_stop
  # An error before xcodebuild ran is in the log (the job's stderr): give wait a summary that shows it.
  if [ "$JOB_SIGNALLED" -eq 0 ] && [ -n "$XB_SUMMARY" ] && [ -f "$XB_LOG" ] && [ ! -e "$XB_SUMMARY" ]; then
    write_summary || true
  fi
  lock_release
  if [ "$JOB_SIGNALLED" -eq 1 ]; then marker_write "$JOB_STAMP" cancelled; else marker_write "$JOB_STAMP" 1; fi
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
  printf '%s\n' "$REPO" >"$ROOT/state/$ID.repo.tmp"
  mv "$ROOT/state/$ID.repo.tmp" "$ROOT/state/$ID.repo"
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

# xb_prepare ACTION STAMP [TEST]...: sets XB_ARGS, XB_LOG, XB_SUMMARY, XB_XCRESULT. Needs ID, UDID and the config.
xb_prepare() {
  local action=$1 stamp=$2 only pkg_repo
  shift 2
  XB_LOG=$ROOT/results/$ID/$stamp.log
  XB_SUMMARY=$ROOT/results/$ID/$stamp.summary
  XB_XCRESULT=$ROOT/results/$ID/$stamp.xcresult
  if [ -n "$CFG_WORKSPACE" ]; then
    XB_ARGS=(-workspace "$CFG_WORKSPACE")
  else
    XB_ARGS=(-project "$CFG_PROJECT")
  fi
  XB_ARGS=("${XB_ARGS[@]}" -scheme "$CFG_SCHEME")
  if [ -n "$CFG_TESTPLAN" ]; then
    XB_ARGS=("${XB_ARGS[@]}" -testPlan "$CFG_TESTPLAN")
  fi
  XB_ARGS=("${XB_ARGS[@]}" -destination "id=$UDID" -derivedDataPath "$ROOT/derived/$ID" -resultBundlePath "$XB_XCRESULT")
  # SwiftPM clones are shared by the ids of one repo. The repo comes from the last sync of this id.
  XB_NOTE=''
  pkg_repo=$(cat "$ROOT/state/$ID.repo" 2>/dev/null || true)
  if valid_id "$pkg_repo"; then
    mkdir -p "$ROOT/packages/$pkg_repo"
    XB_ARGS=("${XB_ARGS[@]}" -clonedSourcePackagesDirPath "$ROOT/packages/$pkg_repo")
  else
    XB_NOTE="the package cache is not shared until the next sync of '$ID'"
  fi
  for only in "$@"; do
    XB_ARGS=("${XB_ARGS[@]}" "-only-testing:$only")
  done
  XB_ARGS=("${XB_ARGS[@]}" "$action")
}

# A stalled SwiftPM clone over ssh otherwise hangs silently: with these defaults it dies within about a minute.
# The default applies only when GIT_SSH_COMMAND, GIT_SSH or core.sshCommand (global or system git config) is unset; no git or ssh config is replaced.
# The work dir has no .git, so only the global and system config are read: a stray parent repo cannot change the result.
git_fail_fast_env() {
  export GIT_TERMINAL_PROMPT=0
  if [ -z "${GIT_SSH_COMMAND:-}" ] && [ -z "${GIT_SSH:-}" ] && [ -z "$(git config --global --get core.sshCommand 2>/dev/null || true)" ] && [ -z "$(git config --system --get core.sshCommand 2>/dev/null || true)" ]; then
    export GIT_SSH_COMMAND='ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=15 -o ServerAliveCountMax=4'
  fi
}

# Writes the note of xb_prepare, if any, to the log.
xb_log_note() {
  [ -z "$XB_NOTE" ] || printf 'mac-env: %s\n' "$XB_NOTE" >>"$XB_LOG"
}

write_summary() {
  {
    grep -F 'error:' "$XB_LOG" || true
    grep -E 'Test Case .* failed|✘|failed \(' "$XB_LOG" || true
    tail -n 40 "$XB_LOG"
  } >"$XB_SUMMARY"
}

# print_result STAMP PASS|FAIL: the trimmed output of a finished run, the same for a foreground run and for wait.
print_result() {
  local stamp=$1
  cat "$ROOT/results/$ID/$stamp.summary" 2>/dev/null || true
  echo "STAMP: $stamp"
  echo "LOG: $ROOT/results/$ID/$stamp.log"
  echo "SUMMARY: $ROOT/results/$ID/$stamp.summary"
  echo "XCRESULT: $ROOT/results/$ID/$stamp.xcresult"
  echo "RESULT: $2"
}

# Starts the job (the internal verb __job in a fresh process: its $$ is the job pid, bash 3.2 has no BASHPID) in
# its own process group, hands the lock to it and returns, so the exit trap of this process leaves it alone.
# $1 action, $2 stamp, the rest test identifiers.
start_detached() {
  local action=$1 stamp=$2 only
  local -a jobargs
  shift 2
  jobargs=("$action" "$stamp")
  for only in "$@"; do
    jobargs=("${jobargs[@]}" --only "$only")
  done
  set -m
  (
    trap '' HUP
    export SSH_ORIGINAL_COMMAND=''
    exec bash "$SELF" __job "$ID" "${jobargs[@]}"
  ) </dev/null >/dev/null 2>&1 &
  CHILD=$!
  set +m
  printf '%s\n' "$CHILD" >"$LOCK_DIR/pid.tmp"
  mv "$LOCK_DIR/pid.tmp" "$LOCK_DIR/pid"
  printf '%s %s %s\n' "$stamp" "$CHILD" "$(now)" >"$ROOT/state/$ID.job.tmp"
  mv "$ROOT/state/$ID.job.tmp" "$ROOT/state/$ID.job"
  CHILD=''
  LOCK_HELD=0
  echo "STAMP: $stamp"
  echo "STARTED"
}

# build and test: $1 is the xcodebuild action, the rest are test identifiers for -only-testing.
run_xcodebuild() {
  local action=$1
  shift
  local work=$ROOT/work/$ID stamp result rc=0
  lock_acquire
  load_config
  ensure_dirs
  ensure_sim

  stamp=$(date -u +%Y%m%dT%H%M%SZ)-$$
  if [ "$DETACH" -eq 1 ]; then
    start_detached "$action" "$stamp" "$@"
    return 0
  fi
  xb_prepare "$action" "$stamp" "$@"
  : >"$XB_LOG"
  xb_log_note

  # caffeinate keeps the Mac awake for the run. It is a helper beside xcodebuild (not a wrapper, so xcodebuild's exit
  # status is the one read below) and ends with this process.
  caffeinate_start

  # In the background and waited for, so a signal runs the trap while xcodebuild still runs and the trap kills it.
  # Its own process group (set -m), so the trap can kill xcodebuild together with its helper processes.
  set -m
  (cd "$work" && git_fail_fast_env && exec xcodebuild "${XB_ARGS[@]}") </dev/null >>"$XB_LOG" 2>&1 &
  CHILD=$!
  set +m
  wait "$CHILD" || rc=$?
  CHILD=''

  write_summary
  if [ "$rc" -eq 0 ]; then result=PASS; else result=FAIL; fi
  printf '%s %s\n' "$stamp" "$result" >"$ROOT/state/$ID.last"

  print_result "$stamp" "$result"
  [ "$result" = PASS ]
}

# __job ID ACTION STAMP [--only TEST]...: the detached job. Globals ID, DETACH is not used. $1 action, $2 stamp.
cmd_job() {
  local action=$1 stamp=$2 work=$ROOT/work/$ID i=0 rc=0 result
  shift 2
  LOCK_DIR=$ROOT/locks/$ID.lock
  while [ "$(cat "$LOCK_DIR/pid" 2>/dev/null || true)" != "$$" ]; do
    i=$((i + 1))
    [ "$i" -le 100 ] || exit 1
    sleep 0.1
  done
  LOCK_HELD=1
  JOB=1
  JOB_STAMP=$stamp
  XB_LOG=$ROOT/results/$ID/$stamp.log
  XB_SUMMARY=$ROOT/results/$ID/$stamp.summary
  # The job's stderr goes to the log of its stamp, so an error before xcodebuild shows in what wait prints.
  if [ -d "$ROOT/results/$ID" ]; then exec 2>>"$XB_LOG"; fi
  install_traps
  # An ssh drop must not end the job: HUP stays ignored.
  trap '' HUP
  load_config
  read_udid
  [ -n "$UDID" ] || die "no simulator for '$ID'"
  xb_prepare "$action" "$stamp" "$@"
  xb_log_note
  caffeinate_start
  (cd "$work" && git_fail_fast_env && exec xcodebuild "${XB_ARGS[@]}") </dev/null >>"$XB_LOG" 2>&1 &
  CHILD=$!
  wait "$CHILD" || rc=$?
  CHILD=''

  write_summary
  if [ "$rc" -eq 0 ]; then result=PASS; else result=FAIL; fi
  printf '%s %s\n' "$stamp" "$result" >"$ROOT/state/$ID.last"
  # The lock goes before the marker: a client that sees the marker can start the next job at once.
  lock_release
  marker_write "$stamp" "$rc"
  JOB_DONE=1
}

cmd_wait() {
  local stamp m start_t deadline now_t left
  if [ -n "$WAIT_STAMP" ]; then
    stamp=$WAIT_STAMP
    m=$(marker_read "$stamp")
    if [ -z "$m" ]; then
      if ! read_job || [ "$JOB_STAMP" != "$stamp" ]; then die "no detached job for '$ID' with stamp '$stamp'"; fi
    fi
  else
    read_job || die "no detached job for '$ID'"
    stamp=$JOB_STAMP
  fi
  start_t=$(now)
  deadline=$((start_t + WAIT_TIMEOUT))
  while :; do
    m=$(marker_read "$stamp")
    if [ -z "$m" ] && ! job_pid_valid "$JOB_PID"; then
      # The job may have written its marker between the two checks.
      m=$(marker_read "$stamp")
      if [ -z "$m" ]; then
        echo "STAMP: $stamp"
        echo "REASON: job died"
        echo "RESULT: FAIL"
        exit 1
      fi
    fi
    case $m in
      '') ;;
      cancelled)
        echo "STAMP: $stamp"
        echo "REASON: cancelled"
        echo "RESULT: FAIL"
        exit 1
        ;;
      0)
        print_result "$stamp" PASS
        exit 0
        ;;
      *)
        print_result "$stamp" FAIL
        exit 1
        ;;
    esac
    now_t=$(now)
    if [ "$now_t" -ge "$deadline" ]; then
      echo "STAMP: $stamp"
      echo "RUNNING: elapsed $((now_t - JOB_START))s"
      tail -n 5 "$ROOT/results/$ID/$stamp.log" 2>/dev/null || true
      exit 5
    fi
    left=$((deadline - now_t))
    if [ "$left" -ge 2 ]; then sleep 2; else sleep "$left"; fi
  done
}

# Stops the newest detached job, only when its pid passes every check. The job's group gets the signals when the job leads
# it; a job that is not the group leader gets them alone (its trap stops xcodebuild), never a group it does not lead.
cmd_cancel() {
  local lockpid i=0 stamp led=0
  if ! read_job || [ -n "$(marker_read "$JOB_STAMP")" ]; then
    echo "CANCEL: nothing running"
    return 0
  fi
  lockpid=$(cat "$ROOT/locks/$ID.lock/pid" 2>/dev/null || true)
  if [ "$lockpid" != "$JOB_PID" ] || [ "$JOB_PID" = "$$" ] || ! job_pid_valid "$JOB_PID"; then
    echo "CANCEL: nothing running"
    return 0
  fi
  stamp=$JOB_STAMP
  if job_leads_group "$JOB_PID"; then led=1; fi
  if [ "$led" -eq 1 ]; then kill -TERM -- "-$JOB_PID" 2>/dev/null || true; else kill -TERM "$JOB_PID" 2>/dev/null || true; fi
  while pid_alive "$JOB_PID" && [ "$i" -lt 50 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  if pid_alive "$JOB_PID"; then
    if [ "$led" -eq 1 ]; then kill -KILL -- "-$JOB_PID" 2>/dev/null || true; else kill -KILL "$JOB_PID" 2>/dev/null || true; fi
    i=0
    while pid_alive "$JOB_PID" && [ "$i" -lt 20 ]; do
      sleep 0.1
      i=$((i + 1))
    done
  fi
  # Helpers that ignored TERM: only a group the job led is ours to sweep.
  if [ "$led" -eq 1 ] && kill -0 -- "-$JOB_PID" 2>/dev/null; then
    kill -KILL -- "-$JOB_PID" 2>/dev/null || true
  fi
  marker_write "$stamp" cancelled || true
  if [ "$(cat "$ROOT/locks/$ID.lock/pid" 2>/dev/null || true)" = "$JOB_PID" ]; then
    rm -rf "${ROOT:?}/locks/${ID:?}.lock"
  fi
  echo "CANCELLED: $stamp"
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
  if read_job; then
    job_probe
    case $JOB_STATE in
      running) echo "JOB: $JOB_STAMP running pid $JOB_PID elapsed $(($(now) - JOB_START))s" ;;
      *) echo "JOB: $JOB_STAMP finished $JOB_STATUS" ;;
    esac
  else
    echo "JOB: none"
  fi
}

# True when the lock of another id is held: a live pid, or a lock dir without a pid younger than 10 s.
other_lock_held() {
  local dir=$ROOT/locks/$1.lock pid m
  [ -d "$dir" ] || return 1
  pid=$(cat "$dir/pid" 2>/dev/null || true)
  case $pid in
    '') ;;
    *[!0-9]*) return 0 ;;
    *) kill -0 "$pid" 2>/dev/null; return ;;
  esac
  m=$(path_mtime "$dir")
  [ -n "$m" ] || return 0
  [ $(($(date +%s) - m)) -le 10 ]
}

# clean ID [--packages]: --packages also removes packages/REPO, unless another id of that repo is locked.
cmd_clean() {
  local leftover repo='' other_file other other_repo
  lock_acquire
  if [ "$CLEAN_PACKAGES" -eq 1 ]; then
    repo=$(cat "$ROOT/state/$ID.repo" 2>/dev/null || true)
    valid_id "$repo" || die "no known repo for '$ID' (state/$ID.repo is missing): nothing removed"
    for other_file in "$ROOT"/state/*.repo; do
      [ -f "$other_file" ] || continue
      other=${other_file##*/}
      other=${other%.repo}
      [ "$other" != "$ID" ] || continue
      other_repo=$(cat "$other_file" 2>/dev/null || true)
      [ "$other_repo" = "$repo" ] || continue
      if other_lock_held "$other"; then
        echo "mac-env: the package cache of '$repo' is in use by '$other' (locked): nothing removed" >&2
        exit 4
      fi
    done
  fi
  sim_delete
  # Leftovers of a reaper that died; we hold the lock, so none is live for this id.
  for leftover in "${ROOT:?}/locks/${ID:?}.lock.reap."*; do
    [ ! -e "$leftover" ] || rm -rf "$leftover"
  done
  rm -rf "${ROOT:?}/work/${ID:?}" "${ROOT:?}/derived/${ID:?}" "${ROOT:?}/results/${ID:?}"
  rm -f "${ROOT:?}/state/${ID:?}".*
  echo "CLEANED: $ID"
  if [ "$CLEAN_PACKAGES" -eq 1 ]; then
    rm -rf "${ROOT:?}/packages/${repo:?}"
    echo "CLEANED PACKAGES: $repo"
  fi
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
      { [ $# -eq 1 ] || { [ $# -eq 2 ] && [ "$2" = --detach ]; }; } || usage_error "build ID [--detach]"
      need_id "$1"
      [ $# -eq 1 ] || DETACH=1
      cmd_build
      ;;
    test)
      [ $# -ge 1 ] || usage_error "test ID [--only TEST]..."
      need_id "$1"
      shift
      only=()
      while [ $# -gt 0 ]; do
        if [ "$1" = --detach ] && [ "$DETACH" -eq 0 ]; then
          DETACH=1
          shift
          continue
        fi
        { [ "$1" = --only ] && [ $# -ge 2 ]; } || usage_error "test ID [--only TEST]... [--detach]"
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
    wait)
      [ $# -ge 1 ] || usage_error "wait ID [--timeout SECONDS] [--stamp STAMP]"
      need_id "$1"
      shift
      local seen_timeout=0 seen_stamp=0
      while [ $# -gt 0 ]; do
        [ $# -ge 2 ] || usage_error "wait ID [--timeout SECONDS] [--stamp STAMP]"
        case $1 in
          --timeout)
            [ "$seen_timeout" -eq 0 ] || usage_error "wait ID [--timeout SECONDS] [--stamp STAMP]"
            valid_timeout "$2" || usage_error "invalid timeout (an integer from 1 to 540)"
            WAIT_TIMEOUT=$((10#$2))
            seen_timeout=1
            ;;
          --stamp)
            [ "$seen_stamp" -eq 0 ] || usage_error "wait ID [--timeout SECONDS] [--stamp STAMP]"
            valid_stamp "$2" || usage_error "invalid stamp"
            WAIT_STAMP=$2
            seen_stamp=1
            ;;
          *) usage_error "wait ID [--timeout SECONDS] [--stamp STAMP]" ;;
        esac
        shift 2
      done
      cmd_wait
      ;;
    cancel)
      [ $# -eq 1 ] || usage_error "cancel ID"
      need_id "$1"
      cmd_cancel
      ;;
    __job)
      # Internal: started by a detached build or test. A command string from ssh never reaches it.
      [ -z "${SSH_ORIGINAL_COMMAND:-}" ] || usage_error "unknown verb"
      [ $# -ge 3 ] || usage_error "unknown verb"
      need_id "$1"
      case $2 in build-for-testing | test) ;; *) usage_error "unknown verb" ;; esac
      valid_stamp "$3" || usage_error "invalid stamp"
      local jobaction=$2 jobstamp=$3
      shift 3
      only=()
      while [ $# -gt 0 ]; do
        { [ "$1" = --only ] && [ $# -ge 2 ]; } || usage_error "unknown verb"
        valid_test "$2" || usage_error "invalid test identifier"
        only=(${only[@]+"${only[@]}"} "$2")
        shift 2
      done
      cmd_job "$jobaction" "$jobstamp" ${only[@]+"${only[@]}"}
      ;;
    status)
      [ $# -eq 1 ] || usage_error "status ID"
      need_id "$1"
      cmd_status
      ;;
    clean)
      { [ $# -eq 1 ] || { [ $# -eq 2 ] && [ "$2" = --packages ]; }; } || usage_error "clean ID [--packages]"
      need_id "$1"
      [ $# -eq 1 ] || CLEAN_PACKAGES=1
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
