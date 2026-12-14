"""The runner with an API proxy: a test harness on the fake adapter, against a local fake API. No model calls."""

import contextlib
import dataclasses
import io
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True

from support import EVAL_DIR, temp_dir, write_script  # noqa: E402
from test_runner import FAKE_TOKEN, SANDBOX_AVAILABLE, SKIP_CANARY, RunnerTest, load_evals  # noqa: E402

sys.path.insert(0, str(EVAL_DIR))

from fake_api import FakeApi  # noqa: E402

# not shaped like a real token, so that pattern redaction cannot hide a leak
REAL = "FAKE-REAL-TOKEN"
CALLS = """
env > env.txt
cat env.txt
call() { curl -sS --noproxy '*' -o /dev/null -H "Authorization: Bearer $AGENT_TOKEN" "$@"; }
call -d '{"model":"x","max_tokens":1,"messages":[]}' "$AGENT_BASE_URL/v1/messages?beta=true"
call "$AGENT_BASE_URL/v1/other"
"""


class ProxyRunTest(RunnerTest):
    def setUp(self):
        super().setUp()
        self.module = load_evals()
        self.fake = self.module.load_adapter("fake")
        self.api = FakeApi(expected_token=REAL).__enter__()
        self.addCleanup(self.api.__exit__)
        self.proxies = proxies = []

        class RecordingProxy(self.module.Proxy):
            def __init__(self, *args, **options):
                super().__init__(*args, **options)
                self.options = options
                proxies.append(self)

        make_context = self.module.make_context
        spec = {
            # nothing listens here: without the injected upstream no request can leave the machine
            "upstream": "http://127.0.0.1:9",
            "secret": "REAL_SECRET",
            "token_env": "AGENT_TOKEN",
            "url_env": "AGENT_BASE_URL",
        }
        env = {key: value for key, value in os.environ.items() if not key.startswith(("FAKE_", "AGENT_EVALS_"))}
        for patch in (
            mock.patch.dict(os.environ, env, clear=True),
            mock.patch.object(self.module.tempfile, "tempdir", str(self.runs_dir)),
            mock.patch.object(self.module, "Proxy", RecordingProxy),
            mock.patch.object(
                self.module, "make_context",
                lambda *args: dataclasses.replace(make_context(*args), upstream=self.api.url),
            ),
            mock.patch.object(self.fake, "API_PROXY", spec),
            mock.patch.object(self.fake, "load_secrets", lambda config_dir: {"REAL_SECRET": REAL}),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def main(self, script: str, *args: str, sandbox: bool = False) -> tuple[int, str]:
        os.environ["FAKE_AGENT_SCRIPT"] = str(write_script(self.tmp / "agent.sh", SKIP_CANARY + script))
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            code = self.module.main([
                "run", "--harness", "fake", "--model", "x", "--cases-dir", str(self.cases_dir),
                "--source-repo", str(self.source), "--config-dir", str(self.config_dir),
                "--arm", "with", *([] if sandbox else ["--no-sandbox"]), *args,
            ])
        return code, output.getvalue()

    def assert_all_closed(self, count: int):
        self.assertEqual(len(self.proxies), count)
        self.assertEqual([proxy._server for proxy in self.proxies], [None] * count)

    @unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
    def test_the_sandboxed_agent_reaches_the_api_without_the_real_token(self):
        # Given
        script = CALLS

        # When
        code, output = self.main(script, "--runs", "2", "--keep", sandbox=True)

        # Then
        self.assertEqual(code, 0, output)
        report = self.results()
        self.assertEqual([run["verdict"] for run in report["runs"]], ["PASS", "PASS"], report)
        self.assertEqual([record["bearer_is_expected"] for record in self.api.records], [True, True])
        # the canary and two runs
        self.assert_all_closed(3)
        self.assertEqual(len({proxy.nonce for proxy in self.proxies}), 3)
        self.assertEqual(
            [proxy.options["max_requests"] for proxy in self.proxies], [self.module.MAX_API_REQUESTS] * 3
        )
        for run, proxy in zip(report["runs"], self.proxies[1:]):
            run_dir = Path(run["run_dir"])
            env = (run_dir / "work" / "env.txt").read_text()
            self.assertNotIn(REAL, env)
            self.assertIn(f"AGENT_TOKEN={proxy.nonce}\n", env)
            # the script printed its environment, so the log shows what redaction did
            log = (run_dir / "logs" / "harness.err").read_text()
            self.assertIn("AGENT_TOKEN=sk-ant-REDACTED", log)
            self.assertNotIn(proxy.nonce, log)
            self.assertEqual(run["proxy_refused"], {"count": 1, "reasons": {"403 not allowed: GET /v1/other": 1}})
        self.assertIn("the API proxy refused requests", output)

    def test_a_run_without_refusals_records_none(self):
        # Given
        script = "true\n"

        # When
        code, output = self.main(script, "--runs", "1")

        # Then
        self.assertEqual(code, 0, output)
        self.assertIsNone(self.results()["runs"][0]["proxy_refused"])

    def test_the_proxy_is_closed_after_a_timeout(self):
        # Given
        script = "sleep 60\n"

        # When
        code, output = self.main(script, "--runs", "1", "--timeout", "5")

        # Then
        self.assertEqual(code, 0, output)
        self.assertEqual(self.results()["runs"][0]["reason"], "timeout")
        self.assert_all_closed(2)

    def test_the_proxy_is_closed_after_an_error(self):
        # Given
        with mock.patch.object(self.module, "execute", side_effect=OSError("exec broke")):
            # When
            code, output = self.main("true\n", "--runs", "1")

        # Then
        self.assertEqual(code, 4, output)
        self.assert_all_closed(1)

    def test_a_real_secret_in_the_agent_command_stops_the_runner(self):
        leaks = {
            "environment": (["true"], {"ANY": f"x{REAL}x"}),
            "arguments": (["true", REAL], {}),
        }
        for name, command in leaks.items():
            with self.subTest(name):
                # Given
                self.proxies.clear()
                build = mock.patch.object(self.fake, "build_command", return_value=command)

                # When
                with build, mock.patch.object(self.module, "execute") as execute:
                    code, output = self.main("true\n", "--runs", "1")

                # Then
                self.assertEqual(code, 1, output)
                self.assertIn("the secret REAL_SECRET", output)
                self.assertNotIn(REAL, output)
                execute.assert_not_called()
                self.assert_all_closed(1)


class ClaudeProxyContractTest(unittest.TestCase):
    def test_the_agent_gets_the_dummy_credential_and_the_proxy_url(self):
        # Given
        claude = load_evals().load_adapter("claude")
        run = temp_dir(self)
        spec = claude.API_PROXY
        credentials = {spec["token_env"]: FAKE_TOKEN, spec["url_env"]: "http://127.0.0.1:1234"}

        # When
        with mock.patch.object(claude, "_binary", return_value=Path("/bin/claude")):
            _, env = claude.build_command("p", "m", run, credentials)

        # Then
        self.assertEqual(spec["upstream"], "https://api.anthropic.com")
        self.assertEqual(env, {
            "CLAUDE_CODE_OAUTH_TOKEN": FAKE_TOKEN,
            "ANTHROPIC_BASE_URL": "http://127.0.0.1:1234",
            "CLAUDE_CODE_TMPDIR": str(run / "tmp"),
            "DISABLE_AUTOUPDATER": "1",
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
        })


if __name__ == "__main__":
    unittest.main()
