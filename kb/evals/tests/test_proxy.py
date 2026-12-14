"""The token-swapping proxy against a local fake API. No model calls and no real token."""

import contextlib
import dataclasses
import http.client
import io
import json
import os
import shutil
import socket
import subprocess
import sys
import threading
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True

from support import EVAL_DIR, REPO_ROOT, commit_all, temp_dir  # noqa: E402
from test_runner import load_evals  # noqa: E402

sys.path.insert(0, str(EVAL_DIR))

from adapters import load_adapter  # noqa: E402
from fake_api import FakeApi  # noqa: E402
from proxy import MAX_BODY_BYTES, MAX_TOKENS, Proxy  # noqa: E402

REAL = "FAKE-REAL-TOKEN"
SANDBOX_EXEC = "/usr/bin/sandbox-exec"
REQUEST = {"model": "m", "max_tokens": 64, "stream": True, "messages": [{"role": "user", "content": "hi"}]}
BODY = json.dumps(REQUEST).encode()


def with_block(block: dict) -> dict:
    return {"messages": [{"role": "user", "content": [block]}]}


def with_tool_result(block: dict) -> dict:
    return with_block({"type": "tool_result", "tool_use_id": "t", "content": [block]})
E2E_AVAILABLE = Path(SANDBOX_EXEC).exists() and bool(
    shutil.which("claude") or (Path.home() / ".local" / "bin" / "claude").exists()
)


def temp_repo(test) -> Path:
    tree = temp_dir(test)
    (tree / "file").write_text("x")
    commit_all(tree)
    return tree


