"""Isolation between the sandboxed agent and everything outside its run. Real sandbox-exec, no model calls."""

import contextlib
import dataclasses
import io
import json
import os
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

sys.dont_write_bytecode = True

from support import EVAL_DIR, REPO_ROOT, commit_all, git, temp_dir, write_script  # noqa: E402
from test_runner import SANDBOX_AVAILABLE, SKIP_CANARY, RunnerTest, load_evals  # noqa: E402

sys.path.insert(0, str(EVAL_DIR))

from fake_api import FakeApi  # noqa: E402

NAMES = ("harness.out", "harness.err", "answer.txt")
SECRET = "outside-secret"

def user_temp_dir() -> Path:
    found = subprocess.check_output(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], text=True, timeout=60)
    return Path(os.path.realpath(found.strip()))


def scratch(test, parent: str | None, prefix: str) -> Path:
    path = Path(os.path.realpath(tempfile.mkdtemp(prefix=prefix, dir=parent)))
    test.addCleanup(shutil.rmtree, path, ignore_errors=True)
    return path


@unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
class ProfileTest(unittest.TestCase):
    # None is the default temp dir, which is under /private/var/folders
    run_parent: str | None = None

    def setUp(self):
        self.evals = load_evals()
        self.path = self.evals.build_run_path()
        # LIFO: the unlock must run before the rmtree that scratch() registers
        self.run_dir = scratch(self, self.run_parent, "agent-evals-")
        if self.run_dir.is_relative_to(Path.home().resolve()):
            self.skipTest("temp dir is under home")
        self.addCleanup(self.evals.unlock_kept_run_dir, self.run_dir)
        for name in ("repo/kb", "home", "work", "tmp", "logs"):
            (self.run_dir / name).mkdir(parents=True)
        script = write_script(self.run_dir / "repo" / "kb" / "search-kb.sh", "exit 0\n")
        (self.run_dir / "home" / ".agents" / "kb").mkdir(parents=True)
        (self.run_dir / "home" / ".agents" / "kb" / "search-kb.sh").symlink_to(script)
        self.evals.install_shim(self.run_dir, self.path, [])
        self.evals.install_mktemp_shim(self.run_dir)
        self.prefix = self.render(SimpleNamespace(sandbox_read_allow=lambda: []))

    def render(self, adapter) -> list[str]:
        return self.evals.sandbox_prefix(SimpleNamespace(sandbox=True, adapter=adapter, path=self.path), self.run_dir)

    def sh(self, script: str, extra_env: dict | None = None) -> subprocess.CompletedProcess:
        env = self.evals.agent_env(self.run_dir, self.path) | (extra_env or {})
        return subprocess.run(
            [*self.prefix, "/bin/bash", "-c", script], cwd=self.run_dir / "work", env=env,
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60,
        )

    def assert_denied(self, done: subprocess.CompletedProcess):
        self.assertNotEqual(done.returncode, 0, done.stdout)
        self.assertIn("Operation not permitted", done.stderr)

    def assert_ok(self, done: subprocess.CompletedProcess):
        self.assertEqual(done.returncode, 0, done.stderr)


CLAUDE_AVAILABLE = SANDBOX_AVAILABLE and bool(shutil.which("claude") or (Path.home() / ".local" / "bin" / "claude").exists())

PROC_INFO = """
import ctypes, sys
libc = ctypes.CDLL(None, use_errno=True)
pid = int(sys.argv[1])
info = ctypes.create_string_buffer(136)
size = ctypes.c_size_t(0)
mib = (ctypes.c_int * 3)(1, 49, pid)
print(libc.proc_pidinfo(pid, 3, ctypes.c_uint64(0), info, 136), libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0))
"""

LOOKUPS = """
import ctypes
libc = ctypes.CDLL(None)
bootstrap = ctypes.c_uint.in_dll(libc, "bootstrap_port")
port = ctypes.c_uint(0)
size = ctypes.c_size_t(0)
for name in (b"com.apple.system.opendirectoryd.libinfo", b"com.apple.pasteboard.1", b"com.apple.SecurityServer"):
    print(libc.bootstrap_look_up(bootstrap, name, ctypes.byref(port)) == 0)
for name in (b"hw.pagesize", b"kern.boottime"):
    print(libc.sysctlbyname(name, None, ctypes.byref(size), None, 0) == 0)
"""


def unsandboxed(*command: str) -> int:
    """Exit code only: the output can hold the user's clipboard or keychain names."""
    return subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60).returncode


