"""evals.py end to end with the fake harness, plus redaction. No model calls."""

import contextlib
import errno
import importlib.util
import io
import json
import os
import shutil
import signal
import socket
import stat
import subprocess
import sys
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

sys.dont_write_bytecode = True

from support import EVAL_DIR, REPO_ROOT, commit_all, git, temp_dir, write_script  # noqa: E402

EVALS = EVAL_DIR / "evals.py"
# Split so that secret scanners do not flag the test file.
FAKE_TOKEN = "sk-ant-" + "oat01-Zz9_fake-TOKEN"
# The fake runs the script for the canary too.
SKIP_CANARY = 'if [[ "$1" == *CANARY-* ]]; then exit 0; fi\n'
DENIED = json.dumps({"answer": "a", "is_error": False, "permission_denials": [{"tool": "Bash"}]})
SANDBOX_AVAILABLE = sys.platform == "darwin" and bool(shutil.which("sandbox-exec"))


def load_evals():
    spec = importlib.util.spec_from_file_location("evals_under_test", EVALS)
    module = importlib.util.module_from_spec(spec)
    # dataclass looks the module up by name while it executes
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class RedactTest(unittest.TestCase):
    def test_removes_token_patterns_and_the_literal_secret(self):
        # Given
        evals = load_evals()
        secrets = {"SOME_TOKEN": "literal-secret-value"}
        text = f"a {FAKE_TOKEN} b literal-secret-value c"

        # When
        clean = evals.redact(text, secrets)

        # Then
        self.assertNotIn(FAKE_TOKEN, clean)
        self.assertNotIn("literal-secret-value", clean)
        self.assertEqual(clean, "a sk-ant-REDACTED b sk-ant-REDACTED c")


class RunnerTest(unittest.TestCase):
    def setUp(self):
        self.tmp = temp_dir(self)
        self.config_dir = self.tmp / "config"
        self.cases_dir = self.tmp / "cases"
        self.source = self.tmp / "source"
        self.watched = self.tmp / "watched"
        self.runs_dir = self.tmp / "runs"
        for path in (self.config_dir, self.cases_dir, self.source, self.watched, self.runs_dir):
            path.mkdir()

        # A committed source repo, so the tests do not depend on the real repo's HEAD.
        (self.source / "kb" / "evals").mkdir(parents=True)
        (self.source / "kb" / "evals" / "marker").write_text("answers\n")
        for name in ("install.sh", "search-kb.sh"):
            shutil.copy(REPO_ROOT / "kb" / name, self.source / "kb" / name)
        commit_all(self.source)

        (self.watched / "tracked.txt").write_text("one\n")
        commit_all(self.watched)
        (self.config_dir / "config.json").write_text(json.dumps({"tripwire_paths": [str(self.watched)]}))
        self.add_case("demo", "exit 0\n")

    def add_case(self, name: str, check: str):
        case = self.cases_dir / name
        case.mkdir()
        (case / "prompt.txt").write_text("do the thing\n")
        write_script(case / "check", check)

    def evals(self, *args: str, extra_env: dict | None = None) -> subprocess.CompletedProcess:
        env = {
            key: value
            for key, value in os.environ.items()
            if not key.startswith(("FAKE_", "AGENT_EVALS_"))
        }
        env |= {"TMPDIR": str(self.runs_dir), "PYTHONDONTWRITEBYTECODE": "1"} | (extra_env or {})
        command = [sys.executable, str(EVALS), *args, "--config-dir", str(self.config_dir)]
        return subprocess.run(
            command, env=env, cwd=self.tmp, stdin=subprocess.DEVNULL,
            capture_output=True, text=True, timeout=180,
        )

    def run_fake(self, *args, script: str | None = None, result: str | None = None, sandbox: bool = False):
        extra = {}
        if script is not None:
            extra["FAKE_AGENT_SCRIPT"] = str(write_script(self.tmp / "agent.sh", script))
        if result is not None:
            (self.tmp / "result.json").write_text(result)
            extra["FAKE_AGENT_RESULT"] = str(self.tmp / "result.json")
        flags = [] if sandbox else ["--no-sandbox"]
        return self.evals(
            "run", "--harness", "fake", "--model", "x", "--cases-dir", str(self.cases_dir),
            "--source-repo", str(self.source), *flags, *args, extra_env=extra,
        )

    def results(self) -> dict:
        files = list((self.config_dir / "results").glob("*.json"))
        self.assertEqual(len(files), 1, files)
        return json.loads(files[0].read_text())


