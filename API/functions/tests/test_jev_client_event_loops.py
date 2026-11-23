"""Jev calls from several request threads of one process, over a real (local) HTTP connection.

Cloud Functions serves concurrent requests on separate threads, and each
thread runs its async work on an event loop of its own. A TypeSafe client
shared between them keeps a pooled connection bound to the loop that opened
it, and a call from another thread failed with "bound to a different event
loop", so in production most Jev calls fell back to Claude. Faking
`system_one` can't catch this; only a real connection can.
"""
from __future__ import annotations

import functools
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest.mock import patch

import pytest
from pydantic import BaseModel, Field

import jev_client

_RESPONSE = json.dumps({
    "model": "jev-test",
    "usage": {"input_tokens": 10, "output_tokens": 1},
    "answers": {"is_yes": {"type": "noul", "noul": 0.8}},
}).encode()


class _Handler(BaseHTTPRequestHandler):
    # Keep-alive, so the client reuses its pooled connection between calls.
    protocol_version = "HTTP/1.1"

    def do_POST(self):  # noqa: N802 — http.server's naming
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(_RESPONSE)))
        self.end_headers()
        self.wfile.write(_RESPONSE)

    def log_message(self, *args):
        pass


class _Answer(BaseModel):
    is_yes: float = Field(ge=0, le=1, description="Is it yes?")


@pytest.fixture
def local_jev():
    server = ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    client = functools.partial(
        jev_client.AsyncTypeSafeClient, base_url=f"http://127.0.0.1:{server.server_port}"
    )
    with patch.object(jev_client, "AsyncTypeSafeClient", client), \
            patch.object(jev_client, "_api_key", return_value="test-typesafe-key"):
        yield
    server.shutdown()


def test_runs_from_different_threads_each_succeed(local_jev):
    agent = jev_client.lazy_jev_agent(name="test", output_type=_Answer)()
    results: list[object] = []

    def call() -> None:
        try:
            results.append(jev_client.run("test", agent, "material").output.is_yes)
        except Exception as e:  # noqa: BLE001 — reported by the assertion below
            results.append(e)

    # One after another, each on a new thread, like successive requests.
    for _ in range(3):
        thread = threading.Thread(target=call)
        thread.start()
        thread.join()

    assert results == [pytest.approx(0.8)] * 3
