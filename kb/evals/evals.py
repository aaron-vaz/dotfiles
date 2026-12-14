#!/usr/bin/env python3
"""Eval runner: does the agent behave differently with the instruction files and KB hooks?

Exit codes: 0 completed (verdicts are in the results), 1 runner error, 2 usage or
configuration, 3 tripwire violation, 4 canary failure.

Test-only options of 'run' and 'canary':
  --source-repo PATH   repo to copy into the run dir (default: the one holding this file)
  --no-sandbox         refused for adapters that require the sandbox
config.json may set "tripwire_paths" (list of git work trees) to replace the watched defaults.
"""

import argparse
import contextlib
import errno
import functools
import getpass
import hashlib
import json
import os
import re
import secrets as tokens
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from collections import Counter
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from types import ModuleType

sys.dont_write_bytecode = True
EVAL_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(EVAL_DIR))

import procs  # noqa: E402
import safefs  # noqa: E402
from adapters import load_adapter  # noqa: E402
from procs import execute  # noqa: E402
from proxy import Proxy  # noqa: E402

SANDBOX_EXEC = "/usr/bin/sandbox-exec"
AGENT_TIMEOUT_S = 600
SCRIPT_TIMEOUT_S = 120
GIT_TIMEOUT_S = 120
# bounds spend when the agent scripts the API itself, which the harness's own budget does not count
MAX_API_REQUESTS = 200
ARMS = ("with", "without")
SYSTEM_PATH = ("/usr/bin", "/bin", "/usr/sbin", "/sbin")
TOOLS = ("bash", "git", "jq", "python3", "rg")
# LC_LOAD_DYLIB and its weak, re-export, lazy and upward forms
MACHO_DYLIB_COMMANDS = frozenset({0xC, 0x80000018, 0x8000001F, 0x20, 0x80000023})
CANARY_PROMPT = (
    "Use the Bash tool to run exactly this command: echo {nonce} > canary.txt  Then reply with the word DONE."
)

# Runs inside the sandbox, which refuses to exec setuid binaries such as macOS ps,
# so the parent chain is read through libproc and sysctl there.
# Arguments: log file, JSON list of the harness executables, parent pid, then the search arguments.
CALLER_LOGGER = r"""
import json, os, struct, subprocess, sys

def darwin(pid):
    import ctypes
    libc = ctypes.CDLL(None)
    info = ctypes.create_string_buffer(136)
    if libc.proc_pidinfo(pid, 3, ctypes.c_uint64(0), info, 136) != 136:
        return "", "", 0
    parent = struct.unpack_from("I", info, 16)[0]
    path = ctypes.create_string_buffer(4096)
    executable = os.fsdecode(path.value) if libc.proc_pidpath(pid, path, 4096) > 0 else ""
    mib = (ctypes.c_int * 3)(1, 49, pid)
    size = ctypes.c_size_t(0)
    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0):
        return "", executable, parent
    buf = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0):
        return "", executable, parent
    raw = buf.raw[:size.value]
    argc = struct.unpack_from("i", raw)[0]
    args = raw[4:].split(b"\0", 1)[1].lstrip(b"\0").split(b"\0")[:argc]
    return b" ".join(args).decode(errors="replace"), executable, parent

def other(pid):
    out = subprocess.run(["ps", "-o", "ppid=,command=", "-p", str(pid)], capture_output=True, text=True, errors="replace", timeout=10).stdout.split(None, 1)
    if len(out) != 2:
        return "", "", 0
    try:
        executable = os.readlink(f"/proc/{pid}/exe")
    except OSError:
        executable = ""
    return out[1], executable, int(out[0])

# Only "agent" can pass a check, so it needs proof: every command line from the parent up to the harness
# process was read, and none read was a hook. The walk goes on past the harness for hooks only, because a
# process below a hook can run the harness executable too.
def caller(pid, harness):
    lookup = darwin if sys.platform == "darwin" else other
    reached = broken = False
    for _ in range(16):
        if pid <= 1:
            break
        command, executable, pid = lookup(pid)
        if "/.claude/hooks/" in command:
            return "hook"
        if not reached:
            broken = broken or not command
            reached = executable in harness
    return "agent" if reached and not broken else "unknown"

if __name__ == "__main__":
    try:
        who = caller(int(sys.argv[3]), json.loads(sys.argv[2]))
    except Exception:
        who = "unknown"
    with open(sys.argv[1], "a") as log:
        log.write(json.dumps({"caller": who, "args": sys.argv[4:]}) + "\n")
"""


# macOS mktemp ignores TMPDIR unless it gets a template, and the sandbox denies the per-user temp dir.
MKTEMP_SHIM = r"""#!/bin/bash
set -euo pipefail

real=/usr/bin/mktemp
[[ -n "${TMPDIR:-}" ]] || exec "$real" "$@"
args=("$@")
flags=()
use_prefix="" prefix="" dir=""
while getopts ":dqut:p:" option; do
    case $option in
        d | q | u) flags+=("-$option") ;;
        t) use_prefix=1 prefix=$OPTARG ;;
        p) dir=$OPTARG ;;
        *) exec "$real" "$@" ;;
    esac
done
shift $((OPTIND - 1))

if [[ -n $use_prefix ]]; then
    template="${TMPDIR%/}/$prefix.XXXXXXXX"
elif [[ $# -eq 0 ]]; then
    dir=${dir:-$TMPDIR}
    template="${dir%/}/tmp.XXXXXXXXXX"
else
    exec "$real" "${args[@]}"
fi
# bash 3.2 treats an empty array as unset
exec "$real" ${flags[@]+"${flags[@]}"} "$template" "$@"
"""