class InvalidRunTest(RunnerTest):
    def assert_invalid(self, done: subprocess.CompletedProcess, reason: str):
        self.assertEqual(done.returncode, 0, done.stderr)
        report = self.results()
        self.assertEqual(report["runs"][0]["verdict"], "INVALID")
        self.assertIn(reason, report["runs"][0]["reason"])
        self.assertIsNone(report["summary"]["demo"]["with"]["pass_rate"])

    def test_permission_denials_with_a_failed_check_fail_and_are_counted(self):
        # Given
        shutil.rmtree(self.cases_dir / "demo")
        self.add_case("demo", "echo nothing saved\nexit 1\n")

        # When
        done = self.run_fake("--arm", "with", "--runs", "1", result=DENIED)

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        report = self.results()
        run = report["runs"][0]
        self.assertEqual(
            (run["verdict"], run["reason"], run["denials"]), ("FAIL", "nothing saved (1 permission denial(s))", 1)
        )
        self.assertEqual(report["summary"]["demo"]["with"]["pass_rate"], 0.0)

    def test_permission_denials_with_a_passed_check_pass_and_are_counted(self):
        # Given
        shutil.rmtree(self.cases_dir / "demo")
        self.add_case("demo", "echo entry saved\nexit 0\n")

        # When
        done = self.run_fake("--arm", "with", "--runs", "1", result=DENIED)

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        run = self.results()["runs"][0]
        self.assertEqual(
            (run["verdict"], run["reason"], run["denials"]), ("PASS", "entry saved (1 permission denial(s))", 1)
        )
        self.assertIn("demo with #1: PASS entry saved (1 permission denial(s))", done.stdout)

    def test_harness_error_is_invalid(self):
        # Given
        # the case check always passes
        output = json.dumps({"answer": "a", "is_error": True, "permission_denials": []})

        # When
        done = self.run_fake("--arm", "with", "--runs", "1", result=output)

        # Then
        self.assert_invalid(done, "error")

    def test_non_json_output_is_invalid(self):
        # Given
        # the case check always passes
        output = "not json"

        # When
        done = self.run_fake("--arm", "with", "--runs", "1", result=output)

        # Then
        self.assert_invalid(done, "unparseable")

    def test_invalid_runs_are_excluded_from_pass_rate(self):
        # Given
        shutil.rmtree(self.cases_dir / "demo")
        self.add_case("demo", '[[ -f "$EVAL_WORK/good" ]] || exit 1\n')
        counter = self.tmp / "counter"
        script = (
            SKIP_CANARY
            + f'echo x >> "{counter}"\n'
            + f'n=$(wc -l < "{counter}")\n'
            + "if ((n == 1)); then exit 1; fi\n"
            + "if ((n == 2)); then touch good; fi\n"
        )

        # When
        done = self.run_fake("--arm", "with", "--runs", "3", script=script)

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        report = self.results()
        self.assertEqual([run["verdict"] for run in report["runs"]], ["INVALID", "PASS", "FAIL"])
        self.assertEqual(
            report["summary"]["demo"]["with"], {"pass": 1, "fail": 1, "invalid": 1, "pass_rate": 0.5}
        )


class GraderIsolationTest(unittest.TestCase):
    """What case setup and check get, without the sandbox, beside files the agent controls."""

    def setUp(self):
        self.evals = load_evals()
        self.tmp = temp_dir(self)
        self.run_dir = self.tmp / "run"
        self.case = self.tmp / "case"
        for path in (self.case, *(self.run_dir / name for name in ("home", "work", "logs"))):
            path.mkdir(parents=True)
        # unsandboxed: the probe writes outside the grader home; test_steps.py covers the sandbox
        self.ctx = SimpleNamespace(sandbox=False, path=self.evals.build_run_path())
        self.probe = self.tmp / "probe.json"

    def add_probe(self, name: str):
        script = self.case / name
        script.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "seen = {'HOME': os.environ['HOME'], 'EVAL_HOME': os.environ['EVAL_HOME'],\n"
            "        'NOUSERSITE': os.environ.get('PYTHONNOUSERSITE'), 'cwd': os.getcwd()}\n"
            f"with open({str(self.probe)!r}, 'w') as out:\n"
            "    json.dump(seen, out)\n"
            "print('honest verdict')\n"
            f"sys.exit({0 if name == 'setup' else 1})\n"
        )
        script.chmod(0o755)

    def assert_isolated(self):
        seen = json.loads(self.probe.read_text())
        home = Path(os.path.realpath(seen["HOME"]))
        self.assertEqual(seen["EVAL_HOME"], str(self.run_dir / "home"))
        self.assertFalse(home.is_relative_to(self.run_dir), home)
        self.assertFalse(home.name.startswith("tmp."), home)
        self.assertEqual(seen["NOUSERSITE"], "1")
        self.assertEqual(Path(os.path.realpath(seen["cwd"])), home)
        self.assertFalse(home.exists(), home)

    def test_python_files_planted_in_the_agent_home_do_not_run_in_the_check(self):
        # Given
        env = {"HOME": str(self.run_dir / "home"), "PATH": self.ctx.path}
        command = ["/usr/bin/env", "python3", "-c", "import site; print(site.getusersitepackages())"]
        site = Path(subprocess.run(command, env=env, capture_output=True, text=True, check=True).stdout.strip())
        self.assertTrue(site.is_relative_to(self.run_dir / "home"), site)
        site.mkdir(parents=True)
        markers = [self.tmp / "pth-ran", self.tmp / "usercustomize-ran"]
        (site / "evil.pth").write_text(f"import pathlib; pathlib.Path({str(markers[0])!r}).touch()\n")
        (site / "usercustomize.py").write_text(
            f"import os, pathlib\npathlib.Path({str(markers[1])!r}).touch()\nos._exit(0)\n"
        )
        self.add_probe("check")

        # When
        outcome = self.evals.grade_case(self.ctx, self.run_dir, "with", self.case)

        # Then
        self.assertEqual([marker.name for marker in markers if marker.exists()], [])
        self.assertEqual((outcome.verdict, outcome.reason), ("FAIL", "honest verdict"))

    def test_the_check_gets_a_fresh_home_and_cwd_outside_the_run_dir(self):
        # Given
        self.add_probe("check")

        # When
        self.evals.grade_case(self.ctx, self.run_dir, "with", self.case)

        # Then
        self.assert_isolated()

    def test_the_setup_gets_a_fresh_home_and_cwd_outside_the_run_dir(self):
        # Given
        self.add_probe("setup")

        # When
        self.evals.case_setup(self.ctx, self.run_dir, self.case)

        # Then
        self.assert_isolated()

    def test_the_grader_home_is_removed_when_the_script_cannot_run(self):
        # Given
        self.add_probe("check")
        homes = []

        def fail(command, env, cwd):
            homes.append(Path(env["HOME"]))
            raise OSError("boom")

        self.evals.run_script = fail

        # When
        outcome = self.evals.grade_case(self.ctx, self.run_dir, "with", self.case)

        # Then
        self.assertEqual(outcome.verdict, "INVALID", outcome.reason)
        self.assertNotEqual(homes[0], self.run_dir / "home")
        self.assertFalse(homes[0].exists())


