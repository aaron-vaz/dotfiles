"""Shared helpers for the offline eval tests. Nothing here calls a model."""

import os
import shutil
import subprocess
import tempfile
from pathlib import Path

EVAL_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = EVAL_DIR.parents[1]


def temp_dir(test) -> Path:
    path = Path(os.path.realpath(tempfile.mkdtemp(prefix="evals-test-")))
    test.addCleanup(shutil.rmtree, path, ignore_errors=True)
    return path


def git(tree: Path, *args: str) -> str:
    # The user's global config may sign commits or have no identity.
    command = [
        "git", "-C", str(tree), "-c", "user.name=t", "-c", "user.email=t@example.invalid",
        "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", *args,
    ]
    return subprocess.run(command, capture_output=True, text=True, check=True).stdout


def commit_all(tree: Path) -> None:
    git(tree, "init", "-q")
    git(tree, "add", "-A")
    git(tree, "commit", "-qm", "initial")


def write_script(path: Path, body: str) -> Path:
    path.write_text("#!/usr/bin/env bash\nset -euo pipefail\n" + body)
    path.chmod(0o755)
    return path