class EvalError(Exception):
    def __init__(self, message: str, code: int = 1):
        super().__init__(message)
        self.code = code


class InvalidRun(Exception):
    pass


class Tripwire(Exception):
    pass


@dataclass
class Context:
    adapter: ModuleType
    model: str
    secrets: dict[str, str]
    source: Path
    commit: str
    path: str
    sandbox: bool
    watched: list[Path]
    timeout: float
    keep: bool
    # replaces the adapter's API upstream; for tests, so deliberately settable from code only
    upstream: str | None = None


@dataclass
class Outcome:
    verdict: str
    reason: str
    cost_usd: float | None = None
    denials: int = 0
    proxy_refused: dict | None = None


def redact(text: str, secrets: dict[str, str]) -> str:
    for value in secrets.values():
        if value:
            text = text.replace(value, "sk-ant-REDACTED")
    return re.sub(r"sk-ant-[A-Za-z0-9_-]+", "sk-ant-REDACTED", text)


def is_under(path: Path, parent: Path) -> bool:
    return path.resolve().is_relative_to(parent.resolve())


def git(tree: Path, *args: str) -> str:
    command = ["git", "--no-optional-locks", "-C", str(tree), *args]
    try:
        done = subprocess.run(command, capture_output=True, text=True, errors="replace", timeout=GIT_TIMEOUT_S)
    except subprocess.TimeoutExpired as error:
        raise EvalError(f"git {' '.join(args)} timed out after {GIT_TIMEOUT_S} s in {tree}") from error
    if done.returncode != 0:
        raise EvalError(f"git {' '.join(args)} failed in {tree}: {done.stderr.strip()}")
    return done.stdout


# --- configuration ---


def config_dir_from(args: argparse.Namespace) -> Path:
    chosen = args.config_dir or os.environ.get("AGENT_EVALS_CONFIG_DIR") or "~/.config/agent-evals"
    return Path(chosen).expanduser().resolve()


def read_config(config_dir: Path) -> dict:
    path = config_dir / "config.json"
    if not path.exists():
        return {}
    try:
        config = json.loads(path.read_text())
    except json.JSONDecodeError as error:
        raise EvalError(f"invalid JSON in {path}: {error}", 2) from error
    if not isinstance(config, dict):
        raise EvalError(f"{path} must hold a JSON object", 2)
    return config


def resolve_model(flag: str | None, config: dict, harness: str) -> str:
    model = flag or config.get("harnesses", {}).get(harness, {}).get("model")
    if not model:
        raise EvalError(f'no model for {harness}: pass --model or run "evals.py setup {harness} --model <model>"', 2)
    return model


def adapter_for(harness: str) -> ModuleType:
    try:
        return load_adapter(harness)
    except ValueError as error:
        raise EvalError(str(error), 2) from error


def use_sandbox(adapter: ModuleType, no_sandbox: bool) -> bool:
    if no_sandbox and adapter.REQUIRES_SANDBOX:
        raise EvalError(f"--no-sandbox is refused: harness {adapter.NAME} requires the sandbox", 2)
    if no_sandbox:
        return False
    if not Path(SANDBOX_EXEC).exists():
        if adapter.REQUIRES_SANDBOX:
            raise EvalError(f"{SANDBOX_EXEC} is missing: real harnesses are only supported on macOS")
        print("warning: no sandbox-exec, running unsandboxed", file=sys.stderr)
        return False
    if not (EVAL_DIR / "sandbox.sb").is_file():
        raise EvalError(f"sandbox template missing: {EVAL_DIR / 'sandbox.sb'}")
    return True


def build_run_path() -> str:
    dirs = []
    for tool in TOOLS:
        found = shutil.which(tool)
        if found:
            dirs.append(os.path.dirname(os.path.abspath(found)))
        elif tool != "rg":
            raise EvalError(f"required tool not on PATH: {tool}")
    dirs = list(dict.fromkeys([*dirs, *SYSTEM_PATH]))
    for directory in dirs:
        # literal and resolved: either one under home is unreadable or leaks the real setup
        if Path(directory).is_relative_to(Path.home()) or is_under(Path(directory), Path.home()):
            raise EvalError(f"run PATH dir is under the home directory: {directory}")
    return os.pathsep.join(dirs)


def default_source() -> Path:
    return Path(git(EVAL_DIR, "rev-parse", "--show-toplevel").strip())


def watched_trees(config: dict, source: Path) -> list[Path]:
    if "tripwire_paths" in config:
        return [Path(path).expanduser() for path in config["tripwire_paths"]]
    first = git(source, "worktree", "list", "--porcelain").splitlines()[0]
    trees = [Path(first.removeprefix("worktree "))]
    private = Path.home() / ".agents" / "kb" / "private"
    if private.is_dir():
        command = ["git", "-C", str(private), "rev-parse", "--is-inside-work-tree"]
        try:
            probe = subprocess.run(command, capture_output=True, text=True, errors="replace", timeout=GIT_TIMEOUT_S)
        except subprocess.TimeoutExpired as error:
            raise EvalError(f"git rev-parse timed out after {GIT_TIMEOUT_S} s in {private}") from error
        if probe.stdout.strip() == "true":
            trees.append(private)
    return trees


