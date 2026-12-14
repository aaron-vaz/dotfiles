"""Loopback reverse proxy that keeps the real API token out of the agent's process.

The client authenticates with a per-instance nonce, which is worthless anywhere else; the proxy
swaps it for the real token on the few allowlisted requests and forwards nothing else.

The agent holds the nonce and can write its own requests, so headers and body are deny-by-default
too: the API must not be asked to reach the network or to spend more on the agent's behalf. The
allowlists hold what claude sends; a claude update that adds something shows up in `refused`.
"""

from __future__ import annotations

import hmac
import http.client
import json
import re
import secrets
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, urlsplit

UPSTREAM = "https://api.anthropic.com"
ALLOWED_REQUESTS = frozenset({("POST", "/v1/messages")})
ALLOWED_QUERIES = frozenset({"", "beta=true"})
MAX_BODY_BYTES = 32 * 1024 * 1024
CLIENT_TIMEOUT_S = 60
UPSTREAM_TIMEOUT_S = 600
CHUNK_BYTES = 65536

# the largest output of the current models and what claude asks for; the API refuses more anyway
MAX_TOKENS = 128_000
MODEL_ALIASES = frozenset({"fable", "haiku", "opus", "sonnet"})
# claude's own subagents (Explore, scout) use it whatever the run's model is
SUBAGENT_MODEL = "claude-haiku-5-5"

# anything else, such as mcp_servers, container or fallbacks, is refused
_FIELDS = frozenset({
    "context_management", "max_tokens", "messages", "metadata", "model", "output_config", "safeguards",
    "stream", "system", "thinking", "tools",
})
# a tool with any other type runs on Anthropic's side
_CLIENT_TOOL_TYPES = (None, "custom")
_TOOL_KEYS = frozenset({"cache_control", "defer_loading", "description", "input_schema", "name", "type"})
# no key can name a URL or an uploaded file; "input" is the client tool's own free-form JSON
_BLOCK_KEYS = {
    "document": {"cache_control", "citations", "context", "source", "title"},
    "image": {"cache_control", "source"},
    "redacted_thinking": {"data"},
    "text": {"cache_control", "citations", "text"},
    "thinking": {"signature", "thinking"},
    "tool_reference": {"tool_name"},
    "tool_result": {"cache_control", "content", "is_error", "tool_use_id"},
    "tool_use": {"cache_control", "caller", "id", "input", "name"},
}
_SOURCE_KEYS = {
    "base64": {"data", "media_type"},
    "content": {"content"},
    "text": {"data", "media_type"},
}

# x-stainless-* and the rest are what claude's SDK sends; every other header is dropped
_FORWARDED_HEADERS = frozenset({
    "accept", "anthropic-beta", "anthropic-dangerous-direct-browser-access", "anthropic-version",
    "content-type", "user-agent", "x-app", "x-claude-code-agent-id", "x-claude-code-session-id",
    "x-stainless-arch", "x-stainless-lang", "x-stainless-os", "x-stainless-package-version",
    "x-stainless-retry-count", "x-stainless-runtime", "x-stainless-runtime-version", "x-stainless-timeout",
})
# betas are refused, not stripped: a silently changed request would pass for claude's behaviour
_BETAS = frozenset({
    "advanced-tool-use-2025-11-20", "afk-mode-2026-01-31", "claude-code-20250219",
    "context-management-2025-06-27", "dangerous-tool-use-2026-09-03", "effort-2025-11-24",
    "extended-cache-ttl-2025-04-11", "interleaved-thinking-2025-05-14",
    "mid-conversation-tool-changes-2026-07-01", "oauth-2025-04-20", "per-turn-control-2026-07-01",
    "thinking-token-count-2026-05-13",
})

_HOP_BY_HOP = frozenset({
    "connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "proxy-connection", "te",
    "trailer", "transfer-encoding", "upgrade",
})
_DROPPED_RESPONSE = _HOP_BY_HOP | {"content-length", "date", "server", "set-cookie"}


class _Refused(Exception):
    pass


def _require(condition: bool, reason: str) -> None:
    if not condition:
        raise _Refused(reason)