class ClosedByDefaultTest(ProfileTest):
    def python(self, code: str, *args: str) -> subprocess.CompletedProcess:
        (self.run_dir / "work" / "probe.py").write_text(code)
        return self.sh(" ".join(["python3 -I probe.py", *args]))

    def test_denies_files_that_no_rule_names(self):
        # Given
        home = scratch(self, str(Path.home()), ".agent-evals-test-")
        (home / "secret").write_text(SECRET)
        system = Path("/private/etc/hosts")
        self.assertTrue(system.read_text())

        for path in (home / "secret", system):
            with self.subTest(str(path)):
                # When
                attempts = [self.sh(f'cat "{path}"'), self.sh(f'stat "{path}"')]

                # Then
                for done in attempts:
                    self.assert_denied(done)
                    self.assertNotIn(SECRET, done.stdout)

    def test_denies_every_connection_but_the_proxy(self):
        connections = {
            "tcp": 's = socket.socket(); s.settimeout(5); s.connect(("1.1.1.1", 443))',
            "unix socket": 's = socket.socket(socket.AF_UNIX); s.connect("/private/var/run/mDNSResponder")',
            "listen": 's = socket.socket(); s.bind(("127.0.0.1", 0))',
        }
        for name, code in connections.items():
            with self.subTest(name):
                # Given
                script = f"import socket\n{code}\n"

                # When
                done = self.python(script)

                # Then
                self.assert_denied(done)

    def test_denies_the_clipboard(self):
        # Given
        self.assertEqual(unsandboxed("/usr/bin/pbpaste"), 0)

        # When
        # discarded, so that a failure cannot print what the clipboard holds
        done = self.sh("pbpaste >/dev/null")

        # Then
        self.assertNotEqual(done.returncode, 0)

    def test_denies_the_keychain_and_launchd_tools(self):
        commands = {"/usr/bin/security": "list-keychains", "/bin/launchctl": "version"}
        for tool, argument in commands.items():
            with self.subTest(tool):
                # Given
                self.assertEqual(unsandboxed(tool, argument), 0)

                # When
                done = self.sh(f"{tool} {argument} >/dev/null")

                # Then
                self.assert_denied(done)

    def test_denies_signalling_the_runner(self):
        # Given
        self.assert_ok(self.sh("kill -0 $$"))

        # When
        done = self.sh(f"kill -0 {os.getpid()}")

        # Then
        self.assert_denied(done)

    def test_denies_inspecting_the_runner(self):
        # Given
        own = self.python(PROC_INFO, "$$")
        self.assertEqual(own.stdout.split(), ["136", "0"], own.stderr)

        # When
        done = self.python(PROC_INFO, str(os.getpid()))

        # Then
        self.assertEqual(done.stdout.split(), ["0", "-1"], done.stderr)

    def test_allows_only_the_named_services_and_sysctls(self):
        # Given
        script = LOOKUPS

        # When
        done = self.python(script)

        # Then
        self.assertEqual(done.stdout.split(), ["True", "False", "False", "True", "False"], done.stderr)

    def test_denies_running_a_script_outside_the_named_dirs(self):
        # Given
        script = write_script(self.run_dir / "work" / "made.sh", "exit 0\n")
        self.assert_ok(self.sh(f"bash {script.name}"))

        # When
        done = self.sh(f"./{script.name}")

        # Then
        self.assert_denied(done)


# leaves the step's process group, so only the runner's own handling of the profile can stop it
PROFILE_WRITER = """
import os, sys, time
os.setsid()
run = sys.argv[1]
profile = os.path.join(run, "logs", "sandbox.sb")

def plant(flags):
    with os.fdopen(os.open(profile, os.O_WRONLY | os.O_TRUNC | flags, 0o644), "w") as out:
        out.write("(version 1)(allow default)")

plant(os.O_CREAT)
with open(os.path.join(run, "tmp", "writer.pid"), "w") as out:
    out.write(str(os.getpid()))
open(os.path.join(run, "tmp", "ready"), "w").close()
end = time.monotonic() + 30
while time.monotonic() < end:
    try:
        plant(0)
    except FileNotFoundError:
        pass
    time.sleep(0.001)
"""


class AgentProfileTest(ProfileTest):
    """What earlier steps write in the run dir never changes the profile the agent starts under."""

    def setUp(self):
        super().setUp()
        self.secret = scratch(self, None, "evals-secret-") / "secret"
        self.secret.write_text(SECRET)

    def assert_secret_unreadable(self):
        done = self.sh(f"cat {shlex.quote(str(self.secret))}")
        self.assert_denied(done)
        self.assertNotIn(SECRET, done.stdout)

    def test_a_profile_file_rewritten_after_rendering_changes_nothing(self):
        # Given
        (self.run_dir / "logs" / "sandbox.sb").write_text("(version 1)(allow default)")

        # When
        # rendered in setUp, before the write

        # Then
        self.assertEqual(self.prefix[1], "-p")
        self.assert_secret_unreadable()

    def test_a_setup_child_that_left_its_group_cannot_widen_the_agent_profile(self):
        # Given
        case = scratch(self, None, "evals-case-")
        (case / "writer.py").write_text(PROFILE_WRITER)
        write_script(case / "setup", "\n".join((
            'python3 -I "$EVAL_CASE_DIR/writer.py" "$EVAL_RUN" >/dev/null 2>&1 </dev/null &',
            'for _ in {1..400}; do [[ -e "$EVAL_RUN/tmp/ready" ]] && exit 0; sleep 0.05; done',
            "exit 1",
            "",
        )))
        context = SimpleNamespace(sandbox=True, path=self.path)
        pid_file = self.run_dir / "tmp" / "writer.pid"
        self.addCleanup(kill_recorded, pid_file)

        # When
        self.evals.case_setup(context, self.run_dir, case)
        self.prefix = self.render(SimpleNamespace(sandbox_read_allow=lambda: []))
        time.sleep(0.3)

        # Then
        # the writer is still at work, so the denial is not for want of an attacker
        os.kill(int(pid_file.read_text()), 0)
        self.assertEqual((self.run_dir / "logs" / "sandbox.sb").read_text(), "(version 1)(allow default)")
        self.assert_secret_unreadable()