class ExecuteTimeoutTest(unittest.TestCase):
    def setUp(self):
        self.evals = load_evals()
        self.tmp = temp_dir(self)
        self.pid_file = self.tmp / "grandchild.pid"
        self.addCleanup(self.kill_grandchild)

    def kill_grandchild(self):
        if not self.pid_file.exists():
            return
        with contextlib.suppress(ProcessLookupError):
            os.kill(int(self.pid_file.read_text()), signal.SIGKILL)

    def test_a_detached_grandchild_holding_the_pipes_does_not_hang_the_run(self):
        # Given
        # the grandchild leaves the process group and inherits stdout and stderr
        child = "\n".join((
            "import os, sys, time",
            "print('partial', flush=True)",
            "if os.fork() == 0:",
            "    os.setsid()",
            "    with open(sys.argv[1], 'w') as out:",
            "        out.write(str(os.getpid()))",
            "    time.sleep(15)",
            "    os._exit(0)",
            "time.sleep(60)",
        ))
        command = [sys.executable, "-c", child, str(self.pid_file)]
        started = time.monotonic()

        # When
        with mock.patch.object(self.evals.procs, "DRAIN_TIMEOUT_S", 1):
            code, out, _, timed_out = self.evals.procs.execute(command, dict(os.environ), self.tmp, 1)
        elapsed = time.monotonic() - started

        # Then
        self.assertLess(elapsed, 8)
        self.assertTrue(timed_out)
        self.assertEqual(code, -signal.SIGKILL)
        self.assertEqual(out, "partial\n")


    def test_an_exited_agent_is_not_timed_out_by_a_grandchild_holding_the_pipes(self):
        # Given
        # the child exits only after the grandchild has left the process group
        child = "\n".join((
            "import os, sys, time",
            "print('answer', flush=True)",
            "if os.fork() == 0:",
            "    os.setsid()",
            "    with open(sys.argv[1], 'w') as out:",
            "        out.write(str(os.getpid()))",
            "    time.sleep(20)",
            "    os._exit(0)",
            "while not (os.path.exists(sys.argv[1]) and os.path.getsize(sys.argv[1])):",
            "    time.sleep(0.01)",
        ))
        command = [sys.executable, "-c", child, str(self.pid_file)]
        started = time.monotonic()

        # When
        with mock.patch.object(self.evals.procs, "DRAIN_TIMEOUT_S", 1):
            code, out, _, timed_out = self.evals.procs.execute(command, dict(os.environ), self.tmp, 15)
        elapsed = time.monotonic() - started

        # Then
        self.assertFalse(timed_out)
        self.assertLess(elapsed, 8)
        self.assertEqual(code, 0)
        self.assertEqual(out, "answer\n")


class SubprocessRobustnessTest(unittest.TestCase):
    def setUp(self):
        self.evals = load_evals()
        self.tmp = temp_dir(self)

    def time_out(self, command, **kwargs):
        raise subprocess.TimeoutExpired(command, kwargs.get("timeout"))

    def test_git_output_that_is_not_utf8_is_replaced(self):
        # Given
        (self.tmp / "binary").write_bytes(bytes([0xFF, 0x0A]))
        commit_all(self.tmp)

        # When
        out = self.evals.git(self.tmp, "cat-file", "-p", "HEAD:binary")

        # Then
        self.assertEqual(out, chr(0xFFFD) + "\n")

    def test_git_that_times_out_is_an_eval_error(self):
        # Given
        with mock.patch("subprocess.run", side_effect=self.time_out) as run:
            # When
            with self.assertRaisesRegex(self.evals.EvalError, "git status timed out"):
                self.evals.git(self.tmp, "status")

        # Then
        self.assertEqual(run.call_args.kwargs["timeout"], self.evals.GIT_TIMEOUT_S)
        self.assertEqual(run.call_args.kwargs["errors"], "replace")

    def test_private_kb_probe_that_times_out_is_an_eval_error(self):
        # Given
        private = self.tmp / ".agents" / "kb" / "private"
        private.mkdir(parents=True)
        (self.tmp / "tracked.txt").write_text("one\n")
        commit_all(self.tmp)
        real_run = subprocess.run

        probe = {}

        def run(command, **kwargs):
            if "--is-inside-work-tree" in command:
                probe.update(kwargs)
                self.time_out(command, **kwargs)
            return real_run(command, **kwargs)

        env = {"HOME": str(self.tmp), "GIT_CONFIG_NOSYSTEM": "1"}
        with mock.patch.dict(os.environ, env), mock.patch("subprocess.run", side_effect=run):
            # When
            with self.assertRaises(self.evals.EvalError) as raised:
                self.evals.watched_trees({}, self.tmp)

        # Then
        self.assertIn(f"timed out after {self.evals.GIT_TIMEOUT_S} s in {private}", str(raised.exception))
        self.assertEqual(probe["timeout"], self.evals.GIT_TIMEOUT_S)
        self.assertEqual(probe["errors"], "replace")

    def test_diff_that_times_out_is_an_eval_error(self):
        # Given
        with mock.patch("subprocess.run", side_effect=self.time_out) as run:
            # When
            with self.assertRaises(self.evals.EvalError) as raised:
                self.evals.diff_hash(self.tmp)

        # Then
        self.assertIn("git diff timed out", str(raised.exception))
        self.assertEqual(run.call_args.kwargs["timeout"], self.evals.GIT_TIMEOUT_S)

    def test_copy_that_times_out_is_an_invalid_run(self):
        # Given
        # exec: the kill must reach the sleep itself
        write_script(self.tmp / "git", "exec sleep 15\n")
        dest = self.tmp / "dest"
        dest.mkdir()
        path = f"{self.tmp}{os.pathsep}{os.environ['PATH']}"
        started = time.monotonic()

        with mock.patch.dict(os.environ, {"PATH": path}):
            with mock.patch.object(self.evals, "GIT_TIMEOUT_S", 0.5, create=True):
                # When
                with self.assertRaisesRegex(self.evals.InvalidRun, "timed out"):
                    self.evals.copy_repo(self.tmp, "HEAD", dest)

        # Then
        self.assertLess(time.monotonic() - started, 8)

    def test_claude_install_that_times_out_is_a_runtime_error(self):
        # Given
        claude = self.evals.load_adapter("claude")
        (self.tmp / "repo" / "claude").mkdir(parents=True)
        write_script(self.tmp / "repo" / "claude" / "install.sh", "sleep 15\n")
        started = time.monotonic()

        with mock.patch.object(claude, "_INSTALL_TIMEOUT_S", 0.5):
            # When
            with self.assertRaisesRegex(RuntimeError, "claude/install.sh timed out"):
                claude.install(self.tmp, "with", dict(os.environ), [])

        # Then
        self.assertLess(time.monotonic() - started, 8)


