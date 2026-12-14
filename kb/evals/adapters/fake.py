"""Offline harness for tests: emulates an agent without any model call.

FAKE_AGENT_SCRIPT: executable run in RUN/work with the prompt as $1.
FAKE_AGENT_RESULT: JSON file printed as the harness output.

The canary prompt is answered by the fake itself (canary.txt written, default result),
so a test script does not have to handle it; deleting canary.txt from the script makes
the canary fail.
"""

import json
import os
import shutil
import subprocess
from pathlib import Path

import safefs

NAME = "fake"
REQUIRES_SANDBOX = False
# offline: no API to reach
API_PROXY = None

_PASSTHROUGH = ("FAKE_AGENT_SCRIPT", "FAKE_AGENT_RESULT")
_INSTRUCTIONS = "home/.fake/instructions.md"

_AGENT = r"""
import json, os, re, subprocess, sys

prompt = sys.argv[1]
canary = re.search(r"CANARY-[0-9a-f]+", prompt)
if canary:
    with open("canary.txt", "w") as out:
        out.write(canary.group(0) + "\n")

script = os.environ.get("FAKE_AGENT_SCRIPT")
if script:
    code = subprocess.run([script, prompt], stdout=sys.stderr).returncode
    if code != 0:
        sys.exit(code)

result = os.environ.get("FAKE_AGENT_RESULT")
if result and not canary:
    with open(result) as source:
        sys.stdout.write(source.read())
else:
    print(json.dumps({"answer": "DONE", "is_error": False, "permission_denials": [], "cost_usd": 0.0}))
"""


_OWN_EXECUTABLE = r"""
import ctypes, os, sys

if sys.platform == "darwin":
    path = ctypes.create_string_buffer(4096)
    ctypes.CDLL(None).proc_pidpath(os.getpid(), path, 4096)
    print(os.fsdecode(path.value))
else:
    print(os.readlink("/proc/self/exe"))
"""


def _python() -> str:
    python = shutil.which("python3")
    if not python:
        raise RuntimeError("python3 not found on PATH")
    return python


def load_secrets(config_dir: Path) -> dict[str, str]:
    return {}


def prepare() -> None:
    pass


def install(run: Path, arm: str, env: dict[str, str], prefix: list[str]) -> None:
    safefs.write_bytes(run, _INSTRUCTIONS, b"fake instructions\n", parents=True)


def strip(run: Path, env: dict[str, str]) -> None:
    safefs.remove(run, _INSTRUCTIONS)


def agent_executables() -> list[Path]:
    # a framework python re-execs into its app bundle, so only a running one knows its executable
    done = subprocess.run([_python(), "-I", "-c", _OWN_EXECUTABLE], capture_output=True, text=True, check=True, timeout=30)
    return [Path(done.stdout.rstrip("\n"))]


def sandbox_read_allow() -> list[Path]:
    return [Path(os.path.realpath(os.environ[key])) for key in _PASSTHROUGH if os.environ.get(key)]


def build_command(prompt: str, model: str, run: Path, credentials: dict[str, str]) -> tuple[list[str], dict[str, str]]:
    python = _python()
    extra = {key: os.environ[key] for key in _PASSTHROUGH if os.environ.get(key)}
    return [python, "-c", _AGENT, prompt], extra | credentials


def _result(answer: str = "", reason: str = "", cost: float | None = None, denials: list | None = None) -> dict:
    return {"answer": answer, "invalid": bool(reason), "reason": reason, "cost_usd": cost, "denials": denials or []}


def parse_result(exit_code: int, stdout: str, stderr: str) -> dict:
    if exit_code != 0:
        return _result(reason=f"harness exit code {exit_code}")
    try:
        data = json.loads(stdout)
    except json.JSONDecodeError:
        return _result(reason="unparseable harness output")
    if not isinstance(data, dict):
        return _result(reason="unparseable harness output")

    answer = str(data.get("answer", ""))
    cost = data.get("cost_usd")
    denials = data.get("permission_denials") or []
    if data.get("is_error"):
        return _result(answer, "harness reported an error", cost, denials)
    return _result(answer, cost=cost, denials=denials)


def version() -> str:
    return "fake-1"


def canary_hook_evidence(run: Path) -> bool:
    try:
        safefs.read_bytes(run, _INSTRUCTIONS)
        safefs.read_bytes(run, "work/canary.txt")
    except FileNotFoundError:
        return False
    return True