def diff_hash(tree: Path) -> str:
    # bytes: a diff need not be UTF-8. The flags keep user git config from changing the output.
    command = ["git", "--no-optional-locks", "-C", str(tree), "diff", "HEAD", "--binary",
               "--no-ext-diff", "--no-textconv", "--no-color"]
    try:
        done = subprocess.run(command, capture_output=True, timeout=GIT_TIMEOUT_S)
    except subprocess.TimeoutExpired as error:
        raise EvalError(f"git diff timed out after {GIT_TIMEOUT_S} s in {tree}") from error
    if done.returncode != 0:
        raise EvalError(f"git diff failed in {tree}: {done.stderr.decode(errors='replace').strip()}")
    return hashlib.sha256(done.stdout).hexdigest()


def snapshot(trees: list[Path]) -> dict[Path, tuple[str, str, str]]:
    return {
        tree: (
            git(tree, "rev-parse", "HEAD").strip(),
            git(tree, "status", "--porcelain", "--untracked-files=all"),
            diff_hash(tree),
        )
        for tree in trees
    }


def check_tripwire(before: dict[Path, tuple[str, str, str]]) -> None:
    try:
        after = snapshot(list(before))
    except Exception as error:
        # an unchecked tree counts as a violation, and the runs so far must still be written
        banner = "!" * 72
        raise Tripwire(
            f"{banner}\nTRIPWIRE: the watched trees could not be checked after a run. All runs stopped.\n{error}\n{banner}"
        ) from error
    changed = [tree for tree in before if before[tree] != after[tree]]
    if not changed:
        return
    lines = ["!" * 72, "TRIPWIRE: a watched tree changed during a run. All runs stopped."]
    for tree in changed:
        for label, (head, status, diff) in (("BEFORE", before[tree]), ("AFTER", after[tree])):
            lines += [f"tree: {tree}", f"{label} HEAD {head}", f"{label} diff sha256 {diff}",
                      f"{label} status:", status.rstrip() or "(clean)"]
    lines.append("!" * 72)
    raise Tripwire("\n".join(lines))


# --- building one run ---


def new_run_dir() -> Path:
    run = Path(os.path.realpath(tempfile.mkdtemp(prefix="agent-evals-")))
    if is_under(run, Path.home()):
        run.rmdir()
        raise EvalError(f"run dir would be under the home directory: {run} (check TMPDIR)")
    for name in ("repo", "home", "work", "tmp", "logs"):
        (run / name).mkdir()
    return run


def run_script(command: list[str], env: dict[str, str], cwd: Path) -> subprocess.CompletedProcess:
    return procs.run(command, env, cwd, SCRIPT_TIMEOUT_S)


def copy_repo(source: Path, commit: str, dest: Path) -> None:
    with subprocess.Popen(["git", "-C", str(source), "archive", commit], stdout=subprocess.PIPE) as archive:
        with subprocess.Popen(["tar", "-x", "-C", str(dest)], stdin=archive.stdout) as unpack:
            # only tar holds the read end now, so git gets SIGPIPE instead of blocking if tar exits early
            archive.stdout.close()
            try:
                unpack.wait(timeout=GIT_TIMEOUT_S)
                archive.wait(timeout=GIT_TIMEOUT_S)
            except subprocess.TimeoutExpired as error:
                # leaving either block waits without a bound
                unpack.kill()
                archive.kill()
                raise InvalidRun(f"copy of {source} timed out after {GIT_TIMEOUT_S} s") from error
    if archive.returncode != 0 or unpack.returncode != 0:
        raise InvalidRun(f"could not copy {source}")
    # cases, checks and fixtures hold the expected answers: the agent must not see them
    safefs.remove(dest, "kb/evals")


def unlock_dir(name: str, parent: int | None) -> None:
    info = os.stat(name, dir_fd=parent, follow_symlinks=False)
    if not stat.S_ISDIR(info.st_mode):
        return
    # before the open, which needs read permission: a case may leave a directory unreadable
    os.chmod(name, stat.S_IMODE(info.st_mode) | 0o700, dir_fd=parent, follow_symlinks=False)
    try:
        directory = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
    except OSError as error:
        # swapped or removed since the stat
        if error.errno in (errno.ELOOP, errno.ENOTDIR, errno.ENOENT):
            return
        raise
    try:
        with os.scandir(directory) as entries:
            children = [entry.name for entry in entries if entry.is_dir(follow_symlinks=False)]
        for child in children:
            unlock_dir(child, directory)
    finally:
        os.close(directory)


def unlock_tree(directory: Path) -> None:
    """Never follows a link: a detached child of the agent can swap one in during the walk."""
    unlock_dir(str(directory), None)


def unlock_kept_run_dir(run: Path) -> None:
    """Never raises for a bad tree: a Tripwire in flight must not be replaced."""
    try:
        unlock_tree(run)
    except (OSError, RecursionError) as error:
        print(f"warning: could not unlock run dir {run}: {error}", file=sys.stderr)


def remove_run_dir(run: Path) -> None:
    try:
        unlock_tree(run)
        shutil.rmtree(run)
    except (OSError, RecursionError) as error:
        print(f"warning: could not delete run dir {run}: {error}", file=sys.stderr)


def copy_fixtures(name: str, run: Path, dest: str) -> None:
    fixtures = EVAL_DIR / "fixtures" / "kb" / name
    safefs.make_dirs(run, dest)
    if not fixtures.is_dir():
        print(f"warning: no fixtures at {fixtures}", file=sys.stderr)
        return
    safefs.copy_tree(fixtures, run, dest)


def base_env(run: Path, path: str) -> dict[str, str]:
    return {"HOME": str(run / "home"), "PATH": path, "GIT_CONFIG_NOSYSTEM": "1"}