def _label(value) -> str:
    """A request's own name for something, only if it is too plain to carry anything else."""
    return value if isinstance(value, str) and re.fullmatch(r"[a-z0-9_]{1,40}", value) else "?"


def _check_object(value, keys: set[str] | frozenset[str], what: str) -> None:
    _require(isinstance(value, dict), f"{what} is not an object")
    for key in value:
        _require(key in keys, f"{what}: field not allowed: {_label(key)}")


def _check_content(content) -> None:
    if isinstance(content, str):
        return
    _require(isinstance(content, list), "content is not text or a list")
    for block in content:
        _require(isinstance(block, dict), "content block is not an object")
        kind = block.get("type")
        _require(isinstance(kind, str) and kind in _BLOCK_KEYS, f"content block not allowed: {_label(kind)}")
        _check_object(block, _BLOCK_KEYS[kind] | {"type"}, f"{kind} block")
        _require(not block.get("citations"), "citations not allowed")
        if "cache_control" in block:
            _check_object(block["cache_control"], {"ttl", "type"}, "cache_control")
        if "caller" in block:
            _require(block["caller"] == {"type": "direct"}, "tool caller not allowed")
        if "source" in block:
            _check_source(block["source"])
        if kind == "tool_result" and "content" in block:
            _check_content(block["content"])


def _check_source(source) -> None:
    kind = source.get("type") if isinstance(source, dict) else None
    _require(isinstance(kind, str) and kind in _SOURCE_KEYS, f"source type not allowed: {_label(kind)}")
    _check_object(source, _SOURCE_KEYS[kind] | {"type"}, "source")
    if kind == "content":
        _check_content(source.get("content"))


def _check_output_config(value) -> None:
    _check_object(value, {"effort"}, "output_config")
    _require(isinstance(value.get("effort", ""), str), "effort is not text")


def _check_tools(tools) -> None:
    _require(isinstance(tools, list), "tools is not a list")
    for tool in tools:
        _require(isinstance(tool, dict), "tool is not an object")
        kind = tool.get("type")
        _require(kind in _CLIENT_TOOL_TYPES, f"server tool not allowed: {_label(kind)}")
        _check_object(tool, _TOOL_KEYS, "tool")
        if "cache_control" in tool:
            _check_object(tool["cache_control"], {"ttl", "type"}, "cache_control")


def _model_allowed(model, run_model: str) -> bool:
    if not isinstance(model, str):
        return False
    if model in (run_model, SUBAGENT_MODEL):
        return True
    # an alias such as "haiku" reaches the API as the id of the version claude picked
    if run_model in MODEL_ALIASES and re.fullmatch(rf"claude-{run_model}-\d{{1,2}}(-\d{{1,2}})?(-\d{{8}})?", model):
        return True
    return False


def _unique(pairs: list) -> dict:
    keys = [key for key, _ in pairs]
    _require(len(keys) == len(set(keys)), "duplicate JSON key")
    return dict(pairs)


def _reject_constant(_) -> None:
    raise _Refused("body is not JSON")


