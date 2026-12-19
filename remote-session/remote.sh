#!/usr/bin/env bash
#
# The remote half of remote-session. The client sends it over ssh stdin: ssh host /bin/bash -s -- <action> <args>.
# For `start` the client puts the chosen adapter in front of it. Nothing is installed on the remote machine.
# Runs under macOS /bin/bash 3.2: no associative arrays, mapfile or ${var,,}.
#
# Actions: start, send, list, clean. State lives in $HOME/.remote-session:
#   briefs/<id>.md  the brief (staged by the client), briefs/<id>.prompt  the first prompt
#   briefs/<id>-<UTC yyyymmddHHMMSS>.md  a follow-up brief (staged by the client, typed into the pane by send)
#   run/<id>.sh     launcher run by tmux          meta/<id>.repo  repo name of the session
#   meta/<id>.adapter  adapter of the session (a missing file: send reads run/<id>.sh, see cmd_send)
#   worktrees/<id>  git worktree on branch session/<id>
set -euo pipefail
export LC_ALL=C
export PATH=/opt/homebrew/bin:$HOME/.local/bin:$PATH

STATE=$HOME/.remote-session

die() {
  echo "remote-session: $*" >&2
  exit 1
}

valid_repo() {
  case $1 in '' | [!A-Za-z0-9]* | *[!A-Za-z0-9_-]*) return 1 ;; esac
}

valid_slug() {
  case $1 in '' | [!a-z0-9]* | *[!a-z0-9-]*) return 1 ;; esac
}

valid_id() {
  local ts=${1##*-}
  case $ts in '' | *[!0-9]*) return 1 ;; esac
  [ "${#ts}" -eq 14 ] || return 1
  [ "$1" != "$ts" ] || return 1
  valid_slug "${1%-*}"
}

valid_ref() {
  case $1 in '' | -* | *..* | *[!A-Za-z0-9._/-]*) return 1 ;; esac
}

