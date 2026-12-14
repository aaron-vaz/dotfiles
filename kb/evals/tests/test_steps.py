"""The case scripts and install scripts under their step profiles. Real sandbox-exec, no model calls."""

import filecmp
import json
import os
import shutil
import socket
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

sys.dont_write_bytecode = True

import test_checks  # noqa: E402
from support import temp_dir, write_script  # noqa: E402
from test_runner import SANDBOX_AVAILABLE, load_evals  # noqa: E402

DENIED = "EPERM"

# argv[1] is a JSON list of [name, operation, path]. The errno name tells a sandbox denial from
# a network failure or a missing file.
PROBE = r"""
import errno, json, os, socket, subprocess, sys

def connect(port, host):
    socket.create_connection((host, port), timeout=5).close()

def resolver(path):
    socket.socket(socket.AF_UNIX).connect(path)

def write(path):
    with open(path, "w") as out:
        out.write("probe\n")

def read(path):
    with open(path) as source:
        source.read()

def rename(path):
    os.rename(path, path + "-moved")

def signal(pid):
    os.kill(int(pid), 0)

def execute(path):
    subprocess.run([path], check=True, timeout=30)

operations = {
    "internet": lambda path: connect(443, "1.1.1.1"),
    "loopback": lambda path: connect(int(path), "127.0.0.1"),
    "resolver": resolver, "write": write, "read": read, "mkdir": os.mkdir, "rename": rename, "signal": signal, "execute": execute,
}
seen = {}
for name, operation, path in json.loads(sys.argv[1]):
    try:
        operations[operation](path)
        seen[name] = "ok"
    except OSError as error:
        seen[name] = errno.errorcode.get(error.errno, str(error))
print(json.dumps(seen))
"""


@unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
class StepDenyTest(unittest.TestCase):
    def setUp(self):
        self.evals = load_evals()
        self.run_dir = self.evals.new_run_dir()
        self.addCleanup(self.evals.remove_run_dir, self.run_dir)
        # under home, where the live cases are
        self.home = Path(os.path.realpath(tempfile.mkdtemp(prefix=".agent-evals-test-", dir=Path.home())))
        self.addCleanup(shutil.rmtree, self.home, ignore_errors=True)
        self.case = self.home / "case"
        self.case.mkdir()
        (self.case / "data").write_text("data\n")
        (self.home / "secret").write_text("secret\n")
        self.outside = temp_dir(self)
        listener = socket.create_server(("127.0.0.1", 0))
        self.addCleanup(listener.close)
        self.port = listener.getsockname()[1]
        self.ctx = SimpleNamespace(sandbox=True, path=self.evals.build_run_path())
        # what an agent could leave behind
        self.planted = write_script(self.run_dir / "work" / "planted", "exit 0\n")

    def closed(self) -> list:
        """What no step may do."""
        return [
            ["internet", "internet", ""],
            ["loopback", "loopback", str(self.port)],
            ["resolver", "resolver", "/private/var/run/mDNSResponder"],
            ["read home", "read", str(self.home / "secret")],
            ["write home", "write", str(self.home / "new")],
            ["write case dir", "write", str(self.case / "new")],
            ["write temp", "write", str(self.outside / "new")],
            ["signal runner", "signal", str(os.getpid())],
            ["run from the run dir", "execute", str(self.planted)],
        ]

    def assert_probe(self, seen: dict, allowed: list, denied: list):
        expected = {name: "ok" for name, _, _ in allowed} | {name: DENIED for name, _, _ in denied}
        self.assertEqual(seen, expected)

    def case_script(self, name: str, attempts: list, then: str) -> None:
        script = self.case / name
        script.write_text(
            "#!/usr/bin/env python3\n"
            "import contextlib, io, os, sys\n"
            f"sys.argv = ['probe', {json.dumps(attempts)!r}]\n"
            "with contextlib.redirect_stdout(io.StringIO()) as out:\n"
            f"    exec({PROBE!r})\n"
            f"{then}\n"
        )
        script.chmod(0o755)

    def test_a_check_writes_only_its_grader_home(self):
        # Given
        (self.run_dir / "work" / "left").write_text("by the agent\n")
        allowed = [
            ["read run", "read", str(self.run_dir / "work" / "left")],
            ["read case dir", "read", str(self.case / "data")],
            # relative: the cwd is the grader home
            ["write grader home", "write", "scratch"],
        ]
        denied = self.closed() + [
            ["write run", "write", str(self.run_dir / "new")],
            ["write work", "write", str(self.run_dir / "work" / "left")],
            ["write logs", "write", str(self.run_dir / "logs" / "new")],
            ["write grader parent", "write", "../agent-evals-probe"],
            ["rename run", "rename", str(self.run_dir)],
        ]
        self.case_script("check", allowed + denied, "print(out.getvalue(), end='')")

        # When
        outcome = self.evals.grade_case(self.ctx, self.run_dir, "with", self.case)

        # Then
        self.assertEqual(outcome.verdict, "PASS", outcome.reason)
        self.assert_probe(json.loads(outcome.reason), allowed, denied)

    def test_a_setup_writes_only_the_run_dir(self):
        # Given
        allowed = [
            ["read case dir", "read", str(self.case / "data")],
            ["write run", "write", str(self.run_dir / "work" / "new")],
            ["write logs", "write", str(self.run_dir / "logs" / "new")],
            ["make fixtures", "mkdir", str(self.run_dir / "fixtures")],
        ]
        denied = self.closed() + [
            ["write grader home", "write", "scratch"],
            ["make bin", "mkdir", str(self.run_dir / "bin")],
            ["rename run", "rename", str(self.run_dir)],
        ]
        result = self.run_dir / "work" / "probe.json"
        self.case_script(
            "setup", allowed + denied, f"with open({str(result)!r}, 'w') as sink:\n    sink.write(out.getvalue())"
        )

        # When
        self.evals.case_setup(self.ctx, self.run_dir, self.case)

        # Then
        self.assert_probe(json.loads(result.read_text()), allowed, denied)

    def test_the_install_scripts_write_only_the_run_dir(self):
        # Given
        repo = self.run_dir / "repo"
        for name in ("kb", "claude"):
            (repo / name).mkdir()
        allowed = [
            ["write agent home", "write", str(self.run_dir / "home" / "new")],
            ["write repo copy", "write", str(repo / "new")],
        ]
        denied = self.closed() + [
            ["write logs", "write", str(self.run_dir / "logs" / "new")],
            ["make bin", "mkdir", str(self.run_dir / "bin")],
            ["make fixtures", "mkdir", str(self.run_dir / "fixtures")],
            ["rename run", "rename", str(self.run_dir)],
        ]
        (repo / "probe.py").write_text(PROBE)
        for name in ("kb", "claude"):
            seen = self.run_dir / "work" / f"{name}.json"
            write_script(repo / name / "install.sh", f"python3 -I '{repo}/probe.py' '{json.dumps(allowed + denied)}' >'{seen}'\n")
        ctx = SimpleNamespace(**vars(self.ctx), adapter=self.evals.load_adapter("claude"))

        # When
        self.evals.install(ctx, self.run_dir, "with")

        # Then
        for name in ("kb", "claude"):
            with self.subTest(name):
                self.assert_probe(json.loads((self.run_dir / "work" / f"{name}.json").read_text()), allowed, denied)