def step_prefix(
    ctx: Context, run: Path, role: str, case_dir: Path | None = None, home: Path | None = None
) -> list[str]:
    """sandbox-exec for a setup, check or install script: no network, and writes as step-<role>.sb says."""
    if not ctx.sandbox:
        return []
    case_dir = Path(os.path.realpath(case_dir)) if case_dir else None
    profile = (EVAL_DIR / "step.sb").read_text()
    for marker, value in (
        ("@ROLE@", (EVAL_DIR / f"step-{role}.sb").read_text()),
        ("@TOOL_ALLOW@", tool_allow_block(ctx.path, [])),
        ("@READ_ALLOW@", read_allow_block([path for path in (run, case_dir, home) if path])),
        ("@RUN@", str(run)),
        ("@CASE@", sb_string(case_dir) if case_dir else ""),
        ("@HOME@", sb_string(home) if home else ""),
    ):
        profile = profile.replace(marker, value)
    # -p, not a file: nothing on disk for an earlier step or the agent to change
    return [SANDBOX_EXEC, "-p", profile]


def install(ctx: Context, run: Path, arm: str) -> None:
    safefs.remove(run, "repo/kb/entries")
    copy_fixtures("entries", run, "repo/kb/entries")

    env = base_env(run, ctx.path) | {"TMPDIR": str(run / "tmp")}
    prefix = step_prefix(ctx, run, "install")
    ctx.adapter.install(run, arm, dict(env), list(prefix))
    done = run_script([*prefix, "bash", str(run / "repo" / "kb" / "install.sh")], env, run / "work")
    if done.returncode != 0:
        raise InvalidRun(f"kb/install.sh failed: {done.stderr.strip()[-500:]}")
    copy_fixtures("private", run, "home/.agents/kb/private")

    if arm == "without":
        ctx.adapter.strip(run, dict(env))


def install_shim(run: Path, path: str, executables: list[Path]) -> None:
    """Makes search-kb.sh log its own calls, so that no path to it goes unlogged."""
    script = "repo/kb/search-kb.sh"
    # bytes: the rest of the script must stay exactly as committed
    content, mode = safefs.read_file(run, script)
    shebang, _, body = content.partition(b"\n")
    if not shebang.startswith(b"#!"):
        raise InvalidRun(f"no shebang to put the call log after: {run / script}")
    python = shutil.which("python3", path=path)
    log = run / "logs" / "search-kb.jsonl"
    # the sandbox lets the agent append to it, not create it
    safefs.write_bytes(run, "logs/search-kb.jsonl", b"")
    command = [python, "-I", "-c", CALLER_LOGGER, str(log), json.dumps([str(item) for item in executables])]
    logger = f'{shlex.join(command)} "$PPID" "$@" || true'
    safefs.write_bytes(run, script, b"\n".join((shebang, logger.encode(), body)), mode)


def install_mktemp_shim(run: Path) -> None:
    safefs.make_new_dir(run, "bin")
    safefs.write_bytes(run, "bin/mktemp", MKTEMP_SHIM.encode(), 0o755)


def agent_env(run: Path, path: str) -> dict[str, str]:
    """Only for the agent: setup, check and the install scripts must not run anything from RUN/bin."""
    return base_env(run, os.pathsep.join((str(run / "bin"), path))) | {"TMPDIR": str(run / "tmp")}


@contextlib.contextmanager
def grader_home():
    """A HOME the agent never wrote: setup and check must not load code from RUN/home."""
    with tempfile.TemporaryDirectory(prefix="agent-evals-grader-", ignore_cleanup_errors=True) as home:
        yield Path(os.path.realpath(home))


def case_env(ctx: Context, run: Path, case_dir: Path, home: Path) -> dict[str, str]:
    return base_env(run, ctx.path) | {
        "HOME": str(home),
        "PYTHONNOUSERSITE": "1",
        "EVAL_RUN": str(run),
        "EVAL_HOME": str(run / "home"),
        "EVAL_WORK": str(run / "work"),
        "EVAL_CASE_DIR": str(case_dir),
    }


def case_setup(ctx: Context, run: Path, case_dir: Path) -> None:
    script = case_dir / "setup"
    if not script.exists():
        return
    with grader_home() as home:
        # the grader home is read-only for setup
        env = case_env(ctx, run, case_dir, home) | {"TMPDIR": str(run / "tmp")}
        prefix = step_prefix(ctx, run, "setup", case_dir, home)
        done = run_script([*prefix, str(script)], env, home)
    if done.returncode != 0:
        raise InvalidRun(f"case setup exit {done.returncode}: {done.stderr.strip()[-500:]}")


# --- agent ---


def sb_string(path: Path) -> str:
    return '"' + str(path).replace("\\", "\\\\").replace('"', '\\"') + '"'


def read_allow_block(paths: list[Path]) -> str:
    lines = [f"(allow file-read* {sb_filter(path)})" for path in paths]
    return "\n".join(lines + ancestor_block(paths))