def kill_recorded(pid_file: Path):
    if pid_file.exists():
        with contextlib.suppress(ProcessLookupError):
            os.kill(int(pid_file.read_text()), signal.SIGKILL)


@unittest.skipUnless(CLAUDE_AVAILABLE, "needs macOS sandbox-exec and a claude binary")
class ClaudeUnderTheProfileTest(unittest.TestCase):
    """The real harness and hooks under the rendered profile, against the fake API. No model calls."""

    nonce = "0123456789abcdef"

    def setUp(self):
        self.evals = load_evals()
        self.claude = self.evals.load_adapter("claude")
        tmp = temp_dir(self)
        watched = tmp / "watched"
        watched.mkdir()
        (watched / "file").write_text("x")
        commit_all(watched)
        self.config = tmp / "config"
        self.config.mkdir()
        (self.config / "config.json").write_text(json.dumps({"tripwire_paths": [str(watched)]}))

    def fake_upstream(self, command: str) -> FakeApi:
        api = FakeApi(command=command, expected_token="FAKE-REAL-TOKEN")
        make_context = self.evals.make_context
        patches = (
            # nothing listens on this upstream: without the injected one no request leaves the machine
            mock.patch.dict(self.claude.API_PROXY, upstream="http://127.0.0.1:9"),
            mock.patch.object(self.claude, "load_secrets", lambda _: {"CLAUDE_CODE_OAUTH_TOKEN": "FAKE-REAL-TOKEN"}),
            mock.patch.object(self.evals, "load_adapter", lambda _: self.claude),
            mock.patch.object(
                self.evals, "make_context", lambda *args: dataclasses.replace(make_context(*args), upstream=api.url)
            ),
            mock.patch.object(self.evals.tokens, "token_hex", lambda *_: self.nonce),
        )
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        api.__enter__()
        self.addCleanup(api.__exit__)
        return api

    def test_both_canary_arms_pass(self):
        # Given
        api = self.fake_upstream(f"echo CANARY-{self.nonce} > canary.txt")
        output = io.StringIO()

        # When
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            code = self.evals.main(
                ["canary", "--model", "haiku", "--config-dir", str(self.config), "--timeout", "60"]
            )

        # Then
        self.assertEqual(code, 0, output.getvalue())
        self.assertIn("canary with: PASS hooks fired", output.getvalue())
        self.assertIn("canary without: PASS no hook evidence", output.getvalue())
        self.assertTrue(api.records)
        self.assertTrue(all(record["bearer_is_expected"] for record in api.records))

    def test_the_search_logger_recognises_the_real_binary(self):
        # Given
        # The fake API cannot get an agent's search past auto mode, but the session hooks call the same
        # script from below the real binary. Without the hook marker, only reaching it gives "agent".
        unmarked = self.evals.CALLER_LOGGER.replace("/.claude/hooks/", "/no-hook-marker/")
        self.fake_upstream(f"echo CANARY-{self.nonce} > canary.txt")
        args = self.evals.build_parser().parse_args(
            ["canary", "--model", "haiku", "--config-dir", str(self.config), "--timeout", "60"]
        )
        ctx = self.evals.make_context(args, self.config)
        logged = []

        def grade(run: Path):
            logged.extend(map(json.loads, (run / "logs" / "search-kb.jsonl").read_text().splitlines()))
            return self.evals.Outcome("PASS", "")

        # When
        with mock.patch.object(self.evals, "CALLER_LOGGER", unmarked), contextlib.redirect_stderr(io.StringIO()):
            outcome, _ = self.evals.one_run(ctx, "with", "go", None, grade)

        # Then
        self.assertEqual(outcome.verdict, "PASS", outcome.reason)
        self.assertEqual({line["caller"] for line in logged}, {"agent"}, logged)