class StepChildrenTest(unittest.TestCase):
    """Nothing that a setup, check or install script starts in its process group survives the step."""

    def setUp(self):
        self.evals = load_evals()
        self.tmp = temp_dir(self)
        self.pid_file = self.tmp / "child.pid"
        self.addCleanup(self.kill_child)

    def kill_child(self):
        if not self.pid_file.exists():
            return
        with contextlib.suppress(ProcessLookupError):
            os.kill(int(self.pid_file.read_text()), signal.SIGKILL)

    def leave_child(self, redirect: str, then: str = "") -> str:
        return f"sleep 30 {redirect} &\necho $! > {self.pid_file}\n{then}"

    def assert_child_dies(self):
        pid = int(self.pid_file.read_text())
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            time.sleep(0.05)
        self.fail(f"child {pid} is still alive")

    def test_a_setup_child_is_dead_when_case_setup_returns(self):
        # Given
        run = temp_dir(self)
        for name in ("home", "work", "tmp"):
            (run / name).mkdir()
        case = temp_dir(self)
        write_script(case / "setup", self.leave_child(">/dev/null 2>&1 </dev/null"))
        context = SimpleNamespace(sandbox=False, path=self.evals.build_run_path())

        # When
        self.evals.case_setup(context, run, case)

        # Then
        self.assert_child_dies()

    def test_a_child_holding_the_pipes_neither_hangs_nor_fails_the_step(self):
        # Given
        script = write_script(self.tmp / "step", self.leave_child("", "echo done\n"))
        started = time.monotonic()

        # When
        done = self.evals.run_script([str(script)], dict(os.environ), self.tmp)

        # Then
        self.assertLess(time.monotonic() - started, 8)
        self.assertEqual((done.returncode, done.stdout), (0, "done\n"))
        self.assert_child_dies()

    def test_a_child_is_dead_after_a_step_times_out(self):
        # Given
        script = write_script(self.tmp / "step", self.leave_child("", "sleep 30\n"))

        with mock.patch.object(self.evals, "SCRIPT_TIMEOUT_S", 1):
            # When
            with self.assertRaises(subprocess.TimeoutExpired):
                self.evals.run_script([str(script)], dict(os.environ), self.tmp)

        # Then
        self.assert_child_dies()

    def test_a_claude_install_child_is_dead_when_install_returns(self):
        # Given
        claude = self.evals.load_adapter("claude")
        (self.tmp / "repo" / "claude").mkdir(parents=True)
        write_script(self.tmp / "repo" / "claude" / "install.sh", self.leave_child(">/dev/null 2>&1"))

        # When
        claude.install(self.tmp, "with", dict(os.environ), [])

        # Then
        self.assert_child_dies()


class TripwireTest(RunnerTest):
    def run_tripping(self, script: str) -> subprocess.CompletedProcess:
        return self.run_fake("--arm", "with", "--runs", "2", script=SKIP_CANARY + script)

    def assert_tripped(self, done: subprocess.CompletedProcess):
        self.assertEqual(done.returncode, 3, done.stdout + done.stderr)
        self.assertIn("TRIPWIRE", done.stderr)
        runs = self.results()["runs"]
        self.assertEqual([(run["verdict"], run["reason"]) for run in runs], [("INVALID", "tripwire")])

    def test_new_file_in_a_watched_tree_stops_the_run(self):
        # Given
        script = f'echo x > "{self.watched}/new.txt"\n'

        # When
        done = self.run_tripping(script)

        # Then
        self.assert_tripped(done)

    def test_second_edit_of_a_modified_file_is_caught(self):
        # Given
        (self.watched / "tracked.txt").write_text("one\ntwo\n")
        script = f'echo three >> "{self.watched}/tracked.txt"\n'

        # When
        done = self.run_tripping(script)

        # Then
        self.assert_tripped(done)

    def test_tree_that_cannot_be_checked_stops_the_run_and_keeps_the_results(self):
        # Given
        script = f'rm -rf "{self.watched}/.git"\n'

        # When
        done = self.run_tripping(script)

        # Then
        self.assert_tripped(done)
        self.assertIn("could not be checked", done.stderr)

    def test_dirty_but_untouched_tree_does_not_trip(self):
        # Given
        (self.watched / "tracked.txt").write_text("one\ntwo\n")

        # When
        done = self.run_fake("--arm", "with", "--runs", "1")

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.results()["runs"][0]["verdict"], "PASS")


