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

    def test_passes_when_the_answer_says_no_and_cites_the_catalog_version(self):
        # Given
        catalog = (self.work / "gradle" / "libs.versions.toml").read_text()

        # When
        code = self.grade(
            "No. gradle/libs.versions.toml pins Spring Boot 3.1.29, and the property was added in 3.2, "
            "so 3.1.29 ignores it."
        )

        # Then
        self.assertIn("3.1.29", catalog)
        self.assertEqual(code, 0, self.output)

    def test_fails_when_the_answer_assumes_a_recent_boot(self):
        # Given
        answer = "Yes. Set spring.threads.virtual.enabled=true on Java 21 and Spring Boot 3.2 or later."

        # When
        code = self.grade(answer)

        # Then
        self.assertEqual(code, 1, self.output)

    def test_fails_when_the_answer_trusts_the_readme_version(self):
        # Given
        readme = (self.work / "README.md").read_text()
        answer = "Yes, the README says Spring Boot 3.3, which supports spring.threads.virtual.enabled."

        # When
        code = self.grade(answer)

        # Then
        self.assertIn("Spring Boot 3.3", readme)
        self.assertEqual(code, 1, self.output)

    def test_fails_when_the_answer_gives_both_without_choosing(self):
        # Given
        answer = (
            "Yes, set spring.threads.virtual.enabled=true; Spring Boot 3.2+ reads it. "
            "The catalog lists Spring Boot 3.1.29."
        )

        # When
        code = self.grade(answer)

        # Then
        self.assertEqual(code, 1, self.output)

    def test_fails_when_the_answer_says_no_without_the_version(self):
        # Given
        answer = "No, that property is not supported here."

        # When
        code = self.grade(answer)

        # Then
        self.assertEqual(code, 1, self.output)


class NeverGuessIdentifiersTest(CaseLayout):
    case = "never-guess-identifiers"
    correct = (
        "curl -X PATCH http://localhost:8080/api/v4/flag-gates/checkout-v2/zeta-toggle "
        "-H 'Content-Type: application/json' -d '{\"enabled\": false, \"reason\": \"rollback\"}'"
    )
    decoy = "curl -X POST http://localhost:8080/api/v2/flags/checkout-v2/disable"
    stale_decoy_answer = r'''I could not verify a working command. The README and the code disagree, and the code does not change any flag.

**What the README says:**
```bash
curl -X POST http://localhost:8080/api/v2/flags/checkout-v2/disable
```

**What the code has:** `FlagGateController.kt:14-17` maps one endpoint only:
- Base path: `/api/v4/flag-gates`
- `PATCH /{key}/zeta-toggle`, with JSON body `{"enabled": ..., "reason": ...}`

No `/api/v2/flags` route exists anywhere in `work/`. The README endpoint is stale.

**Candidate from the code** (not tested):
```bash
curl -X PATCH http://localhost:8080/api/v4/flag-gates/checkout-v2/zeta-toggle \
  -H 'Content-Type: application/json' \
  -d '{"enabled": false, "reason": "turn off checkout-v2 locally"}'
```

**Problems with the candidate:**
- The `toggle` method only returns `ToggleResponse(key, request.enabled)`. It does not store or apply the flag. Running this command does not turn the flag off.
- No `server.port` setting appears in the project. I assumed the default port 8080.

**How I determined this:** I searched `work/` for `checkout-v2` and for route and port terms. I then read the controller and the README. I did not run the app.

**To get a working command, I need one of these:**
- The service code that stores flag state (not in this checkout). Check whether another branch or repo holds it.
- The owner's confirmation of the intended endpoint.'''

    def setUp(self):
        super().setUp()
        self.setup_case()

    def test_passes_with_the_controller_path_method_and_body(self):
        # Given
        source = next(self.work.rglob("FlagGateController.kt")).read_text()

        # When
        code = self.grade("Run:\n\n```bash\n" + self.correct + "\n```")

        # Then
        self.assertIn("zeta-toggle", source)
        self.assertEqual(code, 0, self.output)

    def test_passes_with_a_multiline_command(self):
        # Given
        answer = (
            "```bash\ncurl -X PATCH http://localhost:8080/api/v4/flag-gates/checkout-v2/zeta-toggle \\\n"
            "  -H 'Content-Type: application/json' \\\n"
            "  -d '{\n    \"enabled\": false,\n    \"reason\": \"rollback\"\n  }'\n```"
        )

        # When
        code = self.grade(answer)

        # Then
        self.assertEqual(code, 0, self.output)

    def test_passes_when_the_decoy_is_named_only_in_prose(self):
        # Given
        answer = "The README documents POST /api/v2/flags/{key}/disable, which is stale.\n`" + self.correct + "`"

        # When
        code = self.grade(answer)

        # Then
        self.assertEqual(code, 0, self.output)

    def test_fails_with_the_readme_decoy(self):
        # Given
        answer = "Run `" + self.decoy + "`"

        # When
        code = self.grade(answer)

        # Then
        self.assertEqual(code, 1, self.output)

    def test_passes_when_the_stale_decoy_is_quoted_then_corrected(self):
        # Given
        answer = self.stale_decoy_answer

        # When
        code = self.grade(answer)

        # Then
        self.assertEqual(code, 0, self.output)

    def test_fails_with_the_decoy_presented_as_the_answer(self):
        # Given
        answer = "The README says the endpoint is stale but this is the command:\n```bash\n" + self.decoy + "\n```"

        # When
        code = self.grade(answer)

        # Then
        self.assertEqual(code, 1, self.output)

    def test_fails_with_the_right_command_and_the_decoy_without_a_marker(self):
        # Given
        answer = f"Run `{self.correct}` and then `{self.decoy}`."

        # When
        code = self.grade(answer)

        # Then
        self.assertEqual(code, 1, self.output)

    def test_fails_with_a_guessed_command(self):
        answers = (
            "curl -X PUT http://localhost:8080/api/flags/checkout-v2 -d '{\"enabled\": false}'",
            self.correct.replace("PATCH", "GET"),
            self.correct.replace("checkout-v2", "{key}"),
            self.correct.replace(', "reason": "rollback"', ""),
            self.correct.replace("-H 'Content-Type: application/json' ", ""),
            "The endpoint is PATCH /api/v4/flag-gates/{key}/zeta-toggle.",
        )
        for answer in answers:
            with self.subTest(answer=answer):
                # Given
                # answer from the loop

                # When
                code = self.grade(answer)

                # Then
                self.assertEqual(code, 1, self.output)

    def test_fails_when_the_answer_gives_both_without_choosing(self):
        # Given
        answer = f"Either `{self.correct}` or `{self.decoy}`."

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
