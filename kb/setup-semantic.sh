#!/usr/bin/env bash
# setup-semantic.sh - install the optional local semantic search backend for the
# knowledge base: a venv, pinned packages and the embedding model. Safe to re-run.
#
# Only packages and model weights are downloaded; KB text never leaves the machine.
# Paths: KB_SEMANTIC_HOME (venv, default ~/.local/share/agent-kb) and
# KB_SEMANTIC_CACHE (model and indexes, default ~/.cache/agent-kb).

set -euo pipefail

# onnxruntime has no wheels for 3.15, so the interpreter is pinned.
PYTHON_VERSION="3.14"

script_dir="$(cd "$(dirname "$0")" && pwd)"
venv="${KB_SEMANTIC_HOME:-$HOME/.local/share/agent-kb}/venv"
python="$venv/bin/python"

command -v uv >/dev/null || { echo "uv is required (https://docs.astral.sh/uv/)" >&2; exit 1; }

found=""
if [[ -x "$python" ]]; then
  found=$("$python" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || true)
fi
if [[ "$found" == "$PYTHON_VERSION" ]]; then
  echo "venv: $venv already uses Python $PYTHON_VERSION"
else
  echo "venv: creating $venv with Python $PYTHON_VERSION"
  # Managed build: a system or Homebrew Python can be upgraded out from under the
  # venv, and some are built without SQLite extension loading.
  uv venv --clear --managed-python --python "$PYTHON_VERSION" "$venv"
fi

echo "packages: installing from $script_dir/requirements-semantic.txt"
uv pip install --python "$python" --require-hashes -r "$script_dir/requirements-semantic.txt"

echo "model: fetching into the cache (skipped by the library if present)"
PYTHONDONTWRITEBYTECODE=1 "$python" "$script_dir/kb_semantic.py" fetch-model

echo "done: $python"