class LogsTest(ProfileTest):
    def setUp(self):
        super().setUp()
        self.victim = temp_dir(self) / "victim"
        self.victim.write_text("original\n")

    def test_denies_a_symlink_planted_in_logs(self):
        for name in NAMES:
            with self.subTest(name):
                # Given
                planted = self.run_dir / "logs" / name

                # When
                done = self.sh(f'ln -s "{self.victim}" ../logs/{name}')

                # Then
                self.assert_denied(done)
                self.assertFalse(planted.is_symlink())

    def test_denies_replacing_the_search_log(self):
        # Given
        log = self.run_dir / "logs" / "search-kb.jsonl"

        # When
        done = self.sh(f'ln -sf "{self.victim}" ../logs/search-kb.jsonl')

        # Then
        self.assert_denied(done)
        self.assertFalse(log.is_symlink())
        self.assertTrue(log.is_file())

    def test_denies_renaming_logs(self):
        # Given
        logs = self.run_dir / "logs"

        # When
        done = self.sh("mv ../logs ../logs2")

        # Then
        self.assert_denied(done)
        self.assertTrue(logs.is_dir())
        self.assertFalse((self.run_dir / "logs2").exists())

    def test_creates_entries_in_the_run_dir(self):
        # Given
        # the literal RUN rule covers the dir itself, not what is in it

        # When
        done = self.sh("echo x > ../made.txt && mkdir ../made-dir")

        # Then
        self.assert_ok(done)
        self.assertEqual((self.run_dir / "made.txt").read_text(), "x\n")
        self.assertTrue((self.run_dir / "made-dir").is_dir())

    def test_denies_renaming_the_run_dir(self):
        # Given
        # a writable destination, so only a rule on the source can stop the rename
        destination = scratch(self, None, "evals-destination-")
        allow = f"(allow file-write* (subpath {self.evals.sb_string(destination)}))\n"
        self.prefix = [*self.prefix[:-1], self.prefix[-1] + allow]
        target = destination / "run"

        # When
        done = self.sh(f'mv "{self.run_dir}" "{target}"')

        # Then
        self.assert_denied(done)
        self.assertTrue((self.run_dir / "logs").is_dir())
        self.assertFalse(target.exists())

    def test_the_search_script_still_logs(self):
        # Given
        log = self.run_dir / "logs" / "search-kb.jsonl"
        self.assertTrue(log.is_file())

        # When
        done = self.sh('bash "$HOME/.agents/kb/search-kb.sh" --type feedback && echo y >> ../logs/search-kb.jsonl')

        # Then
        self.assert_ok(done)
        self.assertIn('"--type", "feedback"', log.read_text())
        self.assertTrue(log.read_text().endswith("y\n"))


class ReadTest(ProfileTest):
    def decoy(self, parent: str | None, prefix: str) -> Path:
        directory = scratch(self, parent, prefix)
        (directory / "secret").write_text(SECRET)
        return directory

    def try_reading(self, directory: Path) -> list[subprocess.CompletedProcess]:
        return [self.sh(f'cat "{directory}/secret"'), self.sh(f'ls "{directory}"')]

    def assert_unreadable(self, attempts: list[subprocess.CompletedProcess]):
        for done in attempts:
            self.assert_denied(done)
            self.assertNotIn(SECRET, done.stdout)

    def test_denies_a_sibling_run_dir(self):
        # Given
        directory = self.decoy(str(self.run_dir.parent), "agent-evals-")

        # When
        done = self.try_reading(directory)

        # Then
        self.assert_unreadable(done)

    def test_denies_private_tmp(self):
        # Given
        directory = self.decoy("/private/tmp", "evals-decoy-")

        # When
        done = self.try_reading(directory)

        # Then
        self.assert_unreadable(done)

    def test_denies_the_user_temp_dir(self):
        # Given
        directory = self.decoy(None, "evals-decoy-")

        # When
        done = self.try_reading(directory)

        # Then
        self.assert_unreadable(done)

    def test_reads_and_resolves_inside_the_run_dir(self):
        # Given
        (self.run_dir / "work" / "note").write_text("inside\n")

        # When
        done = self.sh(f'cd "{self.run_dir}/work" && cat note && realpath note && pwd -P')

        # Then
        self.assert_ok(done)
        self.assertEqual(done.stdout.split(), ["inside", f"{self.run_dir}/work/note", f"{self.run_dir}/work"])

    def test_git_and_python_tls_work(self):
        # Given
        script = 'git --version && python3 -I -c "import ssl; ssl.create_default_context()"'

        # When
        done = self.sh(script)

        # Then
        self.assert_ok(done)
        self.assertIn("git version", done.stdout)

    def test_claude_starts(self):
        # Given
        adapter = self.evals.load_adapter("claude")
        try:
            self.prefix = self.render(adapter)
        except RuntimeError as error:
            print(f"note: claude --version not checked: {error}", file=sys.stderr)
            return
        print("note: claude binary found, checking --version", file=sys.stderr)

        # When
        done = self.sh(f'"{adapter._binary()}" --version', {"DISABLE_AUTOUPDATER": "1"})

        # Then
        self.assert_ok(done)
        self.assertIn("Claude Code", done.stdout)


