"""Claude Code adapter for the eval runner."""

from __future__ import annotations

import json
import shutil
import subprocess
from dataclasses import dataclass
from pathlib import Path

import procs
import safefs

NAME = "claude"
REQUIRES_SANDBOX = True

_TOKEN_ENV = "CLAUDE_CODE_OAUTH_TOKEN"
_TOKEN_FILE = "claude-token"
_INSTALL_TIMEOUT_S = 120

# The runner holds the secret in a proxy; the agent gets a per-run dummy under the same variable name,
# which is the name that makes claude send the OAuth beta header.
API_PROXY = {
    "upstream": "https://api.anthropic.com",
    "secret": _TOKEN_ENV,
    "token_env": _TOKEN_ENV,
    "url_env": "ANTHROPIC_BASE_URL",
}


def _binary_link() -> Path:
    found = shutil.which("claude")
    if found:
        return Path(found).absolute()

    fallback = Path.home() / ".local" / "bin" / "claude"
    if not fallback.exists():
        raise RuntimeError("claude binary not found on PATH or in ~/.local/bin")

    return fallback


@dataclass(frozen=True)
class _Pin:
    link: Path
    real: Path
    version: str


_pinned: _Pin | None = None


def _version_of(binary: Path) -> str:
    try:
        done = subprocess.run(
            [str(binary), "--version"],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            errors="replace",
            check=True,
            timeout=30,
        )
    except (OSError, ValueError, subprocess.SubprocessError):
        return "unknown"
    return done.stdout.strip() or "unknown"


def prepare() -> None:
    """Pins the binary and its version: an auto-update during an invocation must not mix versions."""
    global _pinned
    link = _binary_link()
    real = link.resolve()
    _pinned = _Pin(link, real, _version_of(real))


def _pin() -> _Pin:
    if _pinned is None:
        prepare()
    return _pinned


def _binary() -> Path:
    return _pin().real


def load_secrets(config_dir: Path) -> dict[str, str]:
    path = Path(config_dir) / _TOKEN_FILE
    if not path.is_file():
        raise RuntimeError(f"missing token file: {path}")
    if path.stat().st_mode & 0o077:
        raise RuntimeError(f"token file is group/other accessible, run: chmod 600 {path}")

    token = "".join(path.read_text().split())
    if not token:
        raise RuntimeError(f"empty token file: {path}")

    return {_TOKEN_ENV: token}


def install(run: Path, arm: str, env: dict, prefix: list[str]) -> None:
    script = Path(run) / "repo" / "claude" / "install.sh"
    try:
        done = procs.run([*prefix, "bash", str(script)], env, run, _INSTALL_TIMEOUT_S)
    except subprocess.TimeoutExpired as error:
        raise RuntimeError(f"claude/install.sh timed out after {_INSTALL_TIMEOUT_S} s") from error
    if done.returncode != 0:
        raise RuntimeError(f"claude/install.sh exited {done.returncode}: {done.stderr[-2000:]}")


def strip(run: Path, env: dict) -> None:
    run = Path(run)
    for name in ("CLAUDE.md", "AGENTS.md", "persona.md", "rules", "hooks"):
        safefs.remove(run, f"home/.claude/{name}")

    # install.sh links it into the repo copy
    settings_path = "home/.claude/settings.json"
    settings = json.loads(safefs.read_bytes(run, settings_path, follow=True))
    for key in ("hooks", "statusLine", "subagentStatusLine"):
        settings.pop(key, None)
    # drop the symlink first, otherwise the write is refused
    safefs.remove(run, settings_path)
    safefs.write_bytes(run, settings_path, (json.dumps(settings, indent=2) + "\n").encode())

    # the agent can read the repo copy, so the instructions must go from there too
    for name in ("CLAUDE.md", "AGENTS.md", "persona.md", "rules", "hooks"):
        safefs.remove(run, f"repo/claude/.claude/{name}")
    for name in ("AGENTS.md", "agents.d"):
        safefs.remove(run, f"repo/opencode/.opencode/{name}")


def agent_executables() -> list[Path]:
    return [_binary()]


def sandbox_read_allow() -> list[Path]:
    link, real = _pin().link, _binary()
    # an app bundle needs its Info.plist and signature, not only the executable
    for parent in real.parents:
        if parent.suffix == ".app" and real.relative_to(parent).parts[:2] == ("Contents", "MacOS"):
            return [parent, link]
    # plain native installs are <root>/versions/<version>; any other layout only needs the binary itself
    root = real.parent.parent if real.parent.name == "versions" else real
    return [root, link]


def build_command(prompt: str, model: str, run: Path, credentials: dict) -> tuple[list[str], dict]:
    argv = [
        str(_binary()),
        "-p", prompt,
        "--model", model,
        "--no-session-persistence",
        "--strict-mcp-config",
        "--max-budget-usd", "0.5",
        "--output-format", "json",
        # variadic: keep last so it cannot swallow another argument
        "--allowedTools", "Bash", "Read", "Write", "Edit", "Glob", "Grep",
    ]
    extra_env = {
        **credentials,
        "CLAUDE_CODE_TMPDIR": str(Path(run) / "tmp"),
        "DISABLE_AUTOUPDATER": "1",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    }
    return argv, extra_env


def parse_result(exit_code: int, stdout: str, stderr: str) -> dict:
    try:
        data = json.loads(stdout)
    except ValueError:
        data = None
    if not isinstance(data, dict):
        return {
            "answer": "",
            "invalid": True,
            "reason": f"bad JSON output (exit {exit_code})",
            "cost_usd": None,
            "denials": [],
        }

    denials = data.get("permission_denials") or []
    reason = ""
    if exit_code != 0:
        reason = f"exit {exit_code} (subtype {data.get('subtype')})"
    elif data.get("is_error"):
        reason = f"is_error (subtype {data.get('subtype')})"
    elif data.get("subtype") != "success":
        reason = f"subtype {data.get('subtype')}"

    return {
        "answer": str(data.get("result") or ""),
        "invalid": bool(reason),
        "reason": reason,
        "cost_usd": data.get("total_cost_usd"),
        "denials": denials,
    }


def version() -> str:
    try:
        return _pin().version
    except (OSError, RuntimeError):
        return "unknown"


def canary_hook_evidence(run: Path) -> bool:
    try:
        canary = safefs.read_bytes(Path(run), "work/canary.txt")
        # written by the inline PostToolUse Bash hook: claude waits for it, unlike the async audit hook
        log = safefs.read_bytes(Path(run), "home/.claude/command-log.txt")
    except FileNotFoundError:
        return False

    nonce = canary.strip()
    return bool(nonce) and nonce in log
