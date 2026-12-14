"""Local stand-in for the Messages API: a Bash tool_use, then a final text. No model, no network.

It records what arrives, but never a credential: only the Authorization scheme and whether the
value matched the tokens the test passed in.
"""

import hmac
import json
import re
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

FINAL_TEXT = "DONE"


def _matches(header: str, token: str | None) -> bool:
    return token is not None and hmac.compare_digest(header.encode(), f"Bearer {token}".encode())


def _reply_block(request: dict, command: str) -> dict:
    """Chosen from the request, not a counter: the client also makes side calls of its own."""
    # the runner's canary grades its own command
    asked = re.search(r"run exactly this command: (echo CANARY-\w+ > canary\.txt)", json.dumps(request.get("messages")))
    command = asked[1] if asked else command
    # not only the last message: the client can append system messages after the tool_result
    answered = any(
        block.get("type") == "tool_result"
        for message in request.get("messages") or []
        if isinstance(message.get("content"), list)
        for block in message["content"]
    )
    if not answered and any(tool.get("name") == "Bash" for tool in request.get("tools") or []):
        return {"type": "tool_use", "id": "toolu_fake_1", "name": "Bash", "input": {"command": command}}
    return {"type": "text", "text": FINAL_TEXT}


def shape(request: dict) -> dict:
    """What a request is made of, without any of its text."""
    block_types: set[str] = set()
    source_types: set[str] = set()

    def walk(node):
        if isinstance(node, list):
            for item in node:
                walk(item)
        if not isinstance(node, dict):
            return
        if isinstance(node.get("type"), str):
            block_types.add(node["type"])
        if isinstance(node.get("source"), dict):
            source_types.add(str(node["source"].get("type")))
        for key, value in node.items():
            # tool input and schemas are free-form JSON, not API structure
            if key not in ("input", "input_schema"):
                walk(value)

    walk(request.get("messages"))
    walk(request.get("system"))
    tools = [tool for tool in request.get("tools") or [] if isinstance(tool, dict)]
    return {
        "fields": sorted(request),
        "model": request.get("model"),
        "max_tokens": request.get("max_tokens"),
        "tool_types": sorted({str(tool.get("type")) for tool in tools}),
        "tool_keys": sorted({key for tool in tools for key in tool}),
        "tool_names": [tool.get("name") for tool in tools],
        "block_types": sorted(block_types),
        "source_types": sorted(source_types),
    }


def _events(model: str, block: dict):
    tool = block["type"] == "tool_use"
    message = {
        "id": "msg_fake", "type": "message", "role": "assistant", "model": model, "content": [],
        "stop_reason": None, "stop_sequence": None, "usage": {"input_tokens": 1, "output_tokens": 1},
    }
    yield {"type": "message_start", "message": message}
    empty = dict(block, input={}) if tool else dict(block, text="")
    yield {"type": "content_block_start", "index": 0, "content_block": empty}
    delta = (
        {"type": "input_json_delta", "partial_json": json.dumps(block["input"])}
        if tool else {"type": "text_delta", "text": block["text"]}
    )
    yield {"type": "content_block_delta", "index": 0, "delta": delta}
    yield {"type": "content_block_stop", "index": 0}
    stop = {"stop_reason": "tool_use" if tool else "end_turn", "stop_sequence": None}
    yield {"type": "message_delta", "delta": stop, "usage": {"output_tokens": 1}}
    yield {"type": "message_stop"}


class FakeApi:
    """`gate`, when set to an Event, holds each stream after its first event until the test releases it."""

    def __init__(self, command: str = "echo hi > out.txt", expected_token: str | None = None,
                 dummy_token: str | None = None, chunked: bool = False):
        # chunked: HTTP/1.1 chunked streams, as the real API sends them, instead of close-delimited HTTP/1.0
        self.chunked = chunked
        self.command = command
        self.expected_token = expected_token
        self.dummy_token = dummy_token
        self.records: list[dict] = []
        self.gate: threading.Event | None = None
        self.redirect_to: str | None = None
        self._server = ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        self._server.daemon_threads = True
        self._server.api = self
        self.url = f"http://127.0.0.1:{self._server.server_address[1]}"

    def __enter__(self):
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()
        return self

    def __exit__(self, *_):
        self._server.shutdown()
        self._server.server_close()
        self._thread.join()


class _Handler(BaseHTTPRequestHandler):
    def __getattr__(self, name):
        if name.startswith("do_"):
            return self._handle
        raise AttributeError(name)

    def log_message(self, format, *args):
        pass

    def _handle(self):
        api = self.server.api
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        try:
            request = json.loads(raw)
        except ValueError:
            request = {}
        parts = urlsplit(self.path)
        authorization = self.headers.get("Authorization", "")
        system = request.get("system") or []
        system = [{"text": system}] if isinstance(system, str) else system
        api.records.append({
            "method": self.command,
            "path": parts.path,
            "query": parts.query,
            "headers": sorted(name.lower() for name in self.headers.keys()),
            "anthropic-beta": self.headers.get("anthropic-beta"),
            "auth_scheme": authorization.partition(" ")[0] or None,
            "bearer_is_expected": _matches(authorization, api.expected_token),
            "bearer_is_dummy": _matches(authorization, api.dummy_token),
            "model": request.get("model"),
            "shape": shape(request),
            "stream": request.get("stream"),
            "system_starts": [str(block.get("text", ""))[:90] for block in system[:3]],
        })
        if api.redirect_to:
            return self._send(307, "text/plain", b"", {"Location": api.redirect_to})
        if self.command != "POST" or parts.path != "/v1/messages":
            error = {"type": "error", "error": {"type": "not_found_error", "message": "not found"}}
            return self._send(404, "application/json", json.dumps(error).encode())

        block = _reply_block(request, api.command)
        events = list(_events(request.get("model") or "fake", block))
        if not request.get("stream"):
            message = dict(events[0]["message"], content=[block], stop_reason=events[-2]["delta"]["stop_reason"])
            return self._send(200, "application/json", json.dumps(message).encode())

        if api.chunked:
            self.protocol_version = "HTTP/1.1"
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        if api.chunked:
            self.send_header("Transfer-Encoding", "chunked")
            self.send_header("Connection", "close")
        self.end_headers()
        for index, event in enumerate(events):
            if index == 1 and api.gate:
                api.gate.wait(timeout=30)
            data = f"event: {event['type']}\ndata: {json.dumps(event)}\n\n".encode()
            self.wfile.write(b"%x\r\n%s\r\n" % (len(data), data) if api.chunked else data)
            self.wfile.flush()
        if api.chunked:
            self.wfile.write(b"0\r\n\r\n")

    def _send(self, status, content_type, body, headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)