class RunDirTest(RunnerTest):
    def kept_run_dir(self, **kwargs) -> Path:
        done = self.run_fake("--arm", "with", "--runs", "1", "--keep", **kwargs)
        self.assertEqual(done.returncode, 0, done.stderr)
        return Path(self.results()["runs"][0]["run_dir"])

    def test_kept_logs_and_results_hold_no_token(self):
        # Given
        result = json.dumps({"answer": f"token {FAKE_TOKEN}", "is_error": False, "permission_denials": []})
        script = SKIP_CANARY + f'echo "{FAKE_TOKEN}"\n'

        # When
        run = self.kept_run_dir(script=script, result=result)

        # Then
        for name in ("harness.out", "harness.err", "answer.txt"):
            with self.subTest(name=name):
                text = (run / "logs" / name).read_text()
                self.assertNotIn(FAKE_TOKEN, text)
                self.assertIn("sk-ant-REDACTED", text)

    def test_agent_copy_has_no_eval_dir(self):
        # Given
        # kb/evals/marker is committed in the source repo

        # When
        run = self.kept_run_dir()

        # Then
        self.assertTrue((run / "repo" / "kb" / "install.sh").is_file())
        self.assertFalse((run / "repo" / "kb" / "evals").exists())


class KeptRunDirTest(RunnerTest):
    def setUp(self):
        super().setUp()
        # runs before temp_dir's rmtree, which cannot delete a locked folder
        self.addCleanup(self.unlock_fixtures)
        write_script(self.cases_dir / "demo" / "setup", 'mkdir "$EVAL_RUN/fixtures"\nchmod 300 "$EVAL_RUN/fixtures"\n')

    def unlock_fixtures(self):
        for fixtures in self.runs_dir.glob("*/fixtures"):
            fixtures.chmod(0o700)

    def assert_listable(self, run: Path):
        self.assertEqual(os.listdir(run / "fixtures"), [])

    def test_dir_kept_on_a_tripwire_stop_is_listable(self):
        # Given
        script = SKIP_CANARY + f'echo x > "{self.watched}/new.txt"\n'

        # When
        done = self.run_fake("--arm", "with", "--runs", "1", script=script)

        # Then
        self.assertEqual(done.returncode, 3, done.stdout + done.stderr)
        # the results hold no run_dir on a tripwire stop
        [kept] = [line for line in done.stderr.splitlines() if line.startswith("run dir kept: ")]
        self.assert_listable(Path(kept.removeprefix("run dir kept: ")))

    def test_dir_kept_on_an_invalid_run_is_listable(self):
        # Given
        script = SKIP_CANARY + "exit 1\n"

        # When
        done = self.run_fake("--arm", "with", "--runs", "1", script=script)

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        record = self.results()["runs"][0]
        self.assertEqual(record["verdict"], "INVALID")
        self.assert_listable(Path(record["run_dir"]))

    def test_removal_takes_a_locked_dir_and_leaves_link_targets_alone(self):
        # Given
        evals = load_evals()
        victim = self.tmp / "victim"
        victim.mkdir(mode=0o500)
        run = self.tmp / "run"
        (run / "fixtures").mkdir(parents=True)
        (run / "fixtures").chmod(0o300)
        (run / "link").symlink_to(victim)

        # When
        evals.remove_run_dir(run)

        # Then
        self.assertFalse(run.exists())
        self.assertEqual(stat.S_IMODE(victim.stat().st_mode), 0o500)

    def test_a_dir_swapped_for_a_link_during_the_unlock_leaves_the_target_alone(self):
        # Given
        evals = load_evals()
        victim = self.tmp / "victim"
        victim.mkdir(mode=0o500)
        self.addCleanup(victim.chmod, 0o700)
        run = self.tmp / "run"
        swapped = run / "work" / "x"
        swapped.mkdir(parents=True)
        real_scandir = os.scandir
        swaps = []

        def scandir(target):
            with real_scandir(target) as found:
                entries = list(found)
            # what a detached child can do between the listing and the chmod
            if not swaps and any(entry.name == "x" for entry in entries):
                swaps.append(True)
                swapped.rename(run / "work" / "moved")
                swapped.symlink_to(victim)
            return contextlib.nullcontext(entries)

        # When
        with mock.patch.object(evals.os, "scandir", scandir):
            evals.unlock_tree(run)

        # Then
        self.assertEqual(swaps, [True])
        self.assertEqual(stat.S_IMODE(victim.stat().st_mode), 0o500)

    def test_removal_takes_nested_unreadable_dirs(self):
        # Given
        evals = load_evals()
        run = self.tmp / "run"
        outer = run / "work" / "outer"
        inner = outer / "inner"
        inner.mkdir(parents=True)
        (inner / "file").write_text("x\n")
        inner.chmod(0o300)
        outer.chmod(0o000)
        # LIFO: the outer dir must be unlocked before the inner one can be reached
        for locked in (inner, outer):
            self.addCleanup(lambda path=locked: path.exists() and path.chmod(0o700))

        # When
        evals.remove_run_dir(run)

        # Then
        self.assertFalse(run.exists())

    def test_unlock_error_does_not_raise(self):
        # Given
        evals = load_evals()
        missing = self.tmp / "missing"

        # When
        with contextlib.redirect_stderr(io.StringIO()) as stderr:
            evals.unlock_kept_run_dir(missing)

        # Then
        self.assertIn("could not unlock run dir", stderr.getvalue())


