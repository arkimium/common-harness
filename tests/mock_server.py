"""Mock OpenAI Chat Completions and Anthropic Messages streaming endpoints.

The mock implements one tool-calling round trip:
- first request: call write_file, or skill when the prompt says "skill"
- second request: return text after the tool result

It is intentionally tiny and only used by tests/integration.py.
"""

from __future__ import annotations

import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any


TOOL_FILE = "made-by-agent.txt"
FILE_BODY = "hello from mock\n"


def latest_user_text(body: dict[str, Any], anthropic: bool) -> str:
    messages = body.get("messages") or []
    for message in reversed(messages):
        content = message.get("content")
        if isinstance(content, str) and message.get("role") == "user":
            return content
        if isinstance(content, list):
            for block in content:
                if block.get("type") == "text":
                    return block.get("text", "")
    return ""


def tool_result_response_text(result: str) -> str:
    if "SAFE_SHELL_OK" in result:
        return "Tool finished. SHELL_OK ✓"
    if "SECRET_SKILL_TOKEN" in result:
        return "SKILL_TOOL_OK ✓"
    if "OCR RESULT TOKEN" in result:
        return "Tool finished. OCR_TOOL_OK ✓"
    if "ASR RESULT TOKEN" in result:
        return "Tool finished. ASR_TOOL_OK ✓"
    if "mp3 audio" in result:
        return "Tool finished. TTS_TOOL_OK ✓"
    if "Page Title" in result or "Hello fetch" in result:
        return "Tool finished. FETCH_TOOL_OK ✓"
    if "Result One" in result:
        return "Tool finished. SEARCH_TOOL_OK ✓"
    if "HTML BODY TOKEN" in result:
        return "Tool finished. PARSE_TOOL_OK ✓"
    if "Plan written" in result:
        return "Tool finished. PLAN_OK ✓"
    return "Tool finished. FILE_OK ✓"


def tool_result_text(body: dict[str, Any], anthropic: bool) -> str | None:
    messages = body.get("messages") or []
    if not messages:
        return None
    last = messages[-1]
    if anthropic:
        content = last.get("content")
        if isinstance(content, list):
            chunks = [
                block.get("content", "")
                for block in content
                if block.get("type") == "tool_result"
            ]
            if chunks:
                return "\n".join(str(chunk) for chunk in chunks)
        return None
    if last.get("role") == "tool":
        return str(last.get("content", ""))
    return None