def _checked_body(raw: bytes, run_model: str) -> bytes:
    """The body to forward, written again from what was checked so the API cannot parse it otherwise."""
    try:
        body = json.loads(raw.decode(), object_pairs_hook=_unique, parse_constant=_reject_constant)
    except (ValueError, RecursionError):
        raise _Refused("body is not JSON") from None
    _check_object(body, _FIELDS, "body")

    max_tokens = body.get("max_tokens")
    _require(type(max_tokens) is int and 0 < max_tokens <= MAX_TOKENS, "max_tokens missing or over the ceiling")
    _require(_model_allowed(body.get("model"), run_model), "model not allowed")
    _require(isinstance(body.get("stream", False), bool), "stream is not a boolean")

    messages = body.get("messages")
    _require(isinstance(messages, list), "messages is not a list")
    for message in messages:
        _check_object(message, {"content", "output_config", "role"}, "message")
        _require(message.get("role") in ("assistant", "system", "user"), "message role not allowed")
        _check_content(message.get("content"))
        if "output_config" in message:
            _check_output_config(message["output_config"])
    if "system" in body:
        _check_content(body["system"])
    if "tools" in body:
        _check_tools(body["tools"])
    if "output_config" in body:
        _check_output_config(body["output_config"])

    if "metadata" in body:
        _check_object(body["metadata"], {"user_id"}, "metadata")
    if "thinking" in body:
        _check_object(body["thinking"], {"budget_tokens", "display", "type"}, "thinking")
    if "context_management" in body:
        management = body["context_management"]
        _check_object(management, {"edits"}, "context_management")
        edits = management.get("edits")
        _require(isinstance(edits, list), "context edits are not a list")
        for item in edits:
            # compaction, for one, is a model call of its own
            _check_object(item, {"keep", "type"}, "context edit")
            _require(item.get("type") == "clear_thinking_20251015", "context edit not allowed")
    if "safeguards" in body:
        safeguards = body["safeguards"]
        _require(isinstance(safeguards, list), "safeguards is not a list")
        for item in safeguards:
            # classifier_context is opaque: the API's permission check reads it and nothing fetches from it
            _check_object(item, {"classifier_context", "type"}, "safeguard")
            _require(item.get("type") == "dangerous_tool_use", "safeguard not allowed")
    return json.dumps(body, separators=(",", ":")).encode()


class Proxy:
    """Serves on 127.0.0.1 from a background thread between start() and close().

    `upstream` exists for tests. It is never read from the environment, which the agent's side can shape.
    """

    def __init__(self, token: str, *, model: str, upstream: str = UPSTREAM, max_requests: int | None = None):
        # http.client quotes a bad header value in its error, which would print the token
        if not token or not token.isascii() or not token.isprintable() or " " in token:
            raise ValueError("token must be non-empty printable ASCII without spaces")
        parts = urlsplit(upstream)
        if parts.scheme not in ("http", "https") or not parts.hostname:
            raise ValueError(f"unsupported upstream: {upstream}")
        self._token = token
        self._model = model
        self._upstream = parts
        self._max_requests = max_requests
        self._lock = threading.Lock()
        self.forwarded = 0
        self.refused: list[tuple[int, str]] = []
        # shaped like an OAuth token: the form claude was verified with, and one that log redaction matches
        self.nonce = f"sk-ant-oat01-{secrets.token_urlsafe(48)}"
        self._server: _Server | None = None
        self._thread: threading.Thread | None = None

    @property
    def port(self) -> int:
        return self._server.server_address[1]

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    def start(self) -> Proxy:
        self._server = _Server(("127.0.0.1", 0), _Handler)
        self._server.proxy = self
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()
        return self

    def close(self) -> None:
        if not self._server:
            return
        self._server.shutdown()
        self._server.server_close()
        self._thread.join()
        self._server = None

    def __enter__(self) -> Proxy:
        return self.start()

    def __exit__(self, *_) -> None:
        self.close()

    def _authorised(self, header: str | None) -> bool:
        return hmac.compare_digest((header or "").encode(), f"Bearer {self.nonce}".encode())

    def _take_slot(self) -> bool:
        with self._lock:
            if self._max_requests is not None and self.forwarded >= self._max_requests:
                return False
            self.forwarded += 1
            return True

    def _connect(self) -> http.client.HTTPConnection:
        secure = self._upstream.scheme == "https"
        kind = http.client.HTTPSConnection if secure else http.client.HTTPConnection
        return kind(self._upstream.hostname, self._upstream.port, timeout=UPSTREAM_TIMEOUT_S)


class _Server(ThreadingHTTPServer):
    daemon_threads = True
    proxy: Proxy

    def handle_error(self, request, client_address) -> None:
        # no traceback: exception messages can quote header values
        print(f"proxy: request failed: {type(sys.exc_info()[1]).__name__}", file=sys.stderr)


