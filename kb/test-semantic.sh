#!/usr/bin/env bash
# Tests for kb_semantic.py with the deterministic fake embedder. Needs the venv
# from setup-semantic.sh (KB_SEMANTIC_PYTHON overrides it); it is only run
# deliberately, so a missing venv is a failure rather than a skip.

set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
python="${KB_SEMANTIC_PYTHON:-$HOME/.local/share/agent-kb/venv/bin/python}"
[[ -x "$python" ]] || { echo "no venv python at $python - run $script_dir/setup-semantic.sh" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/home" "$tmp/tmp"

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
cd "$tmp"
HOME="$tmp/home" TMPDIR="$tmp/tmp" KB_SEMANTIC_CACHE="$tmp/cache" KB_SEMANTIC_EMBEDDER=fake \
  GIT_CONFIG_GLOBAL=/dev/null GIT_CEILING_DIRECTORIES="$tmp" PYTHONDONTWRITEBYTECODE=1 \
  "$python" -B "$script_dir/test_kb_semantic.py" "$@"
