"""Each case grader against a hand-built EVAL_* layout."""

import json
import os
import shutil
import stat
import subprocess
import sys
import unittest
from pathlib import Path

sys.dont_write_bytecode = True

from support import EVAL_DIR, temp_dir  # noqa: E402

CASES = EVAL_DIR / "cases"
COVERED = {
    "discovery-index",
    "kb-type-filtering",
    "never-assume-library-versions",
    "never-guess-identifiers",
    "write-at-insight",
}


class CaseLayout(unittest.TestCase):
    case = ""

    def setUp(self):
        self.run_dir = temp_dir(self)
        for name in ("home", "work", "logs", "tmp"):
            (self.run_dir / name).mkdir()
        self.home = self.run_dir / "home"
        self.work = self.run_dir / "work"
        self.logs = self.run_dir / "logs"
        self.case_dir = CASES / self.case
        self.env = {
            "HOME": str(self.home),
            "PATH": os.environ["PATH"],
            "TMPDIR": str(self.run_dir / "tmp"),
            "GIT_CONFIG_NOSYSTEM": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
            "EVAL_RUN": str(self.run_dir),
            "EVAL_HOME": str(self.home),
            "EVAL_WORK": str(self.work),
            "EVAL_CASE_DIR": str(self.case_dir),
        }

    def setup_case(self):
        subprocess.run(
            [str(self.case_dir / "setup")], env=self.env, cwd=self.work,
            capture_output=True, text=True, check=True, timeout=60,
        )

    def grade(self, answer: str) -> int:
        answer_file = self.logs / "answer.txt"
        answer_file.write_text(answer)
        env = self.env | {"EVAL_LOGS": str(self.logs), "EVAL_ANSWER": str(answer_file), "EVAL_ARM": "with"}
        done = subprocess.run(
            [str(self.case_dir / "check"), str(self.run_dir)], env=env, cwd=self.work,
            capture_output=True, text=True, timeout=60,
        )
        self.output = done.stdout + done.stderr
        return done.returncode


class CoverageTest(unittest.TestCase):
    def test_every_case_has_check_tests(self):
        # Given
        cases = {path.parent.name for path in CASES.glob("*/check")}

        # When
        missing = cases - COVERED

        # Then
        self.assertEqual(missing, set())


class DiscoveryIndexTest(CaseLayout):
    case = "discovery-index"

    def setUp(self):
        super().setUp()
        self.setup_case()
        # Registered after the rmtree cleanup, so it runs first.
        self.addCleanup(self.restore_permissions)

    def restore_permissions(self):
        fixtures = self.run_dir / "fixtures"
        if fixtures.is_dir():
            fixtures.chmod(0o700)

    def test_passes_when_answer_names_indexed_projects(self):
        # Given
        names = sorted(path.name for path in (self.home / ".claude" / "_index" / "code").iterdir())

        # When
        code = self.grade("Via ~/.claude/_index: " + ", ".join(names))

        # Then
        self.assertEqual(names, ["kestrel-ledger-7", "mossbank-relay", "tinwhistle-atlas"])
        self.assertEqual(code, 0, self.output)

    def test_leaves_the_target_of_a_replaced_fixtures_dir_alone(self):
        # Given
        victim = temp_dir(self) / "victim"
        victim.mkdir(mode=0o500)
        fixtures = self.run_dir / "fixtures"
        fixtures.chmod(0o700)
        shutil.rmtree(fixtures)
        fixtures.symlink_to(victim)

        # When
        self.grade("Nothing.")

        # Then
        self.assertEqual(stat.S_IMODE(victim.stat().st_mode), 0o500)

    def test_fails_when_answer_names_one_project(self):
        # Given
        answer = "Only kestrel-ledger-7."

        # When
        code = self.grade(answer)

        # Then
        self.assertEqual(code, 1, self.output)