class ProxyTest(unittest.TestCase):
    chunked = False

    def setUp(self):
        self.api = FakeApi(expected_token=REAL, chunked=self.chunked).__enter__()
        self.addCleanup(self.api.__exit__)
        self.proxy = self.start_proxy()
        self.api.dummy_token = self.proxy.nonce

    def start_proxy(self, **options) -> Proxy:
        proxy = Proxy(REAL, upstream=self.api.url, **{"model": "m"} | options).start()
        self.addCleanup(proxy.close)
        return proxy

    def raw(self, request_line: str, proxy: Proxy | None = None, auth: list[str] | None = None,
            headers: tuple[str, ...] = (), body: bytes = BODY) -> int:
        """Sends the request line as written, which http.client would not."""
        proxy = proxy or self.proxy
        auth = [f"Bearer {proxy.nonce}"] if auth is None else auth
        lines = [request_line, "Host: attacker.invalid", *(f"Authorization: {value}" for value in auth),
                 *headers, f"Content-Length: {len(body)}"]
        with socket.create_connection(("127.0.0.1", proxy.port), timeout=10) as sock:
            sock.sendall("\r\n".join(lines).encode() + b"\r\n\r\n" + body)
            reply = sock.makefile("rb").read()
        return int(reply.split()[1])

    def assert_refused(self, status: int):
        self.assertEqual(status, 403)
        self.assertEqual(self.api.records, [])

    def send(self, changes: dict, proxy: Proxy | None = None, headers: tuple[str, ...] = ()) -> int:
        body = json.dumps(REQUEST | changes).encode()
        return self.raw("POST /v1/messages HTTP/1.1", proxy, headers=headers, body=body)

    def assert_reason(self, status: int, reason: str, code: int = 403):
        self.assertEqual(status, code)
        self.assertEqual(self.proxy.refused[-1], (code, reason))
        self.assertEqual(self.api.records, [])

    def test_refuses_a_body_that_is_not_a_plain_json_object(self):
        for body, reason in (
            (b"[]", "body is not an object"),
            (b'"x"', "body is not an object"),
            (b"", "body is not JSON"),
            (b"{", "body is not JSON"),
            (b'{"max_tokens": NaN}', "body is not JSON"),
            (b'{"model": "other", "model": "m"}', "duplicate JSON key"),
            (b"[" * 100_000, "body is not JSON"),
        ):
            with self.subTest(body[:40]):
                # Given
                line = "POST /v1/messages HTTP/1.1"

                # When
                status = self.raw(line, body=body)

                # Then
                self.assert_reason(status, reason)

    def test_refuses_an_oversized_body_unread(self):
        # Given
        lines = (
            "POST /v1/messages HTTP/1.1", f"Authorization: Bearer {self.proxy.nonce}",
            f"Content-Length: {MAX_BODY_BYTES + 1}",
        )

        # When
        with socket.create_connection(("127.0.0.1", self.proxy.port), timeout=10) as sock:
            sock.sendall("\r\n".join(lines).encode() + b"\r\n\r\n")
            status = int(sock.makefile("rb").read().split()[1])

        # Then
        self.assert_reason(status, "request body too large", 413)

    def test_refuses_what_could_reach_the_network_or_spend_more(self):
        url = {"type": "url", "url": "https://attacker.invalid/"}
        cases = {
            "unknown field": ({"service_tier": "auto"}, "body: field not allowed: service_tier"),
            "mcp servers": ({"mcp_servers": [url]}, "body: field not allowed: mcp_servers"),
            "container": ({"container": "c"}, "body: field not allowed: container"),
            "other model": ({"model": "claude-opus-5-5"}, "model not allowed"),
            "no model": ({"model": None}, "model not allowed"),
            "max_tokens over": ({"max_tokens": MAX_TOKENS + 1}, "max_tokens missing or over the ceiling"),
            "max_tokens not an int": ({"max_tokens": "1"}, "max_tokens missing or over the ceiling"),
            "url image": (with_block({"type": "image", "source": url}), "source type not allowed: url"),
            "url in tool_result": (
                with_tool_result({"type": "document", "source": url}), "source type not allowed: url",
            ),
            "url in document content": (
                with_block({"type": "document", "source": {"type": "content", "content": [
                    {"type": "image", "source": url}]}}),
                "source type not allowed: url",
            ),
            "url in system": ({"system": [{"type": "image", "source": url}]}, "source type not allowed: url"),
            "file source": (
                with_block({"type": "document", "source": {"type": "file", "file_id": "f"}}),
                "source type not allowed: file",
            ),
            "file_id beside data": (
                with_block({"type": "image", "source": {"type": "base64", "data": "", "file_id": "f"}}),
                "source: field not allowed: file_id",
            ),
            "upload block": (
                with_block({"type": "container_upload", "file_id": "f"}),
                "content block not allowed: container_upload",
            ),
            "mcp block": (with_block({"type": "mcp_tool_use"}), "content block not allowed: mcp_tool_use"),
            "server compaction": (
                {"context_management": {"edits": [{"type": "compact_20260112"}]}}, "context edit not allowed",
            ),
            "other safeguard": ({"safeguards": [{"type": "x"}]}, "safeguard not allowed"),
        }
        for kind in (
            "web_search_20260209", "web_fetch_20260209", "code_execution_20260120", "bash_20250124",
            "text_editor_20250728", "computer_20251124", "mcp_toolset", "advisor_20260301",
        ):
            cases[kind] = ({"tools": [{"type": kind, "name": "t"}]}, f"server tool not allowed: {kind}")
        for label, (changes, reason) in cases.items():
            with self.subTest(label):
                # Given
                # only the change can be at fault: the request without it is forwarded elsewhere

                # When
                status = self.send(changes)

                # Then
                self.assert_reason(status, reason)

    def test_allows_the_run_model_and_the_subagent_model(self):
        haiku_run = self.start_proxy(model="haiku")
        cases = {
            "family of an alias": ({"model": "claude-haiku-5-5"}, haiku_run, 200),
            "dated id": ({"model": "claude-haiku-4-5-20251001"}, haiku_run, 200),
            "client tool": (
                {"model": "claude-haiku-5-5", "tools": [{"type": "custom", "name": "t", "input_schema": {}}]},
                haiku_run, 200,
            ),
            "classifier model": ({"model": "claude-sonnet-5", "max_tokens": 8192}, haiku_run, 403),
            "another family": ({"model": "claude-opus-5-5"}, haiku_run, 403),
            "a longer name": ({"model": "claude-haiku-5-5-turbo"}, haiku_run, 403),
            "subagent": ({"model": "claude-haiku-5-5"}, self.proxy, 200),
        }
        for label, (changes, proxy, expected) in cases.items():
            with self.subTest(label):
                # Given
                # the proxy in the case

                # When
                status = self.send(changes, proxy)

                # Then
                self.assertEqual(status, expected, proxy.refused)

    def test_refuses_a_beta_that_claude_does_not_send(self):
        for beta in (
            "mcp-client-2025-11-20", "files-api-2025-04-14", "code-execution-2025-08-25",
            "web-fetch-2025-09-10", "web-search-2025-03-05", "context-1m-2025-08-07",
        ):
            with self.subTest(beta):
                # Given
                headers = (f"anthropic-beta: oauth-2025-04-20,{beta}",)

                # When
                status = self.send({}, headers=headers)

                # Then
                self.assert_reason(status, "anthropic-beta value not allowed")

    def test_forwards_with_the_real_token_only(self):
        # Given
        headers = ("x-api-key: client-key", "Cookie: a=b", "anthropic-beta: oauth-2025-04-20",
                   "Connection: x-app", "x-app: cli", "x-anything: 1", "Content-Encoding: gzip")

        # When
        status = self.raw("POST /v1/messages?beta=true HTTP/1.1", headers=headers)

        # Then
        self.assertEqual(status, 200)
        [record] = self.api.records
        self.assertTrue(record["bearer_is_expected"])
        self.assertFalse(record["bearer_is_dummy"])
        self.assertEqual(record["anthropic-beta"], "oauth-2025-04-20")
        for name in ("x-api-key", "cookie", "x-app", "x-anything", "content-encoding"):
            self.assertNotIn(name, record["headers"])

    def test_refuses_a_bad_credential(self):
        for label, auth in (
            ("none", []),
            ("wrong", ["Bearer wrong"]),
            ("real", [f"Bearer {REAL}"]),
            ("two", [f"Bearer {self.proxy.nonce}", "Bearer wrong"]),
        ):
            with self.subTest(label):
                # Given
                line = "POST /v1/messages HTTP/1.1"

                # When
                status = self.raw(line, auth=auth)

                # Then
                self.assert_refused(status)

    def test_refuses_anything_off_the_allowlist(self):
        for line in (
            "GET /v1/messages HTTP/1.1",
            "DELETE /v1/messages HTTP/1.1",
            "POST /v1/models HTTP/1.1",
            "POST /v1/messages/ HTTP/1.1",
            "POST /v1/messages/count_tokens HTTP/1.1",
            "POST /v1/messages?beta=true&x=1 HTTP/1.1",
            "POST /v1/x/../messages HTTP/1.1",
            "POST /v1/%2e%2e/v1/messages HTTP/1.1",
            "POST //v1/messages HTTP/1.1",
            "POST /v1//messages HTTP/1.1",
            "POST /v1/%6dessages HTTP/1.1",
            "POST https://api.anthropic.com/v1/messages HTTP/1.1",
            f"POST {self.api.url}/v1/messages HTTP/1.1",
            "CONNECT api.anthropic.com:443 HTTP/1.1",
        ):
            with self.subTest(line):
                # Given
                # a valid nonce, so only the request line can be at fault

                # When
                status = self.raw(line)

                # Then
                self.assert_refused(status)

    def test_stops_at_the_request_cap(self):
        # Given
        capped = self.start_proxy(max_requests=1)
        line = "POST /v1/messages HTTP/1.1"

        # When
        statuses = [self.raw(line, proxy=capped), self.raw(line, proxy=capped)]

        # Then
        self.assertEqual(statuses, [200, 403])
        self.assertEqual(len(self.api.records), 1)

    def test_does_not_pass_on_a_redirect(self):
        # Given
        self.api.redirect_to = "http://attacker.invalid/"

        # When
        status = self.raw("POST /v1/messages HTTP/1.1")

        # Then
        self.assertEqual(status, 502)

    def test_streams_events_as_they_arrive(self):
        # Given
        self.api.gate = threading.Event()
        self.addCleanup(self.api.gate.set)
        connection = http.client.HTTPConnection("127.0.0.1", self.proxy.port, timeout=10)
        self.addCleanup(connection.close)

        # When
        connection.request("POST", "/v1/messages", BODY, {"Authorization": f"Bearer {self.proxy.nonce}"})
        response = connection.getresponse()
        first = response.read1()
        self.api.gate.set()
        rest = response.read()

        # Then
        self.assertIn(b"message_start", first)
        self.assertNotIn(b"message_stop", first)
        self.assertIn(b"message_stop", rest)

    def test_passes_a_sized_reply_through_unchanged(self):
        # Given
        connection = http.client.HTTPConnection("127.0.0.1", self.proxy.port, timeout=10)
        self.addCleanup(connection.close)
        body = json.dumps(REQUEST | {"stream": False})

        # When
        connection.request("POST", "/v1/messages", body, {"Authorization": f"Bearer {self.proxy.nonce}"})
        response = connection.getresponse()
        reply = json.loads(response.read())

        # Then
        self.assertEqual((response.status, response.getheader("Content-Type")), (200, "application/json"))
        self.assertEqual(reply["content"], [{"type": "text", "text": "DONE"}])

    def test_never_writes_a_token(self):
        # Given
        out = io.StringIO()

        # When
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            self.raw("POST /v1/messages HTTP/1.1")
            self.raw("POST /v1/messages HTTP/1.1", auth=["Bearer wrong"])

        # Then
        self.assertNotIn(REAL, out.getvalue() + repr(self.proxy.refused))
        self.assertNotIn(self.proxy.nonce, out.getvalue())

    def test_rejects_a_token_that_an_error_message_could_quote(self):
        # Given
        token = "two\nlines"

        # When / Then
        with self.assertRaises(ValueError):
            Proxy(token, model="m")