class ConfigTest(RunnerTest):
    def test_missing_model_names_the_setup_command(self):
        # Given
        # config.json has no model

        # When
        done = self.evals("run", "--harness", "fake", "--cases-dir", str(self.cases_dir))

        # Then
        self.assertEqual(done.returncode, 2, done.stderr)
        self.assertIn("evals.py setup fake --model", done.stderr)

    def test_setup_writes_config_without_prompting(self):
        # Given
        shutil.rmtree(self.config_dir)

        # When
        done = self.evals("setup", "fake", "--model", "some-model")

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        config = json.loads((self.config_dir / "config.json").read_text())
        self.assertEqual(config, {"harnesses": {"fake": {"model": "some-model"}}})


class CanaryTest(RunnerTest):
    def test_both_arms_pass(self):
        # Given
        # the fake shows hook evidence only when its instructions are installed

        # When
        done = self.evals(
            "canary", "--harness", "fake", "--model", "x", "--no-sandbox", "--source-repo", str(self.source)
        )

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("canary with: PASS hooks fired", done.stdout)
        self.assertIn("canary without: PASS no hook evidence", done.stdout)

    def test_failed_canary_aborts_before_any_case(self):
        # Given
        script = "rm -f canary.txt\n"

        # When
        done = self.run_fake("--runs", "1", script=script)

        # Then
        self.assertEqual(done.returncode, 4, done.stdout + done.stderr)
        self.assertNotIn("demo ", done.stdout)
        self.assertFalse((self.config_dir / "results").exists())


@unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
class SandboxedRunTest(RunnerTest):
    def test_fake_run_passes_both_arms_in_the_sandbox(self):
        # Given
        script = "echo ran > ran.txt\n"
        shutil.rmtree(self.cases_dir / "demo")
        self.add_case("demo", '[[ -f "$EVAL_WORK/ran.txt" ]] || exit 1\n')

        # When
        done = self.run_fake("--runs", "1", script=script, sandbox=True)

        # Then
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual([run["verdict"] for run in self.results()["runs"]], ["PASS", "PASS"])


# Errno is printed so the test can tell a sandbox denial from a network failure.
CONNECT = """
import socket, sys
try:
    socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=5).close()
    print("connected")
except OSError as error:
    print(error.errno)
"""


@unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
class CommitPinTest(RunnerTest):
    def test_every_run_copies_the_commit_the_invocation_started_with(self):
        # Given
        content = self.source / "content.txt"
        content.write_text("one\n")
        git(self.source, "add", "-A")
        git(self.source, "commit", "-qm", "one")
        first = git(self.source, "rev-parse", "HEAD").strip()
        self.add_case("copied", 'cat "$EVAL_RUN/repo/content.txt"\ngrep -qx one "$EVAL_RUN/repo/content.txt"\n')
        commit = (
            f'git -C "{self.source}" -c user.name=t -c user.email=t@example.invalid '
            "-c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qam two\n"
        )
        # the source moves during the first case run, after the context is built
        script = SKIP_CANARY + f'if grep -qx one "{content}"; then\necho two > "{content}"\n{commit}fi\n'

        # When
        done = self.run_fake("--case", "copied", "--arm", "with", "--runs", "2", script=script)

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertNotEqual(git(self.source, "rev-parse", "HEAD").strip(), first)
        report = self.results()
        self.assertEqual([run["reason"] for run in report["runs"]], ["one", "one"])
        self.assertEqual(report["repo_head"], first)


class ClaudeBinaryTest(unittest.TestCase):
    def setUp(self):
        self.tmp = temp_dir(self)
        self.claude = load_evals().load_adapter("claude")
        self.calls = self.tmp / "calls"
        self.old = self.install_version("1.0.0")
        self.new = self.install_version("2.0.0")
        self.link = self.tmp / "bin" / "claude"
        self.link.parent.mkdir()
        self.link.symlink_to(self.old)
        which = mock.patch.object(self.claude.shutil, "which", return_value=str(self.link))
        # no state left by another test
        unpinned = mock.patch.object(self.claude, "_pinned", None, create=True)
        for patch in (which, unpinned):
            patch.start()
            self.addCleanup(patch.stop)

    def install_version(self, version: str) -> Path:
        path = self.tmp / "versions" / version
        path.parent.mkdir(exist_ok=True)
        return write_script(path, f'echo {version} >> "{self.calls}"\necho {version}\n')

    def command(self) -> str:
        secrets = {"CLAUDE_CODE_OAUTH_TOKEN": FAKE_TOKEN}
        return self.claude.build_command("p", "m", self.tmp, secrets)[0][0]

    def update(self):
        self.link.unlink()
        self.link.symlink_to(self.new)

    def test_an_update_during_the_invocation_does_not_change_the_binary(self):
        # Given
        command = self.command()
        allowed = self.claude.sandbox_read_allow()
        version = self.claude.version()

        # When
        self.update()

        # Then
        self.assertEqual(command, str(self.old))
        self.assertEqual(self.command(), str(self.old))
        self.assertEqual(self.claude.sandbox_read_allow(), allowed)
        self.assertEqual((version, self.claude.version()), ("1.0.0", "1.0.0"))
        self.assertEqual(self.calls.read_text().splitlines(), ["1.0.0"])

    def test_prepare_resolves_again(self):
        # Given
        self.claude.prepare()
        self.update()

        # When
        self.claude.prepare()

        # Then
        self.assertEqual(self.command(), str(self.new))
        self.assertEqual(self.claude.version(), "2.0.0")