valid_path() {
  case $1 in /* ) ;; *) return 1 ;; esac
  case $1 in *..* | *[!A-Za-z0-9._/-]*) return 1 ;; esac
}

session_running() {
  tmux has-session -t "=rs-$1" 2>/dev/null
}

# Idle: the pane shows no busy or dialog marker anywhere ("esc to interrupt" while it works, "Esc to cancel" or
# "Enter to confirm" in a dialog, a numbered choice on a prompt line) and its last 8 non-blank lines hold an input
# prompt line (">" or "❯", as in the claude TUI input box). The markers are looked for in the whole pane because the
# todo list sits between the spinner line and the input box. Only the visible pane is captured (no -S history), so
# a marker that scrolled out of the screen cannot keep the session busy.
pane_idle() {
  local pane
  pane=$(tmux capture-pane -p -J -t "=rs-$1:" 2>/dev/null | grep -v '^[[:space:]]*$' || true)
  printf '%s\n' "$pane" | grep -Eqi 'esc to (interrupt|cancel)|enter to confirm' && return 1
  printf '%s\n' "$pane" | grep -Eq '^( |│)*(>|❯) +[0-9]+\.' && return 1
  printf '%s\n' "$pane" | tail -n 8 | grep -Eq '^( |│)*(>|❯)( |│|$)'
}

# Sets repo_base, repo, id, base, adapter, agent_cmd_b64, brief_name and force from "--key value" pairs.
parse_args() {
  repo_base='' repo='' id='' base='origin/main' adapter='' agent_cmd_b64='' brief_name='' force=''
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || die "missing value for $1"
    case $1 in
      --repo-base) repo_base=$2 ;;
      --repo) repo=$2 ;;
      --id) id=$2 ;;
      --base) base=$2 ;;
      --adapter) adapter=$2 ;;
      --agent-cmd-b64) agent_cmd_b64=$2 ;;
      --brief-name) brief_name=$2 ;;
      --force) force=$2 ;;
      *) die "unknown option $1" ;;
    esac
    shift 2
  done
}

decode_b64() {
  base64 -d 2>/dev/null || base64 -D
}

cmd_start() {
  parse_args "$@"
  valid_path "$repo_base" || die "invalid repo base"
  valid_repo "$repo" || die "invalid repo name '$repo'"
  valid_id "$id" || die "invalid id '$id'"
  valid_ref "$base" || die "invalid base ref '$base'"

  local repo_dir=$repo_base/$repo
  local brief=$STATE/briefs/$id.md prompt=$STATE/briefs/$id.prompt
  local launcher=$STATE/run/$id.sh worktree=$STATE/worktrees/$id
  local branch=session/$id created_worktree=0 created_branch=0 started=0

  # Whatever fails before the session runs leaves nothing behind but a refused id.
  # shellcheck disable=SC2329
  abort_start() {
    [ "$started" -eq 1 ] && return 0
    if [ "$created_worktree" -eq 1 ]; then
      git -C "$repo_dir" worktree remove --force "$worktree" >/dev/null 2>&1 || true
    fi
    if [ "$created_branch" -eq 1 ]; then
      git -C "$repo_dir" branch -D "$branch" >/dev/null 2>&1 || true
    fi
    rm -f "$brief" "$prompt" "$launcher" "$STATE/meta/$id.repo" "$STATE/meta/$id.adapter"
  }
  # A taken id means the files below belong to a running session: refuse before the trap exists, so it removes nothing.
  [ ! -e "$worktree" ] || die "worktree for $id already exists"
  ! session_running "$id" || die "tmux session rs-$id already exists"
  trap abort_start EXIT

  [ -d "$repo_dir" ] || die "no repo '$repo' under the repo base"
  [ -f "$brief" ] || die "brief not staged at $brief"

  if ! type adapter_command >/dev/null 2>&1; then
    local adapter_file
    adapter_file=$(dirname "${BASH_SOURCE[0]:-.}")/adapters/$adapter.sh
    [ -f "$adapter_file" ] || die "adapter '$adapter' is not loaded"
    # shellcheck source=/dev/null
    . "$adapter_file"
  fi

  mkdir -p "$STATE/worktrees" "$STATE/run" "$STATE/meta"

  # Only the remote-tracking refs change in the main checkout; its files and branch stay as they are.
  GIT_TERMINAL_PROMPT=0 git -C "$repo_dir" fetch origin </dev/null
  git -C "$repo_dir" rev-parse --verify --quiet "$base^{commit}" >/dev/null || die "base ref '$base' not found in $repo"
  git -C "$repo_dir" worktree add --no-track -b "$branch" "$worktree" "$base" </dev/null
  created_worktree=1
  created_branch=1
  echo "$repo" >"$STATE/meta/$id.repo"
  echo "$adapter" >"$STATE/meta/$id.adapter"

  printf '%s\n' "Read the brief at $brief and the repo's AGENTS.md/CLAUDE.md, then follow the brief. You work only in this worktree on branch $branch. Do not touch other worktrees or the main checkout. Commit small commits on this branch. Push only this branch and only when I ask. Never push main, never open or merge a PR unless I ask." >"$prompt"

  export RS_ID=$id RS_WORKTREE=$worktree RS_BRIEF=$brief RS_PROMPT=$prompt
  RS_AGENT_CMD=''
  [ -z "$agent_cmd_b64" ] || RS_AGENT_CMD=$(printf '%s' "$agent_cmd_b64" | decode_b64)
  export RS_AGENT_CMD

  local command_line caffeinate=''
  command_line=$(adapter_command) || die "adapter '$adapter' gave no command"
  ! command -v caffeinate >/dev/null 2>&1 || caffeinate='caffeinate -i '
  {
    echo '#!/bin/bash'
    printf 'export PATH=%q\n' "$PATH"
    printf 'cd %q\n' "$worktree"
    printf 'exec %s%s\n' "$caffeinate" "$command_line"
  } >"$launcher"

  tmux new-session -d -x 200 -y 50 -s "rs-$id" -c "$worktree" "/bin/bash $(printf '%q' "$launcher")" \; \
    set-option -w -t "=rs-$id:" remain-on-exit failed </dev/null
  started=1
  trap - EXIT

  adapter_access "rs-$id" || true
  if [ "${ADAPTER_AUTO_ATTACH:-0}" = 1 ]; then
    echo "attach: yes"
  else
    echo "attach: no"
  fi
}

# The staged follow-up brief is removed unless the line naming it was typed.
cmd_send() {
  parse_args "$@"
  valid_id "$id" || die "invalid id '$id'"
  local stamp=${brief_name#"$id"-}
  stamp=${stamp%.md}
  case $stamp in '' | *[!0-9]*) die "invalid brief name '$brief_name'" ;; esac
  [ "${#stamp}" -eq 14 ] && [ "$brief_name" = "$id-$stamp.md" ] || die "invalid brief name '$brief_name'"

  local staged=$STATE/briefs/$brief_name target="=rs-$id:" session_adapter='' message
  [ -f "$staged" ] || die "brief not staged at $staged"
  trap 'rm -f "$staged"' EXIT

  [ -f "$STATE/meta/$id.repo" ] || die "unknown session $id (see: remote-session list)"
  if [ -f "$STATE/meta/$id.adapter" ]; then
    session_adapter=$(cat "$STATE/meta/$id.adapter")
  elif [ -f "$STATE/run/$id.sh" ] && grep -Eq '(^|[[:space:]])claude remote-control([[:space:]]|$)' "$STATE/run/$id.sh"; then
    session_adapter=claude
  else
    die "refusing: session $id has no adapter record and its launcher does not tell which agent runs; if it is a tui session, record that on the remote machine with: echo tui > $STATE/meta/$id.adapter (--force does not skip this)"
  fi
  [ "$session_adapter" = tui ] || die "refusing: session $id runs the $session_adapter adapter; send works for the tui adapter only"
  session_running "$id" || die "refusing: no tmux session rs-$id is running (start a new one with: remote-session start)"
  if [ -z "$force" ]; then
    pane_idle "$id" || die "refusing: the pane of rs-$id is not idle at its prompt (the agent is working or waits at a dialog; look with: remote-session attach $id, or skip this check with --force)"
  fi

  message="Read the brief at $staged and follow it. You run on this machine: use local commands, not ssh."
  tmux send-keys -t "$target" C-u
  tmux send-keys -t "$target" -l -- "$message"
  tmux send-keys -t "$target" Enter
  trap - EXIT
  echo "$staged"
}

cmd_list() {
  local sessions dir id found=0 branch state
  sessions=$(tmux list-sessions -F '#{session_name}' 2>/dev/null || true)

  for dir in "$STATE"/worktrees/*; do
    [ -d "$dir" ] || continue
    id=${dir##*/}
    state=none
    case "