class _Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = CLIENT_TIMEOUT_S

    def __getattr__(self, name: str):
        # every method, CONNECT included, takes the same checks instead of the built-in 501
        if name.startswith("do_"):
            return self._handle
        raise AttributeError(name)

    def log_message(self, format: str, *args) -> None:
        pass

    def _refuse(self, status: int, reason: str) -> None:
        self.server.proxy.refused.append((status, reason))
        body = f"proxy refused: {reason}\n".encode()
        self.close_connection = True
        self.send_response(status)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _handle(self) -> None:
        proxy = self.server.proxy
        # the raw target: BaseHTTPRequestHandler rewrites a leading "//" in self.path
        target = self.requestline.split()[1]
        path, _, query = target.partition("?")
        decoded = unquote(path)
        length = self.headers.get_all("Content-Length") or ["0"]
        # read before any refusal: closing with unread data resets the connection and loses the reply
        body = None
        oversized = False
        if "Transfer-Encoding" not in self.headers and len(length) == 1 and length[0].isdecimal():
            oversized = int(length[0]) > MAX_BODY_BYTES
            if not oversized:
                body = self.rfile.read(int(length[0]))

        if self.command == "CONNECT":
            return self._refuse(403, "CONNECT")
        if not target.startswith("/"):
            return self._refuse(403, "request target is not a path")
        if "//" in decoded or ".." in decoded or "\\" in decoded or "#" in target:
            return self._refuse(403, "suspicious path")
        authorization = self.headers.get_all("Authorization") or []
        if len(authorization) != 1 or not proxy._authorised(authorization[0]):
            return self._refuse(403, "bad credential")
        if (self.command, path) not in ALLOWED_REQUESTS or query not in ALLOWED_QUERIES:
            return self._refuse(403, f"not allowed: {self.command} {path[:100]}")
        if oversized:
            return self._refuse(413, "request body too large")
        if body is None:
            return self._refuse(400, "bad request body framing")
        betas = ",".join(self.headers.get_all("anthropic-beta") or [])
        if any(beta.strip() not in _BETAS for beta in betas.split(",") if beta.strip()):
            return self._refuse(403, "anthropic-beta value not allowed")
        try:
            body = _checked_body(body, proxy._model)
        except _Refused as refusal:
            return self._refuse(403, str(refusal))
        except RecursionError:
            return self._refuse(403, "body is nested too deeply")
        if not proxy._take_slot():
            return self._refuse(403, "request cap reached")
        self._forward(target, body)

    def _forward(self, target: str, body: bytes) -> None:
        proxy = self.server.proxy
        connection = proxy._connect()
        try:
            try:
                named = {token.strip().lower() for token in self.headers.get("Connection", "").split(",")}
                # without the client's accept-encoding, http.client asks for identity: the reply stays readable
                connection.putrequest(self.command, target, skip_accept_encoding=False)
                for name, value in self.headers.items():
                    if name.lower() in _FORWARDED_HEADERS - named:
                        connection.putheader(name, value)
                connection.putheader("Authorization", f"Bearer {proxy._token}")
                connection.putheader("Content-Length", str(len(body)))
                connection.endheaders(body)
                response = connection.getresponse()
            except (OSError, http.client.HTTPException) as error:
                return self._refuse(502, f"upstream error: {type(error).__name__}")
            # a redirect would send the client somewhere this proxy does not control
            if 300 <= response.status < 400:
                return self._refuse(502, "upstream redirect")
            self._relay(response)
        finally:
            connection.close()

    def _relay(self, response: http.client.HTTPResponse) -> None:
        chunked = self.request_version == "HTTP/1.1"
        self.close_connection = True
        self.send_response(response.status, response.reason)
        for name, value in response.getheaders():
            if name.lower() not in _DROPPED_RESPONSE:
                self.send_header(name, value)
        if chunked:
            self.send_header("Transfer-Encoding", "chunked")
        self.send_header("Connection", "close")
        self.end_headers()
        # read1 returns what has arrived, so server-sent events are not held back.
        # An upstream failure raises before the last chunk, so the client sees a truncated reply.
        while data := response.read1(CHUNK_BYTES):
            self.wfile.write(b"%x\r\n%s\r\n" % (len(data), data) if chunked else data)
            self.wfile.flush()
        # read1 returns b"" rather than raising when a sized body is cut short
        if response.length:
            raise http.client.IncompleteRead(b"", response.length)
        if chunked:
            self.wfile.write(b"0\r\n\r\n")