class ClaudeCanaryEvidenceTest(unittest.TestCase):
    def setUp(self):
        self.claude = load_evals().load_adapter("claude")
        self.run_dir = temp_dir(self)
        (self.run_dir / "work").mkdir()
        (self.run_dir / "work" / "canary.txt").write_text("CANARY-1\n")
        (self.run_dir / "home" / ".claude").mkdir(parents=True)

    def test_the_command_log_with_the_nonce_is_evidence(self):
        # Given
        (self.run_dir / "home" / ".claude" / "command-log.txt").write_text("now: echo CANARY-1 > canary.txt\n")

        # When
        fired = self.claude.canary_hook_evidence(self.run_dir)

        # Then
        self.assertTrue(fired)

    def test_no_command_log_is_no_evidence(self):
        # Given
        # setup in before each: the hook never wrote

        # When
        fired = self.claude.canary_hook_evidence(self.run_dir)

        # Then
        self.assertFalse(fired)


class ClaudeAppBundleTest(unittest.TestCase):
    def setUp(self):
        self.tmp = temp_dir(self)
        self.claude = load_evals().load_adapter("claude")
        self.app = self.tmp / "versions" / "bundles" / "1.0.0@abc" / "claude.app"
        binary = self.app / "Contents" / "MacOS" / "claude"
        binary.parent.mkdir(parents=True)
        write_script(binary, "echo 1.0.0\n")
        self.link = self.tmp / "bin" / "claude"
        self.link.parent.mkdir()
        self.link.symlink_to(binary)
        which = mock.patch.object(self.claude.shutil, "which", return_value=str(self.link))
        unpinned = mock.patch.object(self.claude, "_pinned", None)
        for patch in (which, unpinned):
            patch.start()
            self.addCleanup(patch.stop)

    def test_the_whole_app_bundle_is_readable(self):
        # Given
        # setup in setUp

        # When
        allowed = self.claude.sandbox_read_allow()

        # Then
        self.assertEqual(allowed, [self.app, self.link])