class MockState:
    def __init__(self) -> None:
        self.requests: list[dict[str, Any]] = []
        self.slow_requests = 0
        self.release_payload: dict[str, Any] | None = None
        self.release_asset: bytes = b""
        self.release_delay: float = 0.0
        self.lock = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"
    server_version = "MockLLM/1.0"

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        return

    def do_GET(self) -> None:  # noqa: N802
        state = self.server.state  # type: ignore[attr-defined]
        if self.path == "/health":
            self._send(200, {"ok": True})
            return
        if self.path == "/repos/arkimium/common-harness/releases/latest":
            self._send(200, state.release_payload or {})
            return
        if self.path == "/source.tar.gz":
            data = state.release_asset
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            try:
                for offset in range(0, len(data), 16384):
                    self.wfile.write(data[offset : offset + 16384])
                    self.wfile.flush()
                    if state.release_delay:
                        time.sleep(state.release_delay)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
            return
        if self.path.endswith("/models"):
            authorization = self.headers.get("Authorization", "")
            api_key = self.headers.get("x-api-key", "")
            credential = authorization or api_key
            if any(marker in credential for marker in (
                "bad-key", "invalid-key", "sk-invalid"
            )):
                self._send(
                    401,
                    {"error": {"message": "invalid api key"}},
                )
                return
            self._send(
                200,
                {
                    "object": "list",
                    "data": [
                        {"id": "mock-openai", "object": "model"},
                        {"id": "mock-alt", "object": "model"},
                        {"id": "mock-claude", "object": "model"},
                    ],
                },
            )
            return
        if self.path.startswith("/page"):
            self._send_raw(
                200,
                b"<html><body><h1>Page Title</h1>"
                b"<p>Hello fetch &amp; text</p></body></html>",
                "text/html",
            )
            return
        if self.path.startswith("/search"):
            self._send(
                200,
                {
                    "results": [
                        {
                            "title": "Result One",
                            "url": "https://example.test/one",
                            "snippet": "First mock result",
                        }
                    ]
                },
            )
            return
        self._send(404, {"error": {"message": "not found"}})

    def _send_raw(self, status: int, data: bytes, content_type: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self) -> None:  # noqa: N802
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length)
        if self.path.endswith("/audio/transcriptions"):
            with self.server.state.lock:  # type: ignore[attr-defined]
                self.server.state.requests.append(  # type: ignore[attr-defined]
                    {
                        "path": self.path,
                        "body": {"raw": raw.decode("utf-8", "ignore")},
                        "authorization": bool(self.headers.get("Authorization")),
                    }
                )
            self._send(200, {"text": "ASR RESULT TOKEN"})
            return
        if self.path.endswith("/audio/speech"):
            with self.server.state.lock:  # type: ignore[attr-defined]
                self.server.state.requests.append(  # type: ignore[attr-defined]
                    {
                        "path": self.path,
                        "body": {"raw": raw.decode("utf-8", "ignore")},
                        "authorization": bool(self.headers.get("Authorization")),
                    }
                )
            self._send_raw(200, b"AUDIO_BYTES", "audio/mpeg")
            return
        try:
            body = json.loads(raw or b"{}")
        except json.JSONDecodeError:
            self._send(400, {"error": {"message": "invalid JSON"}})
            return

        with self.server.state.lock:  # type: ignore[attr-defined]
            self.server.state.requests.append(  # type: ignore[attr-defined]
                {
                    "path": self.path,
                    "body": body,
                    "authorization": bool(
                        self.headers.get("Authorization")
                        or self.headers.get("x-api-key")
                    ),
                }
            )

        if self.path.endswith("/chat/completions"):
            if body.get("stream") is False:
                self._send(
                    200,
                    {
                        "choices": [
                            {
                                "message": {
                                    "role": "assistant",
                                    "content": "OCR RESULT TOKEN",
                                }
                            }
                        ]
                    },
                )
            else:
                self._openai(body)
        elif self.path.endswith("/messages"):
            if body.get("stream") is False:
                self._send(
                    200,
                    {
                        "content": [
                            {"type": "text", "text": "OCR RESULT TOKEN"}
                        ]
                    },
                )
            else:
                self._anthropic(body)
        else:
            self._send(404, {"error": {"message": "unknown endpoint"}})

    def _send(self, status: int, payload: dict[str, Any]) -> None:
        data = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _start_sse(self) -> None:
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()

    def _openai_sse(self, payload: dict[str, Any]) -> None:
        data = json.dumps(payload, ensure_ascii=False)
        self.wfile.write(f"data: {data}\n\n".encode("utf-8"))
        self.wfile.flush()

    def _anthropic_sse(self, event: str, payload: dict[str, Any]) -> None:
        data = json.dumps(payload, ensure_ascii=False)
        self.wfile.write(
            f"event: {event}\ndata: {data}\n\n".encode("utf-8")
        )
        self.wfile.flush()

    def _mock_tool(self, text: str) -> tuple[str, dict[str, Any]]:
        lower = text.lower()
        if "plan task" in lower:
            return "update_plan", {
                "plan": "# Mock Plan\n\n1. Ship the feature.",
                "todos": [
                    {"content": "finished example", "status": "completed"},
                    {"content": "next example", "status": "pending"},
                ],
            }
        if "safe shell" in lower:
            return "bash", {"command": "echo SAFE_SHELL_OK"}
        if "sensitive shell" in lower:
            return "bash", {"command": "rm -f protected.txt"}
        if "parse file" in lower:
            return "parse_file", {"path": "sample.html"}
        if "web fetch" in lower:
            port = self.server.server_address[1]  # type: ignore[attr-defined]
            return "web_fetch", {"url": f"http://127.0.0.1:{port}/page"}
        if "web search" in lower:
            return "web_search", {"query": "capability query", "limit": 3}
        if "ocr image" in lower:
            return "ocr_image", {"path": "sample.png"}
        if "transcribe audio" in lower:
            return "transcribe_audio", {"path": "sample.wav"}
        if "text to speech" in lower:
            return "text_to_speech", {
                "text": "hello",
                "path": "out.mp3",
                "format": "mp3",
            }
        if "skill" in lower:
            return "skill", {"name": "demo"}
        return "write_file", {"path": TOOL_FILE, "content": FILE_BODY}

    def _openai(self, body: dict[str, Any]) -> None:
        result = tool_result_text(body, anthropic=False)
        if result is not None:
            self._openai_text(tool_result_response_text(result))
            return

        text = latest_user_text(body, anthropic=False)
        if "[Conversation transcript to compress]" in text:
            self._openai_text("COMPRESSED_SUMMARY_TOKEN")
            return
        if "http error" in text.lower():
            self._send(401, {"error": {"message": "mock unauthorized"}})
            return
        if "slow" in text.lower():
            with self.server.state.lock:  # type: ignore[attr-defined]
                self.server.state.slow_requests += 1  # type: ignore[attr-defined]
                slow_count = self.server.state.slow_requests  # type: ignore[attr-defined]
            if slow_count == 1:
                self._start_sse()
                self._openai_sse(
                    {
                        "choices": [
                            {
                                "index": 0,
                                "delta": {
                                    "role": "assistant",
                                    "reasoning_content": "Slow mock thinking.",
                                    "content": "SLOW_PART_1 ",
                                },
                                "finish_reason": None,
                            }
                        ]
                    }
                )
                try:
                    for index in range(40):
                        time.sleep(0.2)
                        self._openai_sse(
                            {
                                "choices": [
                                    {
                                        "index": 0,
                                        "delta": {"content": f"slow-{index} "},
                                        "finish_reason": None,
                                    }
                                ]
                            }
                        )
                except (BrokenPipeError, ConnectionResetError, OSError):
                    pass
                return
            self._openai_text("SLOW_RETRY_OK ✓")
            return
        self._start_sse()
        tool_name, tool_input = self._mock_tool(text)
        arguments = json.dumps(tool_input)
        self._openai_sse(
            {
                "choices": [
                    {
                        "index": 0,
                        "delta": {
                            "role": "assistant",
                            "reasoning_content": "Mock thinking about the next tool call.",
                        },
                        "finish_reason": None,
                    }
                ]
            }
        )
        self._openai_sse(
            {
                "id": "chatcmpl_mock",
                "object": "chat.completion.chunk",
                "choices": [
                    {
                        "index": 0,
                        "delta": {
                            "role": "assistant",
                            "tool_calls": [
                                {
                                    "index": 0,
                                    "id": "call_mock_1",
                                    "type": "function",
                                    "function": {"name": tool_name, "arguments": ""},
                                }
                            ],
                        },
                        "finish_reason": None,
                    }
                ],
            }
        )
        mid = len(arguments) // 2
        for piece in (arguments[:mid], arguments[mid:]):
            self._openai_sse(
                {
                    "choices": [
                        {
                            "index": 0,
                            "delta": {
                                "tool_calls": [
                                    {
                                        "index": 0,
                                        "function": {"arguments": piece},
                                    }
                                ]
                            },
                            "finish_reason": None,
                        }
                    ]
                }
            )
        self._openai_sse(
            {
                "choices": [
                    {
                        "index": 0,
                        "delta": {},
                        "finish_reason": "tool_calls",
                    }
                ]
            }
        )
        self._openai_sse(
            {
                "choices": [],
                "usage": {
                    "prompt_tokens": 100,
                    "completion_tokens": 50,
                    "total_tokens": 150,
                },
            }
        )
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()

    def _openai_text(self, text: str) -> None:
        self._start_sse()
        self._openai_sse(
            {
                "choices": [
                    {
                        "index": 0,
                        "delta": {
                            "role": "assistant",
                            "reasoning_content": "Mock reasoning for final answer.",
                        },
                        "finish_reason": None,
                    }
                ]
            }
        )
        pieces = [text[: len(text) // 2], text[len(text) // 2 :]]
        for piece in pieces:
            self._openai_sse(
                {
                    "choices": [
                        {
                            "index": 0,
                            "delta": {"role": "assistant", "content": piece},
                            "finish_reason": None,
                        }
                    ]
                }
            )
        self._openai_sse(
            {
                "choices": [
                    {
                        "index": 0,
                        "delta": {},
                        "finish_reason": "stop",
                    }
                ]
            }
        )
        self._openai_sse(
            {
                "choices": [],
                "usage": {
                    "prompt_tokens": 100,
                    "completion_tokens": 50,
                    "total_tokens": 150,
                },
            }
        )
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()

    def _anthropic(self, body: dict[str, Any]) -> None:
        result = tool_result_text(body, anthropic=True)
        if result is not None:
            self._anthropic_text(tool_result_response_text(result))
            return

        text = latest_user_text(body, anthropic=True)
        if "http error" in text.lower():
            self._send(401, {"error": {"message": "mock unauthorized"}})
            return
        self._start_sse()
        tool_name, tool_input = self._mock_tool(text)
        arguments = json.dumps(tool_input)
        self._anthropic_sse(
            "message_start",
            {
                "type": "message_start",
                "message": {
                    "id": "msg_mock",
                    "type": "message",
                    "role": "assistant",
                    "content": [],
                    "model": body.get("model", "mock"),
                    "stop_reason": None,
                    "usage": {"input_tokens": 10, "output_tokens": 0},
                },
            },
        )
        self._anthropic_sse(
            "content_block_start",
            {
                "type": "content_block_start",
                "index": 1,
                "content_block": {"type": "thinking", "thinking": ""},
            },
        )
        self._anthropic_sse(
            "content_block_delta",
            {
                "type": "content_block_delta",
                "index": 1,
                "delta": {
                    "type": "thinking_delta",
                    "thinking": "Mock Anthropic thinking about the tool call.",
                },
            },
        )
        self._anthropic_sse(
            "content_block_stop",
            {"type": "content_block_stop", "index": 1},
        )
        self._anthropic_sse(
            "content_block_start",
            {
                "type": "content_block_start",
                "index": 0,
                "content_block": {
                    "type": "tool_use",
                    "id": "toolu_mock_1",
                    "name": tool_name,
                    "input": {},
                },
            },
        )
        mid = len(arguments) // 2
        for piece in (arguments[:mid], arguments[mid:]):
            self._anthropic_sse(
                "content_block_delta",
                {
                    "type": "content_block_delta",
                    "index": 0,
                    "delta": {
                        "type": "input_json_delta",
                        "partial_json": piece,
                    },
                },
            )
        self._anthropic_sse(
            "content_block_stop",
            {"type": "content_block_stop", "index": 0},
        )
        self._anthropic_sse(
            "message_delta",
            {
                "type": "message_delta",
                "delta": {"stop_reason": "tool_use"},
                "usage": {"output_tokens": 5},
            },
        )
        self._anthropic_sse("message_stop", {"type": "message_stop"})

    def _anthropic_text(self, text: str) -> None:
        self._start_sse()
        self._anthropic_sse(
            "message_start",
            {
                "type": "message_start",
                "message": {
                    "id": "msg_mock",
                    "type": "message",
                    "role": "assistant",
                    "content": [],
                    "model": "mock",
                    "stop_reason": None,
                    "usage": {"input_tokens": 10, "output_tokens": 0},
                },
            },
        )
        self._anthropic_sse(
            "content_block_start",
            {
                "type": "content_block_start",
                "index": 1,
                "content_block": {"type": "thinking", "thinking": ""},
            },
        )
        self._anthropic_sse(
            "content_block_delta",
            {
                "type": "content_block_delta",
                "index": 1,
                "delta": {
                    "type": "thinking_delta",
                    "thinking": "Mock Anthropic reasoning for final answer.",
                },
            },
        )
        self._anthropic_sse(
            "content_block_stop",
            {"type": "content_block_stop", "index": 1},
        )
        self._anthropic_sse(
            "content_block_start",
            {
                "type": "content_block_start",
                "index": 0,
                "content_block": {"type": "text", "text": ""},
            },
        )
        mid = len(text) // 2
        for piece in (text[:mid], text[mid:]):
            self._anthropic_sse(
                "content_block_delta",
                {
                    "type": "content_block_delta",
                    "index": 0,
                    "delta": {"type": "text_delta", "text": piece},
                },
            )
        self._anthropic_sse(
            "content_block_stop",
            {"type": "content_block_stop", "index": 0},
        )
        self._anthropic_sse(
            "message_delta",
            {
                "type": "message_delta",
                "delta": {"stop_reason": "end_turn"},
                "usage": {"output_tokens": 5},
            },
        )
        self._anthropic_sse("message_stop", {"type": "message_stop"})


class MockServer:
    def __init__(self) -> None:
        self.state = MockState()
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.httpd.state = self.state  # type: ignore[attr-defined]
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)

    @property
    def port(self) -> int:
        return int(self.httpd.server_address[1])

    def __enter__(self) -> "MockServer":
        self.thread.start()
        return self

    def __exit__(self, *args: Any) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join(timeout=5)

    def clear(self) -> None:
        with self.state.lock:
            self.state.requests.clear()
            self.state.slow_requests = 0
            self.state.release_payload = None
            self.state.release_asset = b""
            self.state.release_delay = 0.0

    @property
    def requests(self) -> list[dict[str, Any]]:
        with self.state.lock:
            return list(self.state.requests)


if __name__ == "__main__":
    with MockServer() as server:
        print(f"http://127.0.0.1:{server.port}")
        try:
            server.thread.join()
        except KeyboardInterrupt:
            pass