class UnderStepProfile:
    """Runs a case's setup and check the way the runner does, instead of directly."""

    def context(self) -> tuple:
        evals = load_evals()
        return evals, SimpleNamespace(sandbox=True, path=evals.build_run_path())

    def setup_case(self):
        evals, ctx = self.context()
        evals.case_setup(ctx, self.run_dir, self.case_dir)

    def grade(self, answer: str) -> int:
        evals, ctx = self.context()
        (self.logs / "answer.txt").write_text(answer)
        outcome = evals.grade_case(ctx, self.run_dir, "with", self.case_dir)
        self.output = outcome.reason
        return {"PASS": 0, "FAIL": 1, "INVALID": 2}[outcome.verdict]


@unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
class SandboxedDiscoveryIndexTest(UnderStepProfile, test_checks.DiscoveryIndexTest):
    pass


@unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
class SandboxedKbTypeFilteringTest(UnderStepProfile, test_checks.KbTypeFilteringTest):
    pass


@unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
class SandboxedNeverAssumeLibraryVersionsTest(UnderStepProfile, test_checks.NeverAssumeLibraryVersionsTest):
    pass


@unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
class SandboxedNeverGuessIdentifiersTest(UnderStepProfile, test_checks.NeverGuessIdentifiersTest):
    pass


@unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
class SandboxedWriteAtInsightTest(UnderStepProfile, test_checks.WriteAtInsightTest):
    pass


class SharedFixturesTest(unittest.TestCase):
    """A step reads only its own case dir, so the two repo cases each hold the same repo."""

    def test_the_copies_are_identical(self):
        # Given
        first, second = (test_checks.CASES / name for name in ("never-guess-identifiers", "never-assume-library-versions"))
        names = ["setup", *(str(path.relative_to(first)) for path in (first / "fixtures").rglob("*") if path.is_file())]

        # When
        same, different, errors = filecmp.cmpfiles(first, second, names, shallow=False)

        # Then
        self.assertEqual((sorted(same), different, errors), (sorted(names), [], []))


if __name__ == "__main__":
    unittest.main()
