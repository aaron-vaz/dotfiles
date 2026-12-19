#!/usr/bin/env bash
#
# The remote half of remote-session. The client sends it over ssh stdin: ssh host /bin/bash -s -- <action> <args>.
# For `start` the client puts the chosen adapter in front of it. Nothing is installed on the remote machine.
# Runs under macOS /bin/bash 3.2: no associative arrays, mapfile or ${var,,}.
#
# Actions: start, list, clean. State lives in $HOME/.remote-session:
#   briefs/<id>.md  the brief (staged by the client), briefs/<id>.prompt  the first prompt
#   run/<id>.sh     launcher run by tmux          meta/<id>.repo  repo name of the session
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

# Sets repo_base, repo, id, base, adapter and agent_cmd_b64 from "--key value" pairs.
parse_args() {
  repo_base='' repo='' id='' base='origin/main' adapter='' agent_cmd_b64=''
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || die "missing value for $1"
    case $1 in
      --repo-base) repo_base=$2 ;;
      --repo) repo=$2 ;;
      --id) id=$2 ;;
      --base) base=$2 ;;
      --adapter) adapter=$2 ;;
      --agent-cmd-b64) agent_cmd_b64=$2 ;;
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
    rm -f "$brief" "$prompt" "$launcher" "$STATE/meta/$id.repo"
  }
  trap abort_start EXIT

  [ -d "$repo_dir" ] || die "no repo '$repo' under the repo base"
  [ -f "$brief" ] || die "brief not staged at $brief"
  [ ! -e "$worktree" ] || die "worktree for $id already exists"
  ! session_running "$id" || die "tmux session rs-$id already exists"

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
    list) cmd_list ;;
    clean) cmd_clean "$@" ;;
    *) die "unknown action '$action'" ;;
  esac
}

# One line, so bash has read the whole script from stdin before any command can consume it.
main "$@"; exit $?
