"""Runs a command in its own process group, and kills the whole group when the command ends."""

from __future__ import annotations

import os
import signal
import subprocess
import time
from pathlib import Path

DRAIN_TIMEOUT_S = 5
EXIT_POLL_S = 0.2


def kill_group(process: subprocess.Popen) -> None:
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass


def drain(process: subprocess.Popen) -> tuple[bytes, bytes]:
    try:
        return process.communicate(timeout=DRAIN_TIMEOUT_S)
    except subprocess.TimeoutExpired as error:
        # a child in its own session still holds the pipes: keep what arrived and stop reading
        process.stdout.close()
        process.stderr.close()
        process.wait()
        return error.stdout or b"", error.stderr or b""


def execute(command: list[str], env: dict[str, str], cwd: Path, timeout: float) -> tuple[int, str, str, bool]:
    process = subprocess.Popen(
        command, env=env, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, start_new_session=True,
    )
    deadline = time.monotonic() + timeout
    timed_out = False
    try:
        while True:
            try:
                out, err = process.communicate(timeout=max(0, min(EXIT_POLL_S, deadline - time.monotonic())))
                break
            except subprocess.TimeoutExpired:
                exited = process.poll() is not None
                if not exited and time.monotonic() < deadline:
                    continue
                # the exit code of an exited command counts, even if something it started still holds the pipes
                timed_out = not exited
                kill_group(process)
                out, err = drain(process)
                break
    finally:
        # Kills this process group only. A child that starts its own session can outlive it
        # (and the tripwire snapshot); its writes stay sandboxed.
        kill_group(process)
    return process.returncode, out.decode(errors="replace"), err.decode(errors="replace"), timed_out


def run(command: list[str], env: dict[str, str], cwd: Path, timeout: float) -> subprocess.CompletedProcess:
    """Like subprocess.run with captured output, but no child in the group survives the call."""
    code, out, err, timed_out = execute(command, env, cwd, timeout)
    if timed_out:
        raise subprocess.TimeoutExpired(command, timeout)
    return subprocess.CompletedProcess(command, code, out, err)
