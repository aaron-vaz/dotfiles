#!/bin/bash
# SessionStart: put the KB context a session needs up front into context.
#   A) brief lines for the current project (shell only, so it survives any
#      Python problem);
#   B) mandatory rules, then project navigation, from separate kb_context.py
#      calls, so slow or failing navigation cannot lose the rules.
# Never blocks startup: ALWAYS exits 0, and every failure just drops output.
#
# Env: KB_ROOT, KB_HOOK_PYTHON, KB_HOOK_TIMEOUT (seconds, per Python call),
# KB_HOOK_DEADLINE (seconds from hook start for all Python calls together),
# KB_CONTEXT_BUDGET / KB_NAV_BUDGET / KB_PRIVATE_DIR (read by kb_context.py).
set +e

KB_ROOT="${KB_ROOT:-$HOME/.agents/kb}"
PY="${KB_HOOK_PYTHON:-python3}"
LIMIT="${KB_HOOK_TIMEOUT:-5}"
# Under this hook's timeout in settings.json (15): a killed hook prints nothing.
DEADLINE="${KB_HOOK_DEADLINE:-12}"
export PYTHONDONTWRITEBYTECODE=1

# Drain stdin even without jq, so the writer never sees a closed pipe.
INPUT=""
[[ -t 0 ]] || INPUT="$(cat 2>/dev/null)"
CWD=""
if [[ -n "$INPUT" ]] && command -v jq >/dev/null 2>&1; then
  CWD="$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)"
fi
[[ -n "$CWD" && -d "$CWD" ]] || CWD="$PWD"

# The common git dir names the main repository from nested dirs and linked
# worktrees alike. An inherited GIT_DIR would override -C.
COMMON="$(unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
  git -C "$CWD" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
PROJECT=""
# git older than 2.31 echoes the unknown flag back instead of failing.
if [[ "$COMMON" == /* && "$COMMON" != *$'\n'* ]]; then
  PROJECT="${COMMON##*/}"
  if [[ "$PROJECT" == ".git" ]]; then
    PROJECT="${COMMON%/.git}"
    PROJECT="${PROJECT##*/}"
  else
    PROJECT="${PROJECT%.git}"
  fi
fi
[[ -n "$PROJECT" ]] || PROJECT="$(basename "$CWD")"
[[ -n "$PROJECT" ]] || exit 0

BRIEF="$("$KB_ROOT/search-kb.sh" --project "$PROJECT" --brief 2>/dev/null | head -8)"
if [[ -n "$BRIEF" ]]; then
  echo "## KB entries possibly relevant to repo '$PROJECT' — ask the user which (if any) to load in full via search-kb.sh --full, do not dump all of them:"
  echo "$BRIEF"
fi

# timeout(1) is not part of macOS. The watchdog must not hold the hook's stdout,
# or startup would wait for its sleep.
guarded() {
  local pid watchdog rc limit
  limit=$((DEADLINE - SECONDS))
  ((limit > 0)) || return 124
  ((limit < LIMIT)) || limit="$LIMIT"
  "$@" &
  pid=$!
  (
    trap 'kill "$sleeper" 2>/dev/null; exit 0' TERM
    sleep "$limit" &
    sleeper=$!
    wait "$sleeper" && kill -9 "$pid"
  ) </dev/null >/dev/null 2>&1 &
  watchdog=$!
  wait "$pid"
  rc=$?
  kill "$watchdog" 2>/dev/null
  wait "$watchdog" 2>/dev/null
  return "$rc"
}

[[ -f "$KB_ROOT/kb_context.py" ]] || exit 0
command -v "$PY" >/dev/null 2>&1 || exit 0
guarded "$PY" -c 'import sys; sys.exit(sys.version_info < (3, 9))' >/dev/null 2>&1 || exit 0

context() {  # mandatory | nav
  guarded "$PY" -B "$KB_ROOT/kb_context.py" "$1" --kb-root "$KB_ROOT" --project="$PROJECT" 2>/dev/null
}

# Captured first: a run that dies half way must not leave partial context.
# A blank line goes before whatever follows earlier output.
SHOWN="$BRIEF"
for part in mandatory nav; do
  if EXTRA="$(context "$part")" 2>/dev/null && [[ -n "$EXTRA" ]]; then
    [[ -n "$SHOWN" ]] && echo ""
    printf '%s\n' "$EXTRA"
    SHOWN=1
  fi
done
exit 0