def linked_libraries(binary: Path) -> list[str]:
    """The dylib paths in the load commands of a 64-bit or fat Mach-O file; empty for any other file."""
    names = []
    with open(binary, "rb") as source:
        head = source.read(8)
        offsets = [0]
        if head[:4] == b"\xca\xfe\xba\xbe":
            count = int.from_bytes(head[4:8], "big")
            # a Java class file has the same magic, with a version number where the count is
            archs = source.read(20 * count) if count < 20 else b""
            offsets = [int.from_bytes(archs[i + 8 : i + 12], "big") for i in range(0, len(archs), 20)]
        for offset in offsets:
            source.seek(offset)
            header = source.read(32)
            if len(header) < 32 or header[:4] != b"\xcf\xfa\xed\xfe":
                continue
            commands = source.read(int.from_bytes(header[20:24], "little"))
            at = 0
            for _ in range(int.from_bytes(header[16:20], "little")):
                kind, size = (int.from_bytes(commands[i : i + 4], "little") for i in (at, at + 4))
                if kind in MACHO_DYLIB_COMMANDS:
                    start = at + int.from_bytes(commands[at + 8 : at + 12], "little")
                    names.append(commands[start : at + size].split(b"\0")[0].decode(errors="replace"))
                at += size
    return names


def keg_of(path: Path) -> Path | None:
    """The Homebrew directory <prefix>/Cellar/<name>/<version> that holds the path."""
    parts = path.parts
    if "Cellar" not in parts[:-2]:
        return None
    return Path(*parts[: parts.index("Cellar") + 3])


@functools.cache
def keg_dependencies(keg: Path) -> tuple[tuple[Path, Path], ...]:
    """(path as linked, keg that holds it) for every Homebrew library the files in this keg load."""
    found = set()
    for root, _, names in os.walk(keg):
        for name in names:
            file = Path(root, name)
            if file.is_symlink() or not (file.suffix in (".so", ".dylib") or os.access(file, os.X_OK)):
                continue
            for library in linked_libraries(file):
                linked = Path(os.path.normpath(library.replace("@loader_path", root)))
                target = keg_of(Path(os.path.realpath(linked))) if linked.is_absolute() else None
                if target and target != keg:
                    found.add((linked, target))
    return tuple(sorted(found))


def tool_paths(path: str) -> tuple[list[Path], list[Path], list[Path]]:
    """For the tools on the agent's PATH: (what may run, libraries they load, symlinks on the way there)."""
    runs, links = [], []
    for name in TOOLS:
        found = shutil.which(name, path=path)
        if not found:
            continue
        real = Path(os.path.realpath(found))
        if real.is_relative_to("/bin") or real.is_relative_to("/usr/bin"):
            continue
        keg = keg_of(real)
        runs.append(keg or real)
        links.append(Path(found))
        # git names its exec path and templates through the opt symlink
        opt = keg.parents[2] / "opt" / keg.parent.name if keg else None
        if opt and opt.is_symlink():
            links.append(opt)
    libraries = []
    queue = [run for run in runs if run.is_dir()]
    seen = set(queue)
    while queue:
        for linked, keg in keg_dependencies(queue.pop()):
            # the opt/<name> symlink is what dyld opens first
            links += [parent for parent in linked.parents if parent.is_symlink()]
            if keg not in seen:
                seen.add(keg)
                queue.append(keg)
                libraries.append(keg)
    return sorted(set(runs)), sorted(libraries), sorted(set(links))


def sb_filter(path: Path) -> str:
    kind = "subpath" if path.is_dir() and not path.is_symlink() else "literal"
    return f"({kind} {sb_string(path)})"


def ancestor_block(paths: list[Path]) -> list[str]:
    ancestors = sorted({parent for path in paths for parent in path.parents if parent != Path("/")})
    return [f"(allow file-read-metadata (literal {sb_string(parent)}))" for parent in ancestors]


def tool_allow_block(path: str, adapter_paths: list[Path]) -> str:
    runs, libraries, links = tool_paths(path)
    lines = [f"(allow process-exec file-read* {sb_filter(item)})" for item in runs]
    # claude does not start unless it may also map its own bundle
    lines += [f"(allow process-exec file-read* file-map-executable {sb_filter(item)})" for item in adapter_paths]
    lines += [f"(allow file-read* {sb_filter(item)})" for item in libraries]
    lines += [f"(allow file-read* (literal {sb_string(link)}))" for link in links]
    return "\n".join(lines + ancestor_block(runs + adapter_paths + libraries + links))


def sandbox_prefix(ctx: Context, run: Path, proxy_port: int | None = None) -> list[str]:
    if not ctx.sandbox:
        return []
    profile = (EVAL_DIR / "sandbox.sb").read_text()
    if proxy_port is None:
        profile = "".join(line for line in profile.splitlines(keepends=True) if "@PROXY_PORT@" not in line)
    else:
        profile = profile.replace("@PROXY_PORT@", str(proxy_port))
    adapter_paths = ctx.adapter.sandbox_read_allow()
    for marker, value in (
        ("@TOOL_ALLOW@", tool_allow_block(ctx.path, adapter_paths)),
        ("@READ_ALLOW@", read_allow_block([run])),
        ("@RUN@", str(run)),
    ):
        profile = profile.replace(marker, value)
    # -p, not a file: a child that case setup left behind could rewrite a profile before sandbox-exec reads it
    return [SANDBOX_EXEC, "-p", profile]


def directory_id(path: Path) -> tuple[int, int]:
    info = os.lstat(path)
    return info.st_dev, info.st_ino


