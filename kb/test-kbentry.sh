#!/usr/bin/env bash
# Runs test_kbentry.py in a throwaway HOME. PYTHON picks the interpreter:
#   PYTHON=/path/to/python kb/test-kbentry.sh
set -euo pipefail

kb_dir=$(cd "$(dirname "$0")" && pwd -P)
# Resolved before HOME changes: version manager shims look themselves up under it.
python=$("${PYTHON:-python3}" -c 'import sys; print(sys.executable)')

# The physical path, because git compares ceiling directories after symlinks.
sandbox=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$sandbox"' EXIT
mkdir "$sandbox/home" "$sandbox/tmp"

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR KB_ROOT
export HOME="$sandbox/home" TMPDIR="$sandbox/tmp" XDG_CONFIG_HOME="$sandbox/home/.config"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$sandbox"
# No __pycache__ in the repo.
export PYTHONDONTWRITEBYTECODE=1

"$python" -V
cd "$kb_dir"
"$python" -W error::DeprecationWarning -m unittest test_kbentry