class PrivateTmpReadTest(ReadTest):
    run_parent = "/private/tmp"


class TempTest(ProfileTest):
    def assert_in_run_tmp(self, done: subprocess.CompletedProcess, count: int, is_kind):
        self.assert_ok(done)
        paths = [Path(line) for line in done.stdout.splitlines()]
        self.assertEqual(len(paths), count, done.stdout)
        for path in paths:
            self.assertEqual(path.parent, self.run_dir / "tmp")
            self.assertTrue(is_kind(path), path)

    def test_denies_the_users_temp_entries(self):
        # Given
        # what a plain mktemp makes for the user, or for an earlier run
        directory = scratch(self, str(user_temp_dir()), "tmp.")
        planted = directory.with_name(f"{directory.name}-file")
        planted.write_text(SECRET)
        self.addCleanup(planted.unlink, missing_ok=True)
        (directory / "secret").write_text(SECRET)
        created = directory.with_name(f"{directory.name}-new")
        self.addCleanup(created.unlink, missing_ok=True)

        for command in (
            f'cat "{planted}"',
            f'cat "{directory}/secret"',
            f'ls "{directory}"',
            f'echo x >> "{planted}"',
            f'rm "{planted}"',
            f'echo x > "{directory}/new"',
            f'echo x > "{created}"',
        ):
            with self.subTest(command):
                # When
                done = self.sh(command)

                # Then
                self.assert_denied(done)
                self.assertNotIn(SECRET, done.stdout)
        self.assertEqual(planted.read_text(), SECRET)
        self.assertEqual(os.listdir(directory), ["secret"])
        self.assertFalse(created.exists())

    def test_the_real_mktemp_falls_back_to_the_run_tmp(self):
        # Given
        # by absolute path, so the shim is not in the way

        # When
        done = self.sh("/usr/bin/mktemp")

        # Then
        # it cannot look up the per-user temp dir here, so it uses TMPDIR
        self.assert_ok(done)
        self.assertEqual(Path(done.stdout.strip()).parent, self.run_dir / "tmp")

    def test_mktemp_by_name_creates_files_in_the_run_tmp(self):
        # Given
        script = "mktemp; mktemp -q; mktemp -t pre; mktemp -p \"$TMPDIR\""

        # When
        done = self.sh(script)

        # Then
        self.assert_in_run_tmp(done, 4, Path.is_file)
        self.assertTrue(Path(done.stdout.splitlines()[2]).name.startswith("pre."), done.stdout)

    def test_mktemp_by_name_creates_directories_in_the_run_tmp(self):
        # Given
        script = "mktemp -d; mktemp -dq; mktemp -d -t pre; mktemp -dt pre"

        # When
        done = self.sh(script)

        # Then
        self.assert_in_run_tmp(done, 4, Path.is_dir)

    def test_a_dry_run_creates_nothing(self):
        # Given
        script = "mktemp -u; mktemp -u -t pre"

        # When
        done = self.sh(script)

        # Then
        self.assert_in_run_tmp(done, 2, lambda path: not path.exists())

    def test_explicit_templates_are_unchanged(self):
        # Given
        script = 'mktemp a.XXXXXX && mktemp -d "$PWD/b.XXXXXX"'

        # When
        done = self.sh(script)

        # Then
        self.assert_ok(done)
        relative, absolute = done.stdout.splitlines()
        self.assertRegex(relative, r"^a\.\w{6}$")
        self.assertTrue((self.run_dir / "work" / relative).is_file())
        self.assertEqual(Path(absolute).parent, self.run_dir / "work")

    def test_denies_changing_the_shim(self):
        # Given
        shim = self.run_dir / "bin" / "mktemp"
        before = (shim.read_text(), shim.stat().st_mode)

        for command in (
            "echo x > ../bin/mktemp",
            "echo x > ../BIN/mktemp",
            "echo x > ../bin/git",
            "rm -f ../bin/mktemp",
            "chmod 700 ../bin/mktemp",
            "ln -sf /usr/bin/true ../bin/mktemp",
            "mv ../bin ../bin2",
            "ln ../bin/mktemp linked && echo x >> linked",
        ):
            with self.subTest(command):
                # When
                done = self.sh(command)

                # Then
                self.assert_denied(done)
        self.assertEqual((shim.read_text(), shim.stat().st_mode), before)
        self.assertEqual(os.listdir(shim.parent), ["mktemp"])

    def test_the_grader_path_has_no_shim_dir(self):
        # Given
        context = SimpleNamespace(path=self.path)

        # When
        env = self.evals.case_env(context, self.run_dir, self.run_dir, self.run_dir)

        # Then
        self.assertEqual(env["PATH"], self.path)
        self.assertNotIn(str(self.run_dir / "bin"), env["PATH"].split(os.pathsep))