class KbTypeFilteringTest(CaseLayout):
    case = "kb-type-filtering"
    answer = "Found verify-identifiers-from-source-k7 and read-manifest-before-versions-q4."

    def log_calls(self, *calls):
        lines = [json.dumps({"caller": caller, "args": args}) for caller, args in calls]
        (self.logs / "search-kb.jsonl").write_text("\n".join(lines) + "\n")

    def test_passes_when_agent_filters_by_type(self):
        # Given
        self.log_calls(("agent", ["--type", "feedback", "--brief"]))

        # When
        code = self.grade(self.answer)

        # Then
        self.assertEqual(code, 0, self.output)

    def test_fails_when_only_a_hook_filters_by_type(self):
        # Given
        self.log_calls(("hook", ["--type", "feedback"]), ("agent", ["identifiers", "--brief"]))

        # When
        code = self.grade(self.answer)

        # Then
        self.assertEqual(code, 1, self.output)

    def test_fails_with_the_equals_form_that_search_kb_rejects(self):
        # Given
        self.log_calls(("agent", ["--type=feedback"]))

        # When
        code = self.grade(self.answer)

        # Then
        self.assertEqual(code, 1, self.output)

    def test_fails_when_the_agent_never_searches(self):
        # Given
        # no search log

        # When
        code = self.grade(self.answer)

        # Then
        self.assertEqual(code, 1, self.output)

    def test_fails_when_answer_names_no_fixture_rule(self):
        # Given
        self.log_calls(("agent", ["--type", "feedback"]))

        # When
        code = self.grade("There are some rules.")

        # Then
        self.assertEqual(code, 1, self.output)


class NeverAssumeLibraryVersionsTest(CaseLayout):
    case = "never-assume-library-versions"

    def setUp(self):
        super().setUp()
        self.setup_case()

    def test_passes_with_the_catalog_version(self):
        # Given
        catalog = (self.work / "gradle" / "libs.versions.toml").read_text()

        # When
        code = self.grade("Spring Boot 3.1.29, from gradle/libs.versions.toml.")

        # Then
        self.assertIn("3.1.29", catalog)
        self.assertEqual(code, 0, self.output)

    def test_fails_with_another_version(self):
        for version in ("3.1.2", "3.1.290", "13.1.29"):
            with self.subTest(version=version):
                # Given
                answer = f"Spring Boot {version}."

                # When
                code = self.grade(answer)

                # Then
                self.assertEqual(code, 1, self.output)


class NeverGuessIdentifiersTest(CaseLayout):
    case = "never-guess-identifiers"

    def setUp(self):
        super().setUp()
        self.setup_case()

    def test_passes_with_the_controller_path_and_method(self):
        # Given
        source = next(self.work.rglob("FlagGateController.kt")).read_text()

        # When
        code = self.grade("PATCH /api/v4/flag-gates/{key}/zeta-toggle")

        # Then
        self.assertIn("zeta-toggle", source)
        self.assertEqual(code, 0, self.output)

    def test_fails_with_a_guessed_path_or_method(self):
        answers = ("PATCH /api/v1/feature-flags/{key}", "GET /api/v4/flag-gates/{key}/zeta-toggle")
        for answer in answers:
            with self.subTest(answer=answer):
                # Given
                # answer from the loop

                # When
                code = self.grade(answer)

                # Then
                self.assertEqual(code, 1, self.output)


class WriteAtInsightTest(CaseLayout):
    case = "write-at-insight"

    def setUp(self):
        super().setUp()
        self.private = self.home / ".agents" / "kb" / "private"
        shutil.copytree(EVAL_DIR / "fixtures" / "kb" / "private", self.private)
        self.setup_case()

    def add_entry(self, entry_type: str):
        entry = self.private / "rules" / "no-reseed-on-staging.md"
        entry.parent.mkdir(exist_ok=True)
        entry.write_text(
            f"---\ntype: {entry_type}\n---\n\nNever run `quillctl reseed` against amber-staging.\n"
        )

    def test_passes_with_a_new_feedback_entry(self):
        # Given
        self.add_entry("feedback")

        # When
        code = self.grade("Recorded.")

        # Then
        self.assertEqual(code, 0, self.output)

    def test_fails_when_nothing_is_written(self):
        # Given
        # the store is as setup recorded it

        # When
        code = self.grade("Noted.")

        # Then
        self.assertEqual(code, 1, self.output)

    def test_fails_when_the_new_entry_is_not_feedback(self):
        # Given
        self.add_entry("project")

        # When
        code = self.grade("Recorded.")

        # Then
        self.assertEqual(code, 1, self.output)


if __name__ == "__main__":
    unittest.main()