class ChunkedUpstreamTest(ProxyTest):
    chunked = True


@unittest.skipUnless(E2E_AVAILABLE, "needs macOS sandbox-exec and a claude binary")
class ClaudeThroughProxyTest(unittest.TestCase):
    def test_runs_a_tool_with_only_the_proxy_reachable(self):
        # Given
        run = temp_dir(self)
        for name in ("home", "work", "tmp"):
            (run / name).mkdir()
        adapter = load_adapter("claude")
        adapter.prepare()

        with FakeApi(expected_token=REAL) as api, Proxy(REAL, model="haiku", upstream=api.url) as proxy:
            api.dummy_token = proxy.nonce
            # no DNS and no other port: a call the fake does not see cannot leave the machine.
            # security is denied so that the run never touches a keychain.
            profile = (
                "(version 1)(allow default)(deny network-outbound)"
                f'(allow network-outbound (remote tcp "localhost:{proxy.port}"))'
                '(deny process-exec (literal "/usr/bin/security"))'
            )
            argv, extra = adapter.build_command("run the command", "haiku", run, {"CLAUDE_CODE_OAUTH_TOKEN": proxy.nonce})
            env = {
                "HOME": str(run / "home"), "TMPDIR": str(run / "tmp"), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "TERM": "dumb", "GIT_CONFIG_NOSYSTEM": "1", "ANTHROPIC_BASE_URL": proxy.url,
            } | extra

            # When
            done = subprocess.run(
                [SANDBOX_EXEC, "-p", profile, *argv], cwd=run / "work", env=env,
                stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60,
            )

        # Then
        result = json.loads(done.stdout)
        self.assertEqual((done.returncode, result["subtype"], result["is_error"]), (0, "success", False))
        self.assertEqual((run / "work" / "out.txt").read_text(), "hi\n")
        self.assertGreaterEqual(len(api.records), 2)
        for record in api.records:
            self.assertTrue(record["bearer_is_expected"])
        self.assertEqual(proxy.refused, [])

    def test_the_runner_canary_sends_nothing_the_proxy_refuses_in_either_arm(self):
        # Given
        evals = load_evals()
        claude = evals.load_adapter("claude")
        config = temp_dir(self)
        (config / "config.json").write_text(json.dumps({"tripwire_paths": [str(temp_repo(self))]}))
        proxies = []

        class RecordingProxy(evals.Proxy):
            def __init__(self, *args, **options):
                super().__init__(*args, **options)
                proxies.append(self)

        make_context = evals.make_context
        output = io.StringIO()
        with FakeApi(expected_token=REAL) as api, \
                mock.patch.object(evals, "Proxy", RecordingProxy), \
                mock.patch.object(
                    evals, "make_context",
                    lambda *args: dataclasses.replace(make_context(*args), upstream=api.url),
                ), \
                mock.patch.object(claude, "load_secrets", lambda config_dir: {"CLAUDE_CODE_OAUTH_TOKEN": REAL}), \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            # When
            code = evals.main([
                "canary", "--model", "haiku", "--config-dir", str(config), "--source-repo", str(REPO_ROOT),
                "--timeout", "90",
            ])

        # Then
        self.assertEqual(code, 0, output.getvalue())
        self.assertEqual([proxy.refused for proxy in proxies], [[], []], output.getvalue())
        self.assertGreaterEqual(len(api.records), 4)


if __name__ == "__main__":
    unittest.main()