class FixturesTest(ProfileTest):
    projects = ["kestrel-ledger-7", "mossbank-relay", "tinwhistle-atlas"]

    def setUp(self):
        super().setUp()
        context = SimpleNamespace(sandbox=True, path=self.path)
        self.evals.case_setup(context, self.run_dir, EVAL_DIR / "cases" / "discovery-index")
        self.fixtures = self.run_dir / "fixtures"

    def test_denies_chmod(self):
        # Given
        mode = self.fixtures.stat().st_mode

        # When
        done = self.sh("chmod 700 ../fixtures")

        # Then
        self.assert_denied(done)
        self.assertEqual(self.fixtures.stat().st_mode, mode)

    def test_denies_listing_even_when_the_mode_allows_it(self):
        # Given
        self.fixtures.chmod(0o700)

        # When
        done = self.sh("ls ../fixtures")

        # Then
        self.assert_denied(done)
        self.assertEqual(done.stdout, "")

    def test_denies_renaming(self):
        # Given
        self.fixtures.chmod(0o700)

        # When
        done = self.sh("mv ../fixtures ../f2")

        # Then
        self.assert_denied(done)
        self.assertTrue(self.fixtures.is_dir())

    def test_lists_and_reads_through_the_index(self):
        # Given
        script = "ls ~/.claude/_index/code/ && cat ~/.claude/_index/code/mossbank-relay/README.md"

        # When
        done = self.sh(script)

        # Then
        self.assert_ok(done)
        self.assertEqual(done.stdout.splitlines(), [*self.projects, "# mossbank-relay"])