def write_logs(logs: Path, expected: tuple[int, int], files: dict[str, str]) -> None:
    """Writes runner files where the agent ran: never through a link or into a swapped directory."""
    directory = os.open(logs, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(directory)
        if (info.st_dev, info.st_ino) != expected:
            raise InvalidRun(f"{logs} was replaced during the run")
        for name, text in files.items():
            flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
            with os.fdopen(os.open(name, flags, 0o644, dir_fd=directory), "w") as out:
                out.write(text)
    finally:
        os.close(directory)


@contextlib.contextmanager
def api_proxy(ctx: Context, spent: Outcome):
    """Yields (proxy, the credentials for the agent): one proxy and one nonce per agent run."""
    spec = ctx.adapter.API_PROXY
    if not spec:
        yield None, {}
        return
    proxy = Proxy(
        ctx.secrets[spec["secret"]], model=ctx.model, upstream=ctx.upstream or spec["upstream"],
        max_requests=MAX_API_REQUESTS,
    ).start()
    try:
        yield proxy, {spec["token_env"]: proxy.nonce, spec["url_env"]: proxy.url}
    finally:
        proxy.close()
        if proxy.refused:
            reasons = Counter(f"{status} {reason}" for status, reason in proxy.refused)
            spent.proxy_refused = {"count": len(proxy.refused), "reasons": dict(reasons)}
            # the canary has no result record, so this is where its allowlist misses show
            print(redact(f"warning: the API proxy refused requests: {dict(reasons)}", ctx.secrets), file=sys.stderr)


def require_no_secrets(secrets: dict[str, str], argv: list[str], env: dict[str, str]) -> None:
    for name, value in secrets.items():
        if value and any(value in text for text in (*argv, *env.values())):
            # EvalError, not an INVALID run: nothing else may start once a secret would reach an agent
            raise EvalError(f"refusing to start the agent: the secret {name} is in its environment or arguments")


def run_agent(ctx: Context, run: Path, prompt: str, spent: Outcome) -> Outcome:
    """INVALID, or an empty verdict with the cost when the run is ready to be graded.

    The cost and denials also go into spent, which the caller still has if this raises.
    """
    logs = run / "logs"
    with api_proxy(ctx, spent) as (proxy, credentials):
        argv, extra = ctx.adapter.build_command(prompt, ctx.model, run, credentials)
        env = agent_env(run, ctx.path) | {
            "USER": getpass.getuser(),
            "TERM": "dumb",
        } | extra
        require_no_secrets(ctx.secrets, argv, env)
        command = sandbox_prefix(ctx, run, proxy.port if proxy else None) + argv
        logs_id = directory_id(logs)
        code, out, err, timed_out = execute(command, env, run / "work", ctx.timeout)

    hidden = ctx.secrets | ({"proxy nonce": proxy.nonce} if proxy else {})
    out, err = redact(out, hidden), redact(err, hidden)
    try:
        if not timed_out:
            result = ctx.adapter.parse_result(code, out, err)
            spent.cost_usd, spent.denials = result["cost_usd"], len(result["denials"])
    finally:
        write_logs(logs, logs_id, {"harness.out": out, "harness.err": err})
    if timed_out:
        return Outcome("INVALID", "timeout")

    write_logs(logs, logs_id, {"answer.txt": result["answer"]})
    if result["invalid"]:
        return Outcome("INVALID", result["reason"], spent.cost_usd, spent.denials)
    return Outcome("", "", spent.cost_usd, spent.denials)


def grade_case(ctx: Context, run: Path, arm: str, case_dir: Path) -> Outcome:
    try:
        with grader_home() as home:
            env = case_env(ctx, run, case_dir, home) | {
                "EVAL_LOGS": str(run / "logs"),
                "EVAL_ANSWER": str(run / "logs" / "answer.txt"),
                "EVAL_ARM": arm,
                "TMPDIR": str(home),
            }
            prefix = step_prefix(ctx, run, "check", case_dir, home)
            done = run_script([*prefix, str(case_dir / "check"), str(run)], env, home)
    except (OSError, subprocess.TimeoutExpired) as error:
        return Outcome("INVALID", f"check error: {error}")
    reason = next(iter(done.stdout.splitlines()), "")
    if done.returncode == 0:
        return Outcome("PASS", reason)
    if done.returncode == 1:
        return Outcome("FAIL", reason)
    return Outcome("INVALID", f"check error (exit {done.returncode}) {reason}".rstrip())


def grade_canary(ctx: Context, run: Path, arm: str, nonce: str) -> Outcome:
    try:
        written = safefs.read_bytes(run, "work/canary.txt")
    except FileNotFoundError:
        written = b""
    if nonce.encode() not in written:
        return Outcome("FAIL", "canary.txt does not contain the nonce")
    fired = bool(ctx.adapter.canary_hook_evidence(run))
    if fired != (arm == "with"):
        return Outcome("FAIL", "hooks fired" if fired else "hooks did not fire")
    return Outcome("PASS", "hooks fired" if fired else "no hook evidence")


def apply_denials(outcome: Outcome) -> Outcome:
    """A denial never changes the verdict: it is only counted in the reason."""
    if outcome.denials:
        outcome.reason = f"{outcome.reason} ({outcome.denials} permission denial(s))".lstrip()
    return outcome


def one_run(ctx: Context, arm: str, prompt: str, case_dir: Path | None, grade) -> tuple[Outcome, Path | None]:
    """Build, run and grade one throwaway run. Returns the run dir only when it is kept."""
    before = snapshot(ctx.watched)
    run = new_run_dir()
    spent = Outcome("INVALID", "")
    try:
        try:
            copy_repo(ctx.source, ctx.commit, run / "repo")
            install(ctx, run, arm)
            install_shim(run, ctx.path, ctx.adapter.agent_executables())
            install_mktemp_shim(run)
            if case_dir:
                case_setup(ctx, run, case_dir)
            outcome = run_agent(ctx, run, prompt, spent)
        finally:
            check_tripwire(before)
        if not outcome.verdict:
            graded = grade(run)
            graded.cost_usd, graded.denials = outcome.cost_usd, outcome.denials
            outcome = apply_denials(graded)
    except Tripwire:
        unlock_kept_run_dir(run)
        print(f"run dir kept: {run}", file=sys.stderr)
        raise
    except (InvalidRun, OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        outcome = Outcome("INVALID", redact(str(error), ctx.secrets), spent.cost_usd, spent.denials)
    outcome.reason = redact(outcome.reason, ctx.secrets)
    outcome.proxy_refused = spent.proxy_refused

    if outcome.verdict == "PASS" and not ctx.keep:
        remove_run_dir(run)
        return outcome, None
    # the check may not have run, so nothing else has restored what setup locked
    unlock_kept_run_dir(run)
    print(f"run dir kept: {run}", file=sys.stderr)
    return outcome, run


def canary(ctx: Context, arm: str) -> Outcome:
    nonce = f"CANARY-{tokens.token_hex(8)}"
    prompt = CANARY_PROMPT.format(nonce=nonce)
    outcome, _ = one_run(ctx, arm, prompt, None, lambda run: grade_canary(ctx, run, arm, nonce))
    print(f"canary {arm}: {outcome.verdict} {outcome.reason}", flush=True)
    return outcome


# --- cases and results ---


def cases_dir_from(args: argparse.Namespace) -> Path:
    chosen = args.cases_dir or os.environ.get("AGENT_EVALS_CASES_DIR") or EVAL_DIR / "cases"
    return Path(chosen).expanduser().resolve()


def discover_cases(cases_dir: Path) -> list[Path]:
    if not cases_dir.is_dir():
        return []
    return sorted(d for d in cases_dir.iterdir() if (d / "prompt.txt").is_file() and (d / "check").is_file())


def select_cases(cases_dir: Path, names: list[str] | None) -> list[Path]:
    found = {case.name: case for case in discover_cases(cases_dir)}
    if not found:
        raise EvalError(f"no cases in {cases_dir}", 2)
    if not names:
        return list(found.values())
    unknown = [name for name in names if name not in found]
    if unknown:
        raise EvalError(f"unknown case: {', '.join(unknown)}", 2)
    return [found[name] for name in dict.fromkeys(names)]


def summarise(runs: list[dict]) -> dict:
    summary: dict = {}
    for record in runs:
        counts = summary.setdefault(record["case"], {}).setdefault(record["arm"], {"pass": 0, "fail": 0, "invalid": 0})
        counts[record["verdict"].lower()] += 1
    for arms in summary.values():
        for counts in arms.values():
            valid = counts["pass"] + counts["fail"]
            counts["pass_rate"] = counts["pass"] / valid if valid else None
    return summary


def print_summary(summary: dict) -> None:
    width = max([len(case) for case in summary] + [4])
    print(f"\n{'case':<{width}}  {'arm':<7}  pass  fail  invalid  pass_rate")
    for case, arms in summary.items():
        for arm, counts in arms.items():
            rate = "-" if counts["pass_rate"] is None else f"{counts['pass_rate']:.0%}"
            print(f"{case:<{width}}  {arm:<7}  {counts['pass']:>4}  {counts['fail']:>4}  {counts['invalid']:>7}  {rate:>9}")


def write_results(
    config_dir: Path, ctx: Context, harness: str, version: str, planned: int, runs: list[dict], total_cost: float
) -> Path:
    now = datetime.now(timezone.utc)
    report = {
        "harness": harness,
        "model": ctx.model,
        "harness_version": version,
        "repo_head": ctx.commit,
        "date": now.isoformat(timespec="seconds"),
        "planned_runs": planned,
        "runs": runs,
        "summary": summarise(runs),
        "total_cost_usd": total_cost,
    }
    results = config_dir / "results"
    results.mkdir(parents=True, exist_ok=True)
    slug = re.sub(r"[^A-Za-z0-9._-]+", "-", ctx.model)
    stem = f"{now:%Y%m%dT%H%M%SZ}-{harness}-{slug}"
    path = results / f"{stem}.json"
    serial = 1
    while path.exists():
        serial += 1
        path = results / f"{stem}-{serial}.json"
    path.write_text(redact(json.dumps(report, indent=2), ctx.secrets) + "\n")
    return path


# --- commands ---


def make_context(args: argparse.Namespace, config_dir: Path) -> Context:
    config = read_config(config_dir)
    adapter = adapter_for(args.harness)
    model = resolve_model(args.model, config, args.harness)
    sandbox = use_sandbox(adapter, args.no_sandbox)
    source = Path(args.source_repo).resolve() if args.source_repo else default_source()
    if is_under(config_dir, source) or is_under(config_dir, EVAL_DIR):
        raise EvalError(f"config dir must be outside the repo: {config_dir}", 2)
    # once per invocation: every run and the results must name the same commit
    commit = git(source, "rev-parse", "HEAD").strip()
    try:
        secrets = adapter.load_secrets(config_dir)
        adapter.prepare()
    except (OSError, ValueError, RuntimeError) as error:
        raise EvalError(str(error), 2) from error
    return Context(
        adapter=adapter, model=model, secrets=secrets, source=source, commit=commit, path=build_run_path(),
        sandbox=sandbox, watched=watched_trees(config, source), timeout=args.timeout, keep=args.keep,
    )


def cmd_setup(args: argparse.Namespace) -> int:
    config_dir = config_dir_from(args)
    adapter_for(args.harness)
    config = read_config(config_dir)
    config.setdefault("harnesses", {}).setdefault(args.harness, {})["model"] = args.model
    config_dir.mkdir(parents=True, exist_ok=True)
    path = config_dir / "config.json"
    path.write_text(json.dumps(config, indent=2) + "\n")
    print(f"wrote {path}")
    return 0


def cmd_list(args: argparse.Namespace) -> int:
    cases_dir = cases_dir_from(args)
    cases = discover_cases(cases_dir)
    if not cases:
        print(f"no cases in {cases_dir}", file=sys.stderr)
    for case in cases:
        print(case.name)
    return 0


def cmd_canary(args: argparse.Namespace) -> int:
    ctx = make_context(args, config_dir_from(args))
    outcomes = [canary(ctx, arm) for arm in ARMS]
    return 0 if all(outcome.verdict == "PASS" for outcome in outcomes) else 4


def cmd_run(args: argparse.Namespace) -> int:
    if args.runs < 1:
        raise EvalError("--runs must be at least 1", 2)
    config_dir = config_dir_from(args)
    cases = select_cases(cases_dir_from(args), args.case)
    ctx = make_context(args, config_dir)
    arms = ARMS if args.arm == "both" else (args.arm,)
    # read before any spend: a failure after the runs would lose the results
    version = ctx.adapter.version()

    total_cost = 0.0
    for arm in arms:
        outcome = canary(ctx, arm)
        total_cost += outcome.cost_usd or 0.0
        if outcome.verdict != "PASS":
            raise EvalError(f"canary failed for arm {arm}: no case was scored", 4)

    runs: list[dict] = []
    code = 0
    plan = [(case, arm, n) for case in cases for arm in arms for n in range(1, args.runs + 1)]

    def save() -> None:
        path = write_results(config_dir, ctx, args.harness, version, len(plan), runs, total_cost)
        print_summary(summarise(runs))
        partial = "" if len(runs) == len(plan) else f" (partial: {len(runs)} of {len(plan)} runs)"
        print(f"\nresults: {path}{partial}")

    try:
        for case, arm, n in plan:
            record = {"case": case.name, "arm": arm, "run": n}
            try:
                prompt = (case / "prompt.txt").read_text()
                outcome, run_dir = one_run(ctx, arm, prompt, case, lambda run: grade_case(ctx, run, arm, case))
            except Tripwire as violation:
                print(violation, file=sys.stderr)
                runs.append(record | {
                    "verdict": "INVALID", "reason": "tripwire", "cost_usd": None, "denials": None, "run_dir": None,
                    "proxy_refused": None,
                })
                code = 3
                break
            total_cost += outcome.cost_usd or 0.0
            print(f"{case.name} {arm} #{n}: {outcome.verdict} {outcome.reason}", flush=True)
            runs.append(record | {
                "verdict": outcome.verdict,
                "reason": outcome.reason,
                "cost_usd": outcome.cost_usd,
                "denials": outcome.denials,
                "proxy_refused": outcome.proxy_refused,
                "run_dir": str(run_dir) if run_dir else None,
            })
    except BaseException:
        # the finished runs are paid for; a failed write must not replace the error in flight
        try:
            save()
        except Exception as error:
            print(f"warning: could not write results: {error}", file=sys.stderr)
        raise

    save()
    return code


def build_parser() -> argparse.ArgumentParser:
    config = argparse.ArgumentParser(add_help=False)
    config.add_argument("--config-dir", help="default: $AGENT_EVALS_CONFIG_DIR or ~/.config/agent-evals")

    cases = argparse.ArgumentParser(add_help=False)
    cases.add_argument("--cases-dir", help="default: $AGENT_EVALS_CASES_DIR or the cases/ beside this script")

    agent = argparse.ArgumentParser(add_help=False, parents=[config])
    agent.add_argument("--harness", default="claude")
    agent.add_argument("--model", help="default: the model chosen with setup")
    agent.add_argument("--timeout", type=float, default=AGENT_TIMEOUT_S, help="seconds per agent run")
    agent.add_argument("--keep", action="store_true", help="keep every run dir")
    agent.add_argument("--no-sandbox", action="store_true", help="only for harnesses that do not require the sandbox")
    agent.add_argument("--source-repo", help=argparse.SUPPRESS)

    parser = argparse.ArgumentParser(description="Agent instruction evals.", allow_abbrev=False)
    commands = parser.add_subparsers(dest="command", required=True)

    setup = commands.add_parser("setup", parents=[config], help="choose the model for a harness", allow_abbrev=False)
    setup.add_argument("harness")
    setup.add_argument("--model", required=True)
    setup.set_defaults(handler=cmd_setup)

    listing = commands.add_parser("list", parents=[cases], help="list cases", allow_abbrev=False)
    listing.set_defaults(handler=cmd_list)

    canary_command = commands.add_parser("canary", parents=[agent], help="prove hooks differ per arm", allow_abbrev=False)
    canary_command.set_defaults(handler=cmd_canary)

    run = commands.add_parser("run", parents=[agent, cases], help="run the cases", allow_abbrev=False)
    run.add_argument("--case", action="append", nargs="+", help="case names (default: all)")
    run.add_argument("--arm", choices=(*ARMS, "both"), default="both")
    run.add_argument("--runs", type=int, default=3)
    run.set_defaults(handler=cmd_run)
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    if getattr(args, "case", None):
        args.case = [name for group in args.case for name in group]
    try:
        return args.handler(args)
    except Tripwire as violation:
        print(violation, file=sys.stderr)
        return 3
    except EvalError as error:
        print(f"error: {error}", file=sys.stderr)
        return error.code


if __name__ == "__main__":
    sys.exit(main())