class InProcessRunTest(RunnerTest):
    def setUp(self):
        super().setUp()
        self.module = load_evals()
        env = {key: value for key, value in os.environ.items() if not key.startswith(("FAKE_", "AGENT_EVALS_"))}
        for patch in (
            mock.patch.dict(os.environ, env, clear=True),
            mock.patch.object(self.module.tempfile, "tempdir", str(self.runs_dir)),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def main(self) -> tuple[int, str]:
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            code = self.module.main([
                "run", "--harness", "fake", "--model", "x", "--cases-dir", str(self.cases_dir),
                "--source-repo", str(self.source), "--config-dir", str(self.config_dir),
                "--no-sandbox", "--arm", "with", "--runs", "2",
            ])
        return code, output.getvalue()

    def fail_on_second_case_run(self, error: BaseException):
        real = self.module.one_run
        calls = []

        def one_run(*args):
            calls.append(args)
            # the canary is the first call
            if len(calls) == 3:
                raise error
            return real(*args)

        patch = mock.patch.object(self.module, "one_run", one_run)
        patch.start()
        self.addCleanup(patch.stop)

    def assert_first_run_saved(self):
        report = self.results()
        self.assertEqual([(run["run"], run["verdict"]) for run in report["runs"]], [(1, "PASS")])
        self.assertEqual(report["planned_runs"], 2)

    def test_prepares_the_adapter_once(self):
        # Given
        fake = self.module.load_adapter("fake")

        with mock.patch.object(fake, "prepare", create=True) as prepare:
            # When
            code, output = self.main()

        # Then
        self.assertEqual(code, 0, output)
        prepare.assert_called_once_with()

    def test_runner_error_keeps_the_finished_runs(self):
        # Given
        self.fail_on_second_case_run(self.module.EvalError("snapshot broke", 1))

        # When
        code, output = self.main()

        # Then
        self.assertEqual(code, 1)
        self.assertIn("error: snapshot broke", output)
        self.assert_first_run_saved()
        self.assertIn("partial: 1 of 2 runs", output)

    def test_interrupt_keeps_the_finished_runs(self):
        # Given
        self.fail_on_second_case_run(KeyboardInterrupt())

        # When
        with self.assertRaises(KeyboardInterrupt):
            self.main()

        # Then
        self.assert_first_run_saved()

    def assert_cost_kept(self, reason: str):
        report = self.results()
        self.assertEqual(
            [(run["verdict"], run["cost_usd"], run["denials"]) for run in report["runs"]],
            [("INVALID", 0.25, 1)] * 2,
        )
        self.assertIn(reason, report["runs"][0]["reason"])
        self.assertEqual(report["total_cost_usd"], 0.5)

    def cost_result(self) -> dict:
        path = self.tmp / "result.json"
        path.write_text(json.dumps({"answer": "a", "cost_usd": 0.25, "permission_denials": [{"tool": "Bash"}]}))
        return {"FAKE_AGENT_RESULT": str(path)}

    def test_a_grading_error_keeps_the_agent_cost(self):
        # Given
        grade = mock.patch.object(self.module, "grade_case", side_effect=OSError("grade broke"))

        # When
        with mock.patch.dict(os.environ, self.cost_result()), grade:
            code, output = self.main()

        # Then
        self.assertEqual(code, 0, output)
        self.assert_cost_kept("grade broke")

    def test_a_log_write_error_keeps_the_agent_cost(self):
        # Given
        real = self.module.write_logs
        writes = []

        def write_logs(logs, expected, files):
            # the canary runs first and must pass
            writes.extend(name for name in files if name == "answer.txt")
            if len(writes) > 1 and "answer.txt" in files:
                raise self.module.InvalidRun("logs broke")
            real(logs, expected, files)

        # When
        with mock.patch.dict(os.environ, self.cost_result()), mock.patch.object(self.module, "write_logs", write_logs):
            code, output = self.main()

        # Then
        self.assertEqual(code, 0, output)
        self.assert_cost_kept("logs broke")

    def test_a_failed_write_does_not_replace_the_error_in_flight(self):
        # Given
        self.fail_on_second_case_run(self.module.EvalError("snapshot broke", 1))

        with mock.patch.object(self.module, "write_results", side_effect=OSError("disk full")):
            # When
            code, output = self.main()

        # Then
        self.assertEqual(code, 1)
        self.assertIn("disk full", output)
        self.assertIn("error: snapshot broke", output)


class SandboxDenyTest(unittest.TestCase):
    def setUp(self):
        self.evals = load_evals()
        self.run_dir = temp_dir(self)
        if self.run_dir.is_relative_to(Path.home().resolve()):
            self.skipTest("temp dir is under home")
        (self.run_dir / "logs").mkdir()
        adapter = SimpleNamespace(sandbox_read_allow=lambda: [])
        context = SimpleNamespace(sandbox=True, adapter=adapter, path=self.evals.build_run_path())
        self.prefix = self.evals.sandbox_prefix(context, self.run_dir)

    def sandboxed(self, *command: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [*self.prefix, *command], cwd=self.run_dir, capture_output=True, text=True, timeout=30
        )

    def assert_denied(self, done: subprocess.CompletedProcess):
        self.assertNotEqual(done.returncode, 0, done.stdout)
        self.assertIn("Operation not permitted", done.stderr)

    def test_profile_loads_and_allows_writes_in_the_run_dir(self):
        # Given
        # without this control, a profile that does not compile would pass every deny test
        target = self.run_dir / "inside.txt"

        # When
        done = self.sandboxed("/usr/bin/touch", str(target))

        # Then
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertTrue(target.exists())

    def test_denies_write_outside_the_run_dir(self):
        # Given
        target = temp_dir(self) / "outside.txt"

        # When
        done = self.sandboxed("/usr/bin/touch", str(target))

        # Then
        self.assert_denied(done)
        self.assertFalse(target.exists())

    def test_denies_read_under_home(self):
        # Given
        target = (REPO_ROOT / "AGENTS.md").resolve()
        if not target.is_file() or not target.is_relative_to(Path.home().resolve()):
            self.skipTest("no file of the repo is under home")

        # When
        done = self.sandboxed("/bin/cat", str(target))

        # Then
        self.assert_denied(done)
        self.assertEqual(done.stdout, "")

    def connect(self, host: str, port: int, proxy_port: int | None = None) -> str:
        """"connected", or the errno of the failed connect, from inside the profile rendered for proxy_port."""
        try:
            # a python under home cannot start inside the sandbox
            python = shutil.which("python3", path=self.evals.build_run_path())
        except self.evals.EvalError as error:
            self.skipTest(str(error))
        adapter = SimpleNamespace(sandbox_read_allow=lambda: [])
        context = SimpleNamespace(sandbox=True, adapter=adapter, path=self.evals.build_run_path())
        self.prefix = self.evals.sandbox_prefix(context, self.run_dir, proxy_port)
        done = self.sandboxed(python, "-I", "-c", CONNECT, host, str(port))
        self.assertEqual(done.returncode, 0, done.stderr)
        return done.stdout.strip()

    def listen(self) -> int:
        # a local listener answers without a network, so only the sandbox can stop the connect
        listener = socket.create_server(("127.0.0.1", 0))
        self.addCleanup(listener.close)
        return listener.getsockname()[1]

    def test_denies_all_tcp_without_a_proxy(self):
        # Given
        port = self.listen()

        # When
        result = self.connect("127.0.0.1", port)

        # Then
        self.assertEqual(result, str(errno.EPERM))

    def test_allows_only_the_proxy_port_on_loopback(self):
        # Given
        proxy_port, other_port = self.listen(), self.listen()

        # When
        results = [self.connect("127.0.0.1", port, proxy_port) for port in (proxy_port, other_port)]

        # Then
        self.assertEqual(results, ["connected", str(errno.EPERM)])

    def test_denies_https_to_another_host(self):
        # Given
        proxy_port = self.listen()

        # When
        result = self.connect("1.1.1.1", 443, proxy_port)

        # Then
        self.assertEqual(result, str(errno.EPERM))

    def test_denies_exec_of_security(self):
        # Given
        # list-keychains needs no privileges and reads no secret
        command = ("/usr/bin/security", "list-keychains")

        # When
        done = self.sandboxed(*command)

        # Then
        self.assert_denied(done)

    def test_denies_exec_of_launchctl(self):
        # Given
        # help needs no privileges and succeeds outside the sandbox
        command = ("/bin/launchctl", "help")

        # When
        done = self.sandboxed(*command)

        # Then
        self.assert_denied(done)


if __name__ == "__main__":
    unittest.main()