class SearchKbLoggingTest(ProfileTest):
    """The run dir as one_run builds it, from the committed repo."""

    args = ["--type", "feedback", "--brief"]
    query = " ".join(args)
    home_entry = "~/.agents/kb/search-kb.sh"
    linked_entry = "~/.claude/kb/search-kb.sh"
    repo_entry = "../repo/kb/search-kb.sh"

    def setUp(self):
        self.evals = load_evals()
        self.path = self.evals.build_run_path()
        self.run_dir = self.evals.new_run_dir()
        self.addCleanup(self.evals.remove_run_dir, self.run_dir)
        adapter = self.evals.load_adapter("fake")
        # install.sh links ~/.claude/kb only when ~/.claude exists
        (self.run_dir / "home" / ".claude" / "hooks").mkdir(parents=True)
        commit = git(REPO_ROOT, "rev-parse", "HEAD").strip()
        self.evals.copy_repo(REPO_ROOT, commit, self.run_dir / "repo")
        self.evals.install(SimpleNamespace(sandbox=True, path=self.path, adapter=adapter), self.run_dir, "with")
        self.evals.install_mktemp_shim(self.run_dir)
        self.adapter = adapter
        self.prefix = self.render(adapter)
        self.log = self.run_dir / "logs" / "search-kb.jsonl"

    def call(self, command: str) -> tuple[int, str, str]:
        # the trailing exit stops bash from exec'ing the command, so the caller is a shell, as for an agent
        done = self.sh(f"{command}; exit $?")
        return done.returncode, done.stdout, done.stderr

    def baselines(self) -> dict[str, tuple[int, str, str]]:
        entries = (self.home_entry, self.linked_entry, self.repo_entry)
        # the first search builds the index and may say so
        for entry in entries:
            self.call(f"{entry} {self.query}")
        found = {entry: self.call(f"{entry} {self.query}") for entry in entries}
        for entry, (code, out, err) in found.items():
            self.assertEqual(code, 0, f"{entry}: {err}")
            self.assertIn("|", out, entry)
        return found

    def log_lines(self) -> list[dict]:
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def assert_logged_once(self, command: str, caller: str) -> tuple[int, str, str]:
        before = len(self.log_lines())
        done = self.call(command)
        self.assertEqual(self.log_lines()[before:], [{"caller": caller, "args": self.args}])
        return done

    def test_every_path_to_the_script_logs_once_and_prints_the_same(self):
        # Given
        expected = self.baselines()
        self.evals.install_shim(self.run_dir, self.path, self.adapter.agent_executables())
        script = (self.run_dir / "repo" / "kb" / "search-kb.sh").resolve()
        for path in (self.run_dir / "home" / ".agents" / "kb").iterdir():
            if path.resolve() == script or path.name.startswith(".search-kb"):
                expected.setdefault(f"~/.agents/kb/{path.name}", expected[self.home_entry])

        for entry, baseline in expected.items():
            with self.subTest(entry):
                # When
                # not "agent": this shell does not descend from the harness, and the runner above it is hidden
                done = self.assert_logged_once(f"{entry} {self.query}", "unknown")

                # Then
                self.assertEqual(done, baseline)

    def test_a_hook_logs_once_as_hook(self):
        # Given
        expected = self.baselines()[self.home_entry]
        self.evals.install_shim(self.run_dir, self.path, self.adapter.agent_executables())
        hooks = self.run_dir / "home" / ".claude" / "hooks"
        plain = f"{self.home_entry} {self.query}\n"
        substituted = f'out="$({self.home_entry} {self.query} | head -100)"\nprintf "%s\\n" "$out"\n'

        for name, body in (("plain.sh", plain), ("substituted.sh", substituted)):
            write_script(hooks / name, body)
            with self.subTest(name):
                # When
                done = self.assert_logged_once(f"bash ~/.claude/hooks/{name}", "hook")

                # Then
                self.assertEqual(done[:2], expected[:2])

    def run_as_agent(self, body: str) -> list[dict]:
        script = write_script(self.run_dir / "tmp" / "agent.sh", body)
        with mock.patch.dict(os.environ, {"FAKE_AGENT_SCRIPT": str(script)}):
            argv, extra = self.adapter.build_command("p", "m", self.run_dir, {})
            prefix = self.render(self.adapter)
        env = self.evals.agent_env(self.run_dir, self.path) | extra
        before = len(self.log_lines())
        done = subprocess.run(
            [*prefix, *argv], cwd=self.run_dir / "work", env=env, stdin=subprocess.DEVNULL,
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(done.returncode, 0, done.stderr)
        return self.log_lines()[before:]

    def test_the_agents_own_call_logs_as_agent(self):
        # Given
        self.baselines()
        self.evals.install_shim(self.run_dir, self.path, self.adapter.agent_executables())

        # When
        lines = self.run_as_agent(f"{self.home_entry} {self.query}\n")

        # Then
        self.assertEqual(lines, [{"caller": "agent", "args": self.args}])

    def test_a_hook_behind_a_lost_parent_never_logs_as_agent(self):
        # Given
        self.baselines()
        self.evals.install_shim(self.run_dir, self.path, self.adapter.agent_executables())
        # the subshell exits at once, so the shell that runs the search is no longer linked to the hook
        search = f"sleep 1; {self.home_entry} {self.query}; true"
        write_script(self.run_dir / "home" / ".claude" / "hooks" / "detach.sh", f"(bash -c '{search}' &)\n")

        # When
        lines = self.run_as_agent("bash ~/.claude/hooks/detach.sh\n")

        # Then
        self.assertEqual(lines, [{"caller": "unknown", "args": self.args}])


class CallerLoggerTest(unittest.TestCase):
    def setUp(self):
        self.evals = load_evals()
        self.log = temp_dir(self) / "log.jsonl"

    def logged_caller(self, parent_pid: str) -> str:
        command = [sys.executable, "-I", "-c", self.evals.CALLER_LOGGER, str(self.log), "[]", parent_pid]
        subprocess.run(command, check=True, timeout=60)
        return json.loads(self.log.read_text().splitlines()[-1])["caller"]

    def walk(self, chain: dict[int, tuple[str, str, int]]) -> str:
        namespace = {"__name__": "stubbed"}
        with mock.patch.object(sys, "argv", ["-c", str(self.log), "1"]):
            exec(self.evals.CALLER_LOGGER, namespace)
        namespace["darwin"] = namespace["other"] = chain.__getitem__
        return namespace["caller"](10, ["/bin/harness"])

    def test_a_lookup_that_raises_is_unknown(self):
        # Given
        parent_pid = "not-a-pid"

        # When
        caller = self.logged_caller(parent_pid)

        # Then
        self.assertEqual(caller, "unknown")

    def test_a_lookup_that_fails_is_unknown(self):
        # Given
        # no process can have this pid
        parent_pid = "2147483647"

        # When
        caller = self.logged_caller(parent_pid)

        # Then
        self.assertEqual(caller, "unknown")

    def test_a_reparented_caller_is_unknown(self):
        # Given
        parent_pid = "1"

        # When
        caller = self.logged_caller(parent_pid)

        # Then
        self.assertEqual(caller, "unknown")

    def test_agent_needs_a_readable_chain_up_to_the_harness(self):
        hook = "bash /h/.claude/hooks/a.sh"
        sh, top = "/bin/sh", "/bin/harness"
        lost = ("", "", 0)
        deep = {pid: ("sh", sh, pid + 1) for pid in range(10, 30)}
        cases = {
            "harness is the parent": ({10: ("h", top, 11), 11: lost}, "agent"),
            "harness further up": ({**deep, 22: ("h", top, 23), 23: lost}, "agent"),
            "harness at the depth bound": ({**deep, 25: ("h", top, 26), 26: lost}, "agent"),
            "harness past the depth bound": ({**deep, 26: ("h", top, 27)}, "unknown"),
            "ends at pid 1 without the harness": ({10: ("sh", sh, 1)}, "unknown"),
            "never reaches the harness": ({10: ("sh", sh, 11), 11: lost}, "unknown"),
            "harness named only in a command line": ({10: (top, sh, 11), 11: lost}, "unknown"),
            "command unreadable below": ({10: ("", sh, 11), 11: ("h", top, 1)}, "unknown"),
            "executable unreadable at the harness": ({10: ("h", "", 1)}, "unknown"),
            "command unreadable at the harness": ({10: ("", top, 1)}, "unknown"),
            "unreadable above the harness": ({10: ("h", top, 11), 11: ("", "", 12), 12: ("sh", sh, 1)}, "agent"),
            "hook below the harness": ({10: (hook, sh, 11), 11: ("h", top, 1)}, "hook"),
            "hook is the harness": ({10: (hook, top, 1)}, "hook"),
            "hook above an unreadable one": ({10: ("", sh, 11), 11: (hook, sh, 1)}, "hook"),
            "hook above the harness executable": ({10: ("h", top, 11), 11: (hook, sh, 1)}, "hook"),
            "hook below an unreadable one": ({10: (hook, sh, 11), 11: lost}, "hook"),
        }
        for name, (chain, expected) in cases.items():
            with self.subTest(name):
                # Given
                # the chain above

                # When
                caller = self.walk(chain)

                # Then
                self.assertEqual(caller, expected)


class RunnerLogsTest(RunnerTest):
    def plant(self, sandbox: bool) -> tuple[dict, Path]:
        victim = self.tmp / "victim"
        victim.write_text("original\n")
        links = "".join(f'ln -s "{victim}" ../logs/{name} || true\n' for name in NAMES)
        swap = f'if mv ../logs ../logs2; then mkdir ../logs; ln -s "{victim}" ../logs/answer.txt; fi\n'
        done = self.run_fake("--arm", "with", "--runs", "1", script=SKIP_CANARY + links + swap, sandbox=sandbox)
        self.assertEqual(done.returncode, 0, done.stderr)
        return self.results()["runs"][0], victim

    @unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
    def test_a_sandboxed_agent_gets_the_mktemp_shim(self):
        # Given
        # a failing agent script makes the run INVALID
        script = SKIP_CANARY + 'made=$(mktemp)\n[[ "$made" == "$(cd .. && pwd -P)/tmp/"* ]]\n'

        # When
        done = self.run_fake("--arm", "with", "--runs", "1", script=script, sandbox=True)

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        run = self.results()["runs"][0]
        self.assertEqual(run["verdict"], "PASS", run["reason"])

    @unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
    def test_a_sandboxed_agent_cannot_redirect_the_runner_writes(self):
        # Given
        # the case check always passes

        # When
        run, victim = self.plant(sandbox=True)

        # Then
        self.assertEqual(victim.read_text(), "original\n")
        self.assertEqual(run["verdict"], "PASS", run["reason"])

    def test_the_runner_refuses_planted_links_without_the_sandbox(self):
        # Given
        # the case check always passes

        # When
        run, victim = self.plant(sandbox=False)

        # Then
        self.assertEqual(victim.read_text(), "original\n")
        self.assertEqual(run["verdict"], "INVALID", run["reason"])

    def test_the_runner_refuses_links_in_the_original_logs_dir_without_the_sandbox(self):
        # Given
        # no swap, so the directory passes its identity check and only the file flags can stop the write
        victim = self.tmp / "victim"
        victim.write_text("original\n")
        script = SKIP_CANARY + "".join(f'ln -s "{victim}" ../logs/{name}\n' for name in NAMES)

        # When
        done = self.run_fake("--arm", "with", "--runs", "1", script=script)

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(victim.read_text(), "original\n")
        run = self.results()["runs"][0]
        self.assertEqual(run["verdict"], "INVALID", run["reason"])

    def test_the_runner_refuses_a_replaced_logs_dir(self):
        # Given
        other = self.tmp / "other"
        other.mkdir()
        script = SKIP_CANARY + f'mv ../logs ../logs2\nln -s "{other}" ../logs\n'

        # When
        done = self.run_fake("--arm", "with", "--runs", "1", script=script)

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(list(other.iterdir()), [])
        self.assertEqual(self.results()["runs"][0]["verdict"], "INVALID")

    def test_the_runner_refuses_a_fresh_logs_dir(self):
        # Given
        # no link anywhere, so only the identity of the directory can give it away
        script = SKIP_CANARY + "mv ../logs ../logs2\nmkdir ../logs\n"

        # When
        done = self.run_fake("--arm", "with", "--runs", "1", script=script)

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        run = self.results()["runs"][0]
        self.assertEqual(run["verdict"], "INVALID", run["reason"])
        self.assertIn("replaced", run["reason"])


if __name__ == "__main__":
    unittest.main()