$sessions
" in *"
rs-$id
"*) state=running ;; esac
    branch=$(git -C "$dir" branch --show-current 2>/dev/null || true)
    printf '%s\ttmux=%s\tbranch=%s\t%s\n' "$id" "$state" "$branch" "$dir"
    found=1
  done

  for id in $sessions; do
    case $id in rs-*) ;; *) continue ;; esac
    [ -d "$STATE/worktrees/${id#rs-}" ] && continue
    printf '%s\ttmux=running\tno worktree\n' "${id#rs-}"
    found=1
  done
  [ "$found" -eq 1 ] || echo "no sessions"
}

cmd_clean() {
  parse_args "$@"
  valid_path "$repo_base" || die "invalid repo base"
  valid_id "$id" || die "invalid id '$id'"

  local worktree=$STATE/worktrees/$id branch=session/$id repo repo_dir remotes
  [ -f "$STATE/meta/$id.repo" ] || die "unknown session $id"
  repo=$(cat "$STATE/meta/$id.repo")
  valid_repo "$repo" || die "invalid repo name in the session record"
  repo_dir=$repo_base/$repo
  [ -d "$repo_dir" ] || die "no repo '$repo' under the repo base"

  ! session_running "$id" || die "refusing: tmux session rs-$id is still running (end it: tmux kill-session -t =rs-$id)"

  if [ -e "$worktree" ]; then
    [ -z "$(git -C "$worktree" status --porcelain)" ] || die "refusing: worktree has uncommitted or untracked files ($worktree)"
  fi
  if git -C "$repo_dir" rev-parse --verify --quiet "refs/heads/$branch" >/dev/null; then
    remotes=$(git -C "$repo_dir" branch -r --contains "refs/heads/$branch")
    [ -n "$remotes" ] || die "refusing: branch $branch has commits that are on no remote branch"
  fi

  [ ! -e "$worktree" ] || git -C "$repo_dir" worktree remove "$worktree"
  # -D, because -d would compare with the main checkout's HEAD; the check above proved the commits are on a remote branch.
  if git -C "$repo_dir" rev-parse --verify --quiet "refs/heads/$branch" >/dev/null; then
    git -C "$repo_dir" branch -D "$branch"
  fi
  git -C "$repo_dir" worktree prune
  echo "cleaned $id"
}

main() {
  local action=${1:-}
  [ $# -eq 0 ] || shift
  case $action in
    start) cmd_start "$@" ;;
    send) cmd_send "$@" ;;
    list) cmd_list ;;
    clean) cmd_clean "$@" ;;
    *) die "unknown action '$action'" ;;
  esac
}

# One line, so bash has read the whole script from stdin before any command can consume it.
main "$@"; exit $?
