#!/usr/bin/env python3
"""End-to-end tests for Common Harness against local SSE mocks."""

from __future__ import annotations

import json
import os
import stat
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from shutil import which as which_executable
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

if os.name == "posix":
    import fcntl
    import pty
    import select
    import shutil
    import signal
    import struct
    import termios
else:
    fcntl = pty = select = shutil = signal = struct = termios = None
from typing import Any

from mock_server import FILE_BODY, TOOL_FILE, MockServer

ROOT = Path(__file__).resolve().parent.parent
FAILURES = 0
RELEASE_NAME = "Common Harness v0.0.5-patch5 - TALOS"


def check(condition: bool, label: str, details: str = "") -> None:
    global FAILURES
    if condition:
        print(f"ok   {label}")
    else:
        FAILURES += 1
        print(f"FAIL {label}")
        if details:
            print(details)


def base_env(env_remove: tuple[str, ...] = ()) -> dict[str, str]:
    env = os.environ.copy()
    env["NO_COLOR"] = "1"
    env["MOCK_KEY"] = "test-key"
    env["COMMON_HARNESS_NO_UPDATE_CHECK"] = "1"
    for name in env_remove:
        env.pop(name, None)
    return env


def run_harness(
    settings: Path,
    provider: str,
    *,
    prompt: str | None,
    cwd: Path,
    env_remove: tuple[str, ...] = (),
    env_add: dict[str, str] | None = None,
    stdin: str | None = None,
) -> subprocess.CompletedProcess[str]:
    args = [
        "sbcl",
        "--script",
        str(ROOT / "run.lisp"),
        "--settings",
        str(settings),
        "--provider",
        provider,
    ]
    if prompt is not None:
        args.extend(["--prompt", prompt])
    env = base_env(env_remove)
    if env_add:
        env.update(env_add)
    return subprocess.run(
        args,
        cwd=cwd,
        env=env,
        input=stdin,
        text=True,
        capture_output=True,
        timeout=120,
    )


def run_cli(*args: str, cwd: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["sbcl", "--script", str(ROOT / "run.lisp"), *args],
        cwd=cwd,
        env=base_env(),
        text=True,
        capture_output=True,
        timeout=120,
    )


class PtySession:
    def __init__(
        self,
        settings_path: Path,
        provider: str,
        cwd: Path,
        *,
        rows: int = 30,
        cols: int = 110,
        env_add: dict[str, str] | None = None,
    ) -> None:
        self.settings_path = settings_path
        self.provider = provider
        self.cwd = cwd
        self.rows = rows
        self.cols = cols
        self.env_add = env_add or {}
        self.pid = 0
        self.fd = -1
        self.output = bytearray()

    def __enter__(self) -> "PtySession":
        if os.name != "posix":
            raise RuntimeError("PTY tests require POSIX")
        sbcl = shutil.which("sbcl") or "sbcl"
        env = base_env()
        env["TERM"] = "xterm-256color"
        env["LINES"] = str(self.rows)
        env["COLUMNS"] = str(self.cols)
        env.update(self.env_add)
        pid, fd = pty.fork()
        if pid == 0:
            os.chdir(self.cwd)
            os.execve(
                sbcl,
                [
                    sbcl,
                    "--script",
                    str(ROOT / "run.lisp"),
                    "--settings",
                    str(self.settings_path),
                    "--provider",
                    self.provider,
                ],
                env,
            )
        self.pid = pid
        self.fd = fd
        fcntl.ioctl(
            fd, termios.TIOCSWINSZ, struct.pack("HHHH", self.rows, self.cols, 0, 0)
        )
        return self

    def read_until(self, predicate, timeout: float = 15.0) -> bool:
        deadline = time.time() + timeout
        while time.time() < deadline:
            ready, _, _ = select.select([self.fd], [], [], 0.05)
            if ready:
                try:
                    chunk = os.read(self.fd, 65536)
                except OSError:
                    return False
                if not chunk:
                    return False
                self.output.extend(chunk)
                if predicate(bytes(self.output)):
                    return True
        return False

    def send(self, data: bytes) -> None:
        os.write(self.fd, data)

    def text(self) -> str:
        return bytes(self.output).decode("utf-8", "ignore")

    def wait_exit(self, timeout: float = 5.0) -> tuple[bool, int | None]:
        deadline = time.time() + timeout
        while time.time() < deadline:
            waited, status = os.waitpid(self.pid, os.WNOHANG)
            if waited == self.pid:
                self.pid = 0
                return True, status
            self.read_until(lambda data: False, timeout=0.05)
        return False, None

    def __exit__(self, *args: Any) -> None:
        try:
            os.close(self.fd)
        except OSError:
            pass
        if self.pid:
            try:
                os.kill(self.pid, signal.SIGKILL)
            except OSError:
                pass
            try:
                os.waitpid(self.pid, 0)
            except OSError:
                pass


def write_skill(skills: Path) -> None:
    directory = skills / "demo"
    directory.mkdir(parents=True, exist_ok=True)
    (directory / "SKILL.md").write_text(
        """---
name: demo
description: Demo skill for integration tests.
---
# Demo instructions

Use SECRET_SKILL_TOKEN when the harness asks.
""",
        encoding="utf-8",
    )


def settings_document(port: int, skills: Path) -> dict[str, Any]:
    return {
        "provider": "openai",
        "identity": {"user": "Celin", "assistant": "Nova"},
        "agent": {
            "name": "expert",
            "thinking": "high",
            "context_length": 64000,
            "max_steps": 6,
            "max_tokens": 2048,
        },
        "permissions": "allow",
        "tools": {"timeout_seconds": 10, "max_output_chars": 20000},
        "skills_dirs": [str(skills)],
        "providers": {
            "openai": {
                "base_url": f"http://127.0.0.1:{port}/v1",
                "api_key_env": "MOCK_KEY",
                "model": "mock-openai",
                "pricing": {"input": 1, "output": 2},
            },
            "claude": {
                "base_url": f"http://127.0.0.1:{port}",
                "api_key_env": "MOCK_KEY",
                "model": "mock-claude",
                "pricing": {"input": 3, "output": 15},
            },
        },
    }


def write_settings(path: Path, document: dict[str, Any]) -> None:
    path.write_text(json.dumps(document, indent=2), encoding="utf-8")


def version_and_help_test(root: Path) -> None:
    print("\n-- Version, help, and provider catalog --")
    version = run_cli("--version", cwd=root)
    check(version.returncode == 0, "version exits zero", version.stderr)
    check(version.stdout.strip() == RELEASE_NAME,
          "release name replaces lisp-agent version", version.stdout)
    check("lisp-agent" not in version.stdout.lower(), "no legacy name in version")

    help_result = run_cli("--help", cwd=root)
    check(help_result.returncode == 0, "help exits zero", help_result.stderr)
    check(RELEASE_NAME in help_result.stdout, "release name in help")
    check("Usage: cm [options]" in help_result.stdout, "help uses cm command")
    check("sbcl --script" not in help_result.stdout,
          "help omits sbcl usage line", help_result.stdout)
    check("Usage: common-harness" not in help_result.stdout,
          "help omits old common-harness usage line", help_result.stdout)
    for provider in ("ollama", "lm-studio", "kimi-cn", "minimax", "qwen",
                     "zai", "xai", "nvidia", "openrouter", "vercel",
                     "google", "opencode"):
        check(provider in help_result.stdout, f"provider {provider} listed in help")


def openai_test(server: MockServer, root: Path) -> None:
    print("\n-- OpenAI-compatible tool loop --")
    work = root / "openai-work"
    work.mkdir()
    server.clear()
    result = run_harness(
        root / "settings.json", "openai", prompt="write the file", cwd=work
    )
    check(result.returncode == 0, "exits zero", result.stderr)
    check("Celin ❯ write the file" in result.stdout, "user identity header")
    check(
        "Nova · openai/mock-openai" in result.stdout,
        "assistant identity and model header",
        result.stdout,
    )
    check("FILE_OK ✓" in result.stdout, "final assistant text streamed as UTF-8")
    target = work / TOOL_FILE
    check(target.exists(), "write_file tool created file", result.stdout)
    if target.exists():
        check(target.read_text(encoding="utf-8") == FILE_BODY, "tool wrote exact bytes")
    check("--- /dev/null" in result.stdout,
          "write_file diff displays new-file header", result.stdout)
    check("+hello from mock" in result.stdout,
          "write_file diff displays inserted content", result.stdout)

    requests = server.requests
    check(len(requests) == 2, f"two model calls (got {len(requests)})")
    if len(requests) == 2:
        first, second = requests
        check(first["path"].endswith("/chat/completions"), "OpenAI endpoint path")
        check(first["authorization"], "Bearer/x-api-key header present")
        first_messages = first["body"].get("messages", [])
        system = first_messages[0] if first_messages else {}
        check(system.get("role") == "system", "system message sent")
        system_text = str(system.get("content", ""))
        check("Nova" in system_text and "Celin" in system_text,
              "identity labels in system prompt")
        check("expert agent" in system_text, "active agent role in system prompt")
        check(first["body"].get("reasoning_effort") == "high",
              "custom thinking sent as reasoning_effort", json.dumps(first["body"]))
        check(first["body"].get("stream_options", {}).get("include_usage") is True,
              "stream usage requested for cost tracking", json.dumps(first["body"]))
        tools = first["body"].get("tools", [])
        tool_names = [entry.get("function", {}).get("name") for entry in tools]
        check("write_file" in tool_names and "skill" in tool_names,
              "tool schemas sent")
        tool_messages = [
            message for message in second["body"].get("messages", [])
            if message.get("role") == "tool"
        ]
        check(bool(tool_messages), "tool result sent back to model")
        if tool_messages:
            check("Wrote" in str(tool_messages[-1].get("content", "")),
                  "tool result contains harness confirmation")


def skill_test(server: MockServer, root: Path) -> None:
    print("\n-- Skill tool loop --")
    work = root / "skill-work"
    work.mkdir()
    server.clear()
    result = run_harness(
        root / "settings.json", "openai", prompt="use the demo skill", cwd=work
    )
    check(result.returncode == 0, "exits zero", result.stderr)
    check("SKILL_TOOL_OK" in result.stdout, "skill-driven final answer")
    requests = server.requests
    check(len(requests) == 2, f"two model calls (got {len(requests)})")
    if len(requests) == 2:
        first_tool = requests[0]["body"]["messages"][-1]
        check(first_tool.get("role") == "user", "skill prompt sent as user message")
        tool_messages = [
            message for message in requests[1]["body"].get("messages", [])
            if message.get("role") == "tool"
        ]
        check(bool(tool_messages), "skill result sent back to model")
        if tool_messages:
            content = str(tool_messages[-1].get("content", ""))
            check("SECRET_SKILL_TOKEN" in content, "full SKILL.md loaded")
            check("Demo instructions" in content, "skill body delivered")
        system_text = str(requests[0]["body"]["messages"][0].get("content", ""))
        check("demo: Demo skill for integration tests." in system_text,
              "skill index in system prompt")


def anthropic_test(server: MockServer, root: Path) -> None:
    print("\n-- Anthropic Messages tool loop --")
    work = root / "claude-work"
    work.mkdir()
    server.clear()
    result = run_harness(
        root / "settings.json", "claude", prompt="write the file", cwd=work
    )
    check(result.returncode == 0, "exits zero", result.stderr)
    check(
        "Nova · claude/mock-claude" in result.stdout,
        "assistant header uses claude provider",
        result.stdout,
    )
    check("FILE_OK" in result.stdout, "Anthropic text streamed")
    target = work / TOOL_FILE
    check(target.exists(), "Anthropic tool created file", result.stdout)

    requests = server.requests
    check(len(requests) == 2, f"two Anthropic calls (got {len(requests)})")
    if len(requests) == 2:
        first, second = requests
        check(first["path"].endswith("/v1/messages"), "Anthropic endpoint path")
        check(first["authorization"], "x-api-key header present")
        system_text = str(first["body"].get("system", ""))
        check("Nova" in system_text and "Celin" in system_text,
              "identity labels in Anthropic system prompt")
        thinking = first["body"].get("thinking", {})
        check(thinking.get("type") == "enabled", "Anthropic extended thinking sent",
              json.dumps(first["body"]))
        check(1024 <= int(thinking.get("budget_tokens", 0)) < 2048,
              "Anthropic thinking budget below max_tokens", json.dumps(thinking))
        messages = first["body"].get("messages", [])
        check(bool(messages) and messages[0].get("role") == "user",
              "Anthropic user message present")
        content = messages[0].get("content") if messages else None
        check(isinstance(content, str), "first Anthropic user content is text")
        tools = first["body"].get("tools", [])
        check(bool(tools) and all("input_schema" in tool for tool in tools),
              "Anthropic tool schemas use input_schema")
        last_message = second["body"]["messages"][-1]
        blocks = last_message.get("content")
        check(isinstance(blocks, list), "tool result grouped into user content blocks")
        if isinstance(blocks, list):
            results = [block for block in blocks if block.get("type") == "tool_result"]
            check(bool(results), "tool_result block sent")
            if results:
                check(results[0].get("tool_use_id") == "toolu_mock_1",
                      "tool_use_id preserved")


def http_error_test(server: MockServer, root: Path) -> None:
    print("\n-- HTTP error body --")
    work = root / "http-error-work"
    work.mkdir()
    server.clear()
    result = run_harness(
        root / "settings.json", "openai", prompt="http error", cwd=work
    )
    check(result.returncode == 1, "HTTP error exits one")
    check("HTTP 401" in result.stderr, "reports HTTP status", result.stderr)
    check("mock unauthorized" in result.stderr, "renders provider error message",
          result.stderr)
    check("Celin ❯ http error" in result.stdout, "user header printed before HTTP")
    check(len(server.requests) == 1, "single failed request")


def identity_test(server: MockServer, root: Path) -> None:
    print("\n-- Identity slash commands and persistence --")
    settings_path = root / "identity-settings.json"
    write_settings(settings_path, settings_document(server.port, root / "skills"))
    work = root / "identity-work"
    work.mkdir()
    server.clear()
    stdin = (
        "/identity user Ada Lovelace\n"
        "/identity assistant HAL\n"
        "write the file\n"
        "/settings\n"
        "/wq\n"
    )
    result = run_harness(
        settings_path, "openai", prompt=None, cwd=work, stdin=stdin
    )
    check(result.returncode == 0, "interactive mode exits zero", result.stderr)
    check("Ada Lovelace" in result.stdout and "HAL" in result.stdout,
          "new labels shown in REPL", result.stdout)
    check("Ada Lovelace ❯ " in result.stdout,
          "runtime user prompt label", result.stdout)
    check("Ada Lovelace ❯ write the file" in result.stdout,
          "runtime user message header", result.stdout)
    check("HAL · openai/mock-openai" in result.stdout,
          "runtime assistant label on header", result.stdout)
    check((work / TOOL_FILE).exists(), "interactive turn used the agent loop")
    requests = server.requests
    check(len(requests) == 2, "runtime identity turn made two model calls")
    if requests:
        system_text = str(requests[0]["body"]["messages"][0].get("content", ""))
        check("Ada Lovelace" in system_text and "HAL" in system_text,
              "identity change rebuilt the system prompt", system_text)
    check("identity: Ada Lovelace (user) / HAL (assistant)" in result.stdout,
          "/settings shows persisted identity", result.stdout)
    saved = json.loads(settings_path.read_text(encoding="utf-8"))
    check(saved.get("identity") == {"user": "Ada Lovelace", "assistant": "HAL"},
          "identity persisted to settings JSON", json.dumps(saved))

    prompt_work = root / "identity-prompt-work"
    prompt_work.mkdir()
    prompt_result = run_harness(
        settings_path, "openai", prompt="write the file", cwd=prompt_work
    )
    check(prompt_result.returncode == 0, "reloaded identity run exits zero",
          prompt_result.stderr)
    check("Ada Lovelace ❯ write the file" in prompt_result.stdout,
          "persisted user label on non-interactive header", prompt_result.stdout)
    check("HAL · openai/mock-openai" in prompt_result.stdout,
          "persisted assistant label on header", prompt_result.stdout)


def banner_and_commands_test(server: MockServer, root: Path) -> None:
    print("\n-- Banner and case-insensitive slash commands --")
    settings_path = root / "commands-settings.json"
    write_settings(settings_path, settings_document(server.port, root / "skills"))
    work = root / "commands-work"
    work.mkdir()
    stdin = (
        "/SETTINGS\n"
        "/THINKING low\n"
        "/SWITCH planner\n"
        "/CONTEXT 64000\n"
        "/SETTINGS SET max_tokens 4096\n"
        "/PERMISSIONS readonly\n"
        "/SWITCH expert\n"
        "/PERMISSIONS allow\n"
        "/HELP\n"
        "/EXIT\n"
        "/WQ\n"
    )
    result = run_harness(
        settings_path, "openai", prompt=None, cwd=work, stdin=stdin
    )
    check(result.returncode == 0, "interactive /WQ exits zero", result.stderr)
    check(RELEASE_NAME in result.stdout, "TUI shows release name", result.stdout)
    check(f"Workspace: {work.resolve()}".lower() in result.stdout.lower(),
          "TUI shows Workspace line", result.stdout)
    check("Model: openai/mock-openai in expert with high thinking" in result.stdout,
          "TUI shows Model line with agent and thinking", result.stdout)
    check("2 skills loaded" in result.stdout, "TUI shows skills line", result.stdout)
    check("I am Common Harness" not in result.stdout,
          "TUI hides skill0 instructions", result.stdout)
    check("/help commands · Tab completes · Shift+Tab agent · Ctrl+E expand · /wq quit" in result.stdout,
          "TUI shows updated help hint", result.stdout)
    check("Esc interrupts" not in result.stdout and "F5 retries" not in result.stdout,
          "TUI hint omits Esc/F5", result.stdout)
    check("/restart" in result.stdout, "/help lists restart", result.stdout)
    check("lisp-agent" not in result.stdout.lower(),
          "TUI no longer shows lisp-agent", result.stdout)
    check("Model: openai/mock-openai in expert with low thinking" in result.stdout,
          "/THINKING updates model line and persists", result.stdout)
    check("Switched agent to planner." in result.stdout
          and "in planner with low thinking" in result.stdout,
          "/SWITCH changes built-in agent", result.stdout)
    check("Context length: 64000 tokens" in result.stdout,
          "/CONTEXT updates context length", result.stdout)
    check("Max tokens: 4096" in result.stdout,
          "/SETTINGS SET updates and persists settings", result.stdout)
    check("Permissions: readonly" in result.stdout,
          "/PERMISSIONS updates permission mode", result.stdout)
    check("Unknown command /EXIT" in result.stdout,
          "/EXIT is no longer an exit command", result.stdout)
    saved = json.loads(settings_path.read_text(encoding="utf-8"))
    check(saved.get("agent", {}).get("thinking") == "low",
          "thinking persisted to settings", json.dumps(saved))
    check(saved.get("agent", {}).get("context_length") == 64000,
          "context length persisted to settings", json.dumps(saved))
    check(saved.get("agent", {}).get("max_tokens") == 4096,
          "max_tokens persisted by /settings set", json.dumps(saved))
    check(saved.get("agent", {}).get("name") == "expert",
          "selected agent persisted to settings", json.dumps(saved))
    check(saved.get("permissions") == "allow",
          "permissions persisted to settings", json.dumps(saved))


def provider_models_test(server: MockServer, root: Path) -> None:
    print("\n-- Provider listing and model selection --")
    settings_path = root / "models-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "models-credentials.json")
    document["sessions_dir"] = str(root / "models-sessions")
    write_settings(settings_path, document)
    work = root / "models-work"
    work.mkdir()
    server.clear()
    result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        stdin=(
            "/provider\n"
            "/login openai test-key\n"
            "/model 2\n"
            "/model\n"
            "/provider\n"
            "/wq\n"
        ),
    )
    check(result.returncode == 0, "model selection run exits zero", result.stderr)
    check("(not logged in)" in result.stdout,
          "unauthenticated providers show login state", result.stdout)
    check("kimi-k3.1-pro" not in result.stdout,
          "unauthenticated provider model is hidden", result.stdout)
    check("Models for OpenAI (openai):" in result.stdout,
          "login lists provider models", result.stdout)
    check("  1. mock-openai" in result.stdout and "  2. mock-alt" in result.stdout,
          "models are indexed", result.stdout)
    check("Selected model mock-alt" in result.stdout,
          "/model INDEX selects indexed model", result.stdout)
    check("Model: openai/mock-alt" in result.stdout,
          "model line reflects selected model", result.stdout)
    saved = json.loads(settings_path.read_text(encoding="utf-8"))
    check(saved.get("model") == "mock-alt",
          "selected model persisted", json.dumps(saved))

    keyless_path = root / "keyless-settings.json"
    keyless_doc = {
        "provider": "ollama",
        "agent": {"name": "expert", "thinking": "high",
                  "context_length": 64000, "max_steps": 4, "max_tokens": 2048},
        "permissions": "allow",
        "credentials_path": str(root / "keyless-credentials.json"),
        "providers": {
            "ollama": {
                "base_url": f"http://127.0.0.1:{server.port}/v1",
                "model": "local-model",
                "api_key_required": False,
            }
        },
    }
    write_settings(keyless_path, keyless_doc)
    keyless_work = root / "keyless-work"
    keyless_work.mkdir()
    keyless = run_harness(
        keyless_path,
        "ollama",
        prompt=None,
        cwd=keyless_work,
        stdin="/login ollama\n/wq\n",
    )
    check(keyless.returncode == 0, "keyless login exits zero", keyless.stderr)
    check("does not require an API key" in keyless.stdout,
          "keyless login skips API key prompt", keyless.stdout)
    check("Models for Ollama (ollama):" in keyless.stdout,
          "keyless login lists models", keyless.stdout)
    check("Selected model mock-openai" in keyless.stdout,
          "keyless login selects indexed model", keyless.stdout)
    check("Fetching Model Index..." in keyless.stdout,
          "keyless login prints fetching notice", keyless.stdout)
    check("MODEL READY." in keyless.stdout,
          "keyless login prints model ready", keyless.stdout)
    check("Fetching Model Index..." in result.stdout,
          "login prints fetching notice", result.stdout)
    check("MODEL READY." in result.stdout,
          "login prints model ready", result.stdout)

    login_only = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        stdin="/login\n/WQ\n",
    )
    check(login_only.returncode == 0, "bare /login exits zero", login_only.stderr)
    check("Providers and login status" in login_only.stdout,
          "bare /login lists provider login status", login_only.stdout)
    check("not logged in" in login_only.stdout or "no API key required" in login_only.stdout,
          "bare /login shows login status", login_only.stdout)
    check("kimi-k3.1-pro" not in login_only.stdout,
          "bare /login does not list unauthenticated models", login_only.stdout)


def bang_command_test(server: MockServer, root: Path) -> None:
    print("\n-- Bang shell commands --")
    settings_path = root / "bang-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "bang-credentials.json")
    document["sessions_dir"] = str(root / "bang-sessions")
    write_settings(settings_path, document)
    work = root / "bang-work"
    work.mkdir()
    server.clear()
    result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        stdin="!echo bang-ok\n!exit 3\n/wq\n",
    )
    check(result.returncode == 0, "bang command run exits zero", result.stderr)
    check("bang-ok" in result.stdout, "! executes local command", result.stdout)
    check("Shell exit code 3" in result.stdout,
          "! reports nonzero exit code", result.stdout)
    check(len(server.requests) == 0,
          "! command does not call the model", result.stdout)

    once = run_harness(
        settings_path,
        "openai",
        prompt="!echo bang-once",
        cwd=work,
    )
    check(once.returncode == 0, "non-interactive bang exits zero", once.stderr)
    check("bang-once" in once.stdout,
          "non-interactive ! executes local command", once.stdout)
    check(len(server.requests) == 0,
          "non-interactive ! does not call the model")

    nested = work / "nested"
    nested.mkdir()
    server.clear()
    cd_result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        stdin="!cd nested\n/settings show\n!cd .. && echo cd-chain-ok\n/wq\n",
    )
    check(cd_result.returncode == 0, "!cd run exits zero", cd_result.stderr)
    check("cd-chain-ok" in cd_result.stdout,
          "!cd chain runs the remaining command", cd_result.stdout)
    workspace_lines = [
        line.strip() for line in cd_result.stdout.splitlines()
        if line.strip().startswith("Workspace:")
    ]
    check(any(line.rstrip("\\/").lower().endswith("nested")
              for line in workspace_lines),
          "!cd updates the Workspace directory", cd_result.stdout)
    check("    Directory:" not in cd_result.stdout
          and "Path\n----" not in cd_result.stdout,
          "!cd does not print shell directory listings", cd_result.stdout)

    server.clear()
    format_result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        stdin="!ls\n/wq\n",
    )
    check(format_result.returncode == 0, "!ls run exits zero",
          format_result.stderr)
    check("\n\n\n" not in format_result.stdout,
          "! shell output has no doubled blank lines", format_result.stdout)
    check(not any(line.endswith(" ") for line in format_result.stdout.splitlines()),
          "! shell output has no trailing spaces", format_result.stdout)


def fullscreen_tui_test(server: MockServer, root: Path) -> None:
    print("\n-- Fullscreen TUI, status bar, and completion --")
    if os.name != "posix":
        print("ok   fullscreen PTY test skipped on non-POSIX host")
        return
    settings_path = root / "fullscreen-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "fullscreen-credentials.json")
    document["sessions_dir"] = str(root / "fullscreen-sessions")
    write_settings(settings_path, document)
    work = root / "fullscreen-work"
    work.mkdir()
    server.clear()
    sbcl = shutil.which("sbcl") or "sbcl"
    env = base_env()
    env["TERM"] = "xterm-256color"
    env["LINES"] = "24"
    env["COLUMNS"] = "100"
    shell_bin = root / "fullscreen-bin"
    shell_bin.mkdir()
    shell_script = shell_bin / "ch-shell-demo"
    shell_script.write_text("#!/bin/sh\necho BANG_PTY_OK\n", encoding="utf-8")
    shell_script.chmod(0o755)
    env["PATH"] = f"{shell_bin}{os.pathsep}{env.get('PATH', '')}"
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(work)
        os.execve(
            sbcl,
            [
                sbcl,
                "--script",
                str(ROOT / "run.lisp"),
                "--settings",
                str(settings_path),
                "--provider",
                "openai",
            ],
            env,
        )
    output = bytearray()
    try:
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 100, 0, 0))

        def read_until(predicate, timeout: float = 15.0) -> bool:
            deadline = time.time() + timeout
            while time.time() < deadline:
                ready, _, _ = select.select([fd], [], [], 0.05)
                if ready:
                    try:
                        chunk = os.read(fd, 65536)
                    except OSError:
                        return False
                    if not chunk:
                        return False
                    output.extend(chunk)
                    if predicate(output):
                        return True
            return False

        def send(data: bytes) -> None:
            os.write(fd, data)

        def decoded() -> str:
            return output.decode("utf-8", "ignore")

        started = read_until(
            lambda data: b"openai/mock-openai" in data
            and b"/64K" in data
            and b"\x1b[?25h\x1b[22;" in data
        )
        check(started, "fullscreen TUI renders status line", decoded()[-600:])
        check(b"\x1b[?1049h" in output, "enters alternate screen")
        check(b"\x1b[?1000h\x1b[?1002h\x1b[?1006h\x1b[?2004h" in output,
              "enables mouse selection and bracketed paste reporting")
        status = decoded()
        check("openai/mock-openai • high • standard" in status,
              "status shows provider/model/thinking/speed")
        check("/64K $0.000000" in status,
              "status shows compact context and cost")
        check(b"\x1b[?25h\x1b[22;" in output,
              "cursor is placed on the input row (height - 2)")
        check("2 skills loaded" in status, "banner shows skills line")
        check("I am Common Harness" not in status,
              "banner hides skill0 content")
        check("/help commands · Tab completes · Shift+Tab agent · Ctrl+E expand · /wq quit" in status,
              "banner help hint uses updated text")
        check("Esc interrupts" not in status and "F5 retries" not in status,
              "banner omits Esc/F5 hints")
        check(b"\x1b]2;>_ Common Harness\x07" in output,
              "sets idle terminal title")

        send(b"write the file\n")
        completed = read_until(
            lambda data: b"FILE_OK" in data and b"$0.000400" in data,
            timeout=20.0,
        )
        check(completed, "fullscreen turn completes and updates cost", decoded()[-800:])
        check((work / TOOL_FILE).exists(), "fullscreen turn executed the tool")
        check(b"\x1b]2;>_Common Harness | Initiate Agent Session..." in output,
              "running turn updates terminal title")
        check(b"\x1b]2;>_Common Harness | Mission Accomplished." in output,
              "finished turn sets Mission Accomplished title")

        send(b"/se")
        completion_shown = read_until(
            lambda data: b"/settings" in data and b"/session" in data,
            timeout=5.0,
        )
        check(completion_shown, "typing /se shows matching commands", decoded()[-800:])
        send(b"\t")
        tab_completed = read_until(
            lambda data: b"/settings" in data,
            timeout=3.0,
        )
        check(tab_completed, "Tab applies slash completion")
        send(b"\x15/login openai test-key\n")
        choices_shown = read_until(
            lambda data: b"Select model index" in data,
            timeout=8.0,
        )
        check(choices_shown, "login prompts for indexed model choice", decoded()[-800:])
        check("1. mock-openai" in decoded() and "2. mock-alt" in decoded(),
              "login shows indexed model choices")
        send(b"2\n")
        thinking_shown = read_until(
            lambda data: b"Select thinking level" in data
            and b"low" in data and b"high" in data and b"max" in data,
            timeout=5.0,
        )
        check(thinking_shown, "login prompts for thinking level",
              decoded()[-800:])
        send(b"3\n")
        speed_shown = read_until(
            lambda data: b"Select compute speed" in data
            and b"standard" in data and b"fast" in data and b"ultrafast" in data,
            timeout=5.0,
        )
        check(speed_shown, "login prompts for compute speed", decoded()[-800:])
        send(b"2\n")
        selected = read_until(
            lambda data: b"Selected model mock-alt" in data
            and b"MODEL READY." in data
            and "openai/mock-alt • max • fast".encode("utf-8") in data,
            timeout=5.0,
        )
        check(selected, "interactive login selections update status",
              decoded()[-800:])
        check("Thinking level: max." in decoded(),
              "fullscreen login prints thinking selection")
        check("Compute speed: fast." in decoded(),
              "fullscreen login prints speed selection")
        saved = json.loads(settings_path.read_text(encoding="utf-8"))
        check(saved.get("model") == "mock-alt", "fullscreen login selected model persisted")
        check(saved.get("agent", {}).get("thinking") == "max",
              "fullscreen login thinking persisted", json.dumps(saved))
        check(saved.get("fast_mode") is True and saved.get("ultrafast_mode") is False,
              "fullscreen login compute speed persisted", json.dumps(saved))
        check("Fetching Model Index..." in decoded(),
              "fullscreen login prints fetching notice")
        check("MODEL READY." in decoded(),
              "fullscreen login prints model ready")
        requests_before_bang = len(server.requests)
        send(b"!ch-sh")
        shell_suggestion = read_until(
            lambda data: b"!ch-shell-demo" in data,
            timeout=5.0,
        )
        check(shell_suggestion, "typing ! shows shell command completion",
              decoded()[-600:])
        send(b"\t")
        shell_completed = read_until(
            lambda data: b"!ch-shell-demo " in data,
            timeout=3.0,
        )
        check(shell_completed, "Tab completes shell command")
        send(b"\n")
        shell_executed = read_until(
            lambda data: b"BANG_PTY_OK" in data,
            timeout=5.0,
        )
        check(shell_executed, "! executes shell command in fullscreen",
              decoded()[-600:])
        check(len(server.requests) == requests_before_bang,
              "! command does not call the model")
        send(b"/wq\n")
        exited = False
        status_code = None
        deadline = time.time() + 5.0
        while time.time() < deadline:
            waited, status_code = os.waitpid(pid, os.WNOHANG)
            if waited == pid:
                exited = True
                break
            time.sleep(0.05)
            read_until(lambda data: False, timeout=0.05)
        check(exited, "/wq exits fullscreen session")
        if exited and status_code is not None:
            check(os.WIFEXITED(status_code) and os.WEXITSTATUS(status_code) == 0,
                  "fullscreen session exits zero", f"status={status_code}")
        check(b"\x1b[?1049l" in output, "leaves alternate screen on exit")
        check(b"\x1b[?2004l\x1b[?1006l\x1b[?1002l\x1b[?1000l" in output,
              "disables mouse selection and bracketed paste on exit")
    finally:
        try:
            os.close(fd)
        except OSError:
            pass
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass
        try:
            os.waitpid(pid, 0)
        except OSError:
            pass


def login_dialog_pty_test(server: MockServer, root: Path) -> None:
    print("\n-- Login Tab completion and dialog flow --")
    if os.name != "posix":
        print("ok   login dialog PTY test skipped on non-POSIX host")
        return
    settings_path = root / "login-dialog-settings.json"
    document = settings_document(server.port, root / "skills")
    credentials_path = root / "login-dialog-credentials.json"
    document["credentials_path"] = str(credentials_path)
    document["sessions_dir"] = str(root / "login-dialog-sessions")
    write_settings(settings_path, document)
    work = root / "login-dialog-work"
    work.mkdir()
    server.clear()
    with PtySession(settings_path, "openai", work, rows=30, cols=100) as session:
        started = session.read_until(lambda data: b"openai/mock-openai" in data)
        check(started, "login dialog test starts", session.text()[-500:])
        session.send(b"/login")
        subcommands = session.read_until(
            lambda data: "openai — provider".encode("utf-8") in data,
            timeout=5.0,
        )
        check(subcommands, "/login shows provider subcommands",
              session.text()[-800:])
        session.send(b"\t")
        selected = session.read_until(
            lambda data: b"/login openai" in data,
            timeout=5.0,
        )
        check(selected, "Tab selects a /login subcommand", session.text()[-800:])
        session.send(b"\n")
        key_dialog = session.read_until(
            lambda data: b"API key for OpenAI (openai)" in data
            and b"Enter confirm" in data,
            timeout=8.0,
        )
        check(key_dialog, "/login opens API key dialog", session.text()[-1200:])
        session.send(b"sk-dialog-key\n")
        choices = session.read_until(
            lambda data: b"Select model index" in data,
            timeout=8.0,
        )
        check(choices, "API key dialog continues to model selection",
              session.text()[-1200:])
        session.send(b"2\n")
        thinking = session.read_until(
            lambda data: b"Select thinking level" in data,
            timeout=5.0,
        )
        check(thinking, "login dialog asks for thinking level",
              session.text()[-800:])
        session.send(b"3\n")
        speed = session.read_until(
            lambda data: b"Select compute speed" in data,
            timeout=5.0,
        )
        check(speed, "login dialog asks for compute speed",
              session.text()[-800:])
        session.send(b"2\n")
        completed = session.read_until(
            lambda data: b"MODEL READY." in data
            and "openai/mock-alt • max • fast".encode("utf-8") in data,
            timeout=8.0,
        )
        check(completed, "login dialogs complete and update status",
              session.text()[-1200:])
        saved = json.loads(settings_path.read_text(encoding="utf-8"))
        check(saved.get("model") == "mock-alt",
              "dialog login persisted model", json.dumps(saved))
        check(saved.get("agent", {}).get("thinking") == "max",
              "dialog login persisted thinking", json.dumps(saved))
        check(saved.get("fast_mode") is True,
              "dialog login persisted speed", json.dumps(saved))
        if credentials_path.exists():
            stored = json.loads(credentials_path.read_text(encoding="utf-8"))
            check(stored.get("providers", {}).get("openai", {}).get("api_key")
                  == "sk-dialog-key",
                  "dialog login stored API key", json.dumps(stored))
        session.read_until(lambda data: False, timeout=0.3)
        server.clear()
        before_turn = len(session.output)
        session.send(b"write the file\n")
        answered = session.read_until(
            lambda data: b"FILE_OK" in bytes(data[before_turn:]),
            timeout=20.0,
        )
        check(answered, "turn after login completes", session.text()[-800:])
        requests = server.requests
        if requests:
            first_request = requests[0]["body"]
            user_messages = [
                message for message in first_request.get("messages", [])
                if message.get("role") == "user"
            ]
            serialized = json.dumps(first_request.get("messages", []))
            check(
                len(user_messages) == 1
                and user_messages[0].get("content") == "write the file",
                "login notices and commands stay out of model context",
                serialized[:1200],
            )
            check(
                "Logged in to" not in serialized
                and "Fetching Model Index" not in serialized
                and "MODEL READY" not in serialized,
                "non-model login notifications excluded from context",
                serialized[:1200],
            )
        session.send(b"/wq\n")
        exited, status = session.wait_exit()
        check(exited, "login dialog PTY session exits")
        if exited and status is not None:
            check(os.WIFEXITED(status) and os.WEXITSTATUS(status) == 0,
                  "login dialog PTY session exits zero")


def capability_tools_test(server: MockServer, root: Path) -> None:
    print("\n-- Model capabilities: search, fetch, parsing, OCR, ASR, TTS --")
    settings_path = root / "capability-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "capability-credentials.json")
    document["sessions_dir"] = str(root / "capability-sessions")
    write_settings(settings_path, document)
    work = root / "capability-work"
    work.mkdir()
    (work / "sample.html").write_text(
        "<html><body><p>HTML BODY TOKEN</p></body></html>", encoding="utf-8"
    )
    (work / "sample.png").write_bytes(b"PNGDATA")
    (work / "sample.wav").write_bytes(b"WAVDATA")
    server.clear()
    script = (
        "/capabilities\n"
        "parse file\n"
        "web fetch\n"
        "web search\n"
        "ocr image\n"
        "transcribe audio\n"
        "text to speech\n"
        "/wq\n"
    )
    result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        env_add={
            "COMMON_HARNESS_SEARCH_URL": f"http://127.0.0.1:{server.port}/search",
        },
        stdin=script,
    )
    check(result.returncode == 0, "capability run exits zero", result.stderr)
    check(
        "capabilities: search, fetch, file-parse, ocr, asr, tts" in result.stdout,
        "/capabilities lists model capabilities",
        result.stdout[-1200:],
    )
    for marker in (
        "PARSE_TOOL_OK", "FETCH_TOOL_OK", "SEARCH_TOOL_OK",
        "OCR_TOOL_OK", "ASR_TOOL_OK", "TTS_TOOL_OK",
    ):
        check(marker in result.stdout, f"{marker} produced", result.stdout[-2000:])
    check((work / "out.mp3").exists()
          and (work / "out.mp3").read_bytes() == b"AUDIO_BYTES",
          "TTS wrote audio bytes to requested path")
    paths = [request["path"] for request in server.requests]
    check(any(path.endswith("/audio/transcriptions") for path in paths),
          "ASR endpoint called", str(paths))
    check(any(path.endswith("/audio/speech") for path in paths),
          "TTS endpoint called", str(paths))
    check(any(isinstance(request["body"], dict)
              and request["body"].get("stream") is False
              for request in server.requests),
          "OCR used non-streaming vision request")
    tool_requests = [
        request for request in server.requests
        if isinstance(request["body"], dict)
        and request["body"].get("stream") is not False
        and "tools" in request["body"]
    ]
    if tool_requests:
        names = [
            entry.get("function", {}).get("name")
            for entry in tool_requests[0]["body"].get("tools", [])
        ]
        for tool_name in ("web_search", "web_fetch", "parse_file",
                          "ocr_image", "transcribe_audio", "text_to_speech"):
            check(tool_name in names, f"{tool_name} advertised to capable model")
    else:
        check(False, "capability tool requests recorded")


def auth_test(server: MockServer, root: Path) -> None:
    print("\n-- Login and logout --")
    settings_path = root / "auth-settings.json"
    write_settings(settings_path, settings_document(server.port, root / "skills"))
    work = root / "auth-work"
    work.mkdir()
    credentials = root / "credentials.json"
    login = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        stdin="/LOGIN LM-STUDIO test-local-key\n/WQ\n",
    )
    check(login.returncode == 0, "login exits zero", login.stderr)
    check("Logged in to LM Studio" in login.stdout,
          "login confirmation printed", login.stdout)
    check(credentials.exists(), "credentials file created")
    if credentials.exists():
        if os.name != "nt":
            check(stat.S_IMODE(credentials.stat().st_mode) == 0o600,
                  "credentials file is private")
        stored = json.loads(credentials.read_text(encoding="utf-8"))
        check(stored.get("providers", {}).get("lm-studio", {}).get("api_key")
              == "test-local-key",
              "API key stored in credentials file", json.dumps(stored))
    logout = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        stdin="/LOGOUT LM-STUDIO\n/WQ\n",
    )
    check(logout.returncode == 0, "logout exits zero", logout.stderr)
    check("Logged out of LM Studio" in logout.stdout,
          "logout confirmation printed", logout.stdout)
    if credentials.exists():
        check("test-local-key" not in credentials.read_text(encoding="utf-8"),
              "logout removes API key from credentials file")


def permissions_test(server: MockServer, root: Path) -> None:
    print("\n-- Permissions ask mode --")
    settings_path = root / "permissions-settings.json"
    document = settings_document(server.port, root / "skills")
    document["permissions"] = "ask"
    write_settings(settings_path, document)

    allow_work = root / "permissions-allow-work"
    allow_work.mkdir()
    server.clear()
    allow_result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=allow_work,
        stdin="write the file\ny\n/WQ\n",
    )
    check(allow_result.returncode == 0, "confirmed tool exits zero", allow_result.stderr)
    check("Allow write_file" in allow_result.stdout,
          "permission confirmation prompt shown", allow_result.stdout)
    check((allow_work / TOOL_FILE).exists(), "confirmed tool executed")

    deny_work = root / "permissions-deny-work"
    deny_work.mkdir()
    server.clear()
    deny_result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=deny_work,
        stdin="write the file\nn\n/WQ\n",
    )
    check(deny_result.returncode == 0, "denied tool exits zero", deny_result.stderr)
    check("permission denied" in deny_result.stdout.lower(),
          "denial reported as tool failure", deny_result.stdout)
    check(not (deny_work / TOOL_FILE).exists(), "denied tool did not execute")

    prompt_work = root / "permissions-prompt-work"
    prompt_work.mkdir()
    server.clear()
    prompt_result = run_harness(
        settings_path, "openai", prompt="write the file", cwd=prompt_work
    )
    check(prompt_result.returncode == 0, "non-interactive ask run exits zero",
          prompt_result.stderr)
    check("permission denied" in prompt_result.stdout.lower(),
          "non-interactive ask denies mutating tools", prompt_result.stdout)
    check(not (prompt_work / TOOL_FILE).exists(),
          "non-interactive ask did not write file")

    always_work = root / "permissions-always-work"
    always_work.mkdir()
    (always_work / "protected.txt").write_text("keep", encoding="utf-8")
    server.clear()
    always_result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=always_work,
        stdin="sensitive shell\na\nsensitive shell\n/wq\n",
    )
    check(always_result.returncode == 0, "always-allow run exits zero",
          always_result.stderr)
    check(always_result.stdout.count("Allow bash") == 1,
          "always allow applies to later tool calls in the same session",
          always_result.stdout)
    check("permission denied" not in always_result.stdout.lower(),
          "always-allowed shell command was not denied",
          always_result.stdout)
    if os.name == "posix":
        check(not (always_work / "protected.txt").exists(),
              "always-allowed shell command executed")

    reset_work = root / "permissions-reset-work"
    reset_work.mkdir()
    (reset_work / "protected.txt").write_text("keep", encoding="utf-8")
    server.clear()
    reset_result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=reset_work,
        stdin="sensitive shell\na\n/new\nsensitive shell\nn\n/wq\n",
    )
    check(reset_result.returncode == 0, "always-allow reset run exits zero",
          reset_result.stderr)
    check(reset_result.stdout.count("Allow bash") == 2,
          "switching conversation clears always allow",
          reset_result.stdout)
    check("permission denied" in reset_result.stdout.lower(),
          "new conversation asks for permission again", reset_result.stdout)


def session_commands_test(server: MockServer, root: Path) -> None:
    print("\n-- Session commands --")
    settings_path = root / "session-settings.json"
    write_settings(settings_path, settings_document(server.port, root / "skills"))
    work = root / "session-work"
    work.mkdir()
    server.clear()
    result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        stdin="write the file\n/session save integration-demo\n/wq\n",
    )
    check(result.returncode == 0, "session save run exits zero", result.stderr)
    check("Saved session integration-demo" in result.stdout,
          "session save confirmation", result.stdout)
    session_file = root / "sessions" / "integration-demo.json"
    check(session_file.exists(), "session file written")
    if session_file.exists():
        document = json.loads(session_file.read_text(encoding="utf-8"))
        check(document.get("name") == "integration-demo", "session name saved")
        check(len(document.get("messages", [])) == 4,
              "session contains full turn", json.dumps(document))

    server.clear()
    load_result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        stdin="/session load integration-demo\n/session\n/sessions\n/session delete integration-demo\n/wq\n",
    )
    check(load_result.returncode == 0, "session load run exits zero",
          load_result.stderr)
    check("Loaded session integration-demo (4 messages)" in load_result.stdout,
          "session loaded", load_result.stdout)
    check("integration-demo" in load_result.stdout,
          "session listed", load_result.stdout)
    check("Current session: integration-demo" in load_result.stdout,
          "bare /session shows current session", load_result.stdout)
    check("Sessions (" in load_result.stdout,
          "bare /session lists historical conversations", load_result.stdout)
    check(not session_file.exists(), "session deleted")

    server.clear()
    auto_work = root / "session-auto-work"
    auto_work.mkdir()
    auto_result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=auto_work,
        stdin="/session new auto-demo\nwrite the file\n/session rename auto-renamed\n/session delete auto-renamed\n/wq\n",
    )
    check(auto_result.returncode == 0, "named session run exits zero",
          auto_result.stderr)
    check("Started new session auto-demo" in auto_result.stdout,
          "/session new names session", auto_result.stdout)
    check("Renamed session auto-demo to auto-renamed" in auto_result.stdout,
          "/session rename renames session", auto_result.stdout)
    check("Deleted session auto-renamed" in auto_result.stdout,
          "/session delete removes renamed session", auto_result.stdout)
    check(not (root / "sessions" / "auto-demo.json").exists()
          and not (root / "sessions" / "auto-renamed.json").exists(),
          "auto-saved then renamed and deleted session files")


def session_retention_test(server: MockServer, root: Path) -> None:
    print("\n-- Session retention cleanup --")
    settings_path = root / "retention-settings.json"
    document = settings_document(server.port, root / "skills")
    sessions_dir = root / "retention-sessions"
    document["sessions_dir"] = str(sessions_dir)
    document["session_retention_days"] = 30
    write_settings(settings_path, document)
    sessions_dir.mkdir()
    work = root / "retention-work"
    work.mkdir()
    old_document = {
        "name": "old-session",
        "updated": "2000-01-01 00:00:00",
        "provider": "openai",
        "model": "mock-openai",
        "agent": "expert",
        "thinking": "high",
        "messages": [{"role": "user", "text": "old"}],
    }
    fresh_document = dict(old_document, name="fresh-session",
                          updated=datetime.now().strftime("%Y-%m-%d %H:%M:%S"))
    old_path = sessions_dir / "old-session.json"
    fresh_path = sessions_dir / "fresh-session.json"
    old_path.write_text(json.dumps(old_document), encoding="utf-8")
    fresh_path.write_text(json.dumps(fresh_document), encoding="utf-8")
    server.clear()
    result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        stdin="/session\n/wq\n",
    )
    check(result.returncode == 0, "retention run exits zero", result.stderr)
    check(not old_path.exists(), "expired session auto-deleted at startup",
          result.stdout)
    check(fresh_path.exists(), "fresh session retained", result.stdout)
    check("fresh-session" in result.stdout and "old-session" not in result.stdout,
          "session list reflects retention cleanup", result.stdout)


def skills_commands_test(server: MockServer, root: Path) -> None:
    print("\n-- Skill management commands --")
    settings_path = root / "skills-settings.json"
    write_settings(settings_path, settings_document(server.port, root / "skills"))
    external = root / "external-skill"
    external.mkdir()
    (external / "SKILL.md").write_text(
        """---
name: managed-demo
description: Skill installed through /skills add.
---
# Managed demo
""",
        encoding="utf-8",
    )
    work = root / "skills-work"
    work.mkdir()
    script = (
        f"/skills add {external}\n"
        "/skills\n"
        "/skills remove managed-demo\n"
        "/skills\n"
        "/wq\n"
    )
    result = run_harness(settings_path, "openai", prompt=None, cwd=work, stdin=script)
    check(result.returncode == 0, "skill command run exits zero", result.stderr)
    check("Installed skill managed-demo" in result.stdout,
          "skill installed through command", result.stdout)
    check("Removed skill managed-demo" in result.stdout,
          "skill removed through command", result.stdout)
    check(not (root / "skills" / "managed-demo").exists(),
          "managed skill directory removed")


def missing_key_test(server: MockServer, root: Path) -> None:
    print("\n-- Missing API key error --")
    work = root / "missing-key-work"
    work.mkdir()
    result = run_harness(
        root / "settings.json",
        "openai",
        prompt="hello",
        cwd=work,
        env_remove=("MOCK_KEY",),
    )
    check(result.returncode == 1, "non-interactive failure exits one")
    check("Missing API key" in result.stderr, "clear missing-key message", result.stderr)
    check("Celin ❯ hello" in result.stdout, "user header printed before failure")


def at_and_copyright_test(server: MockServer, root: Path) -> None:
    print("\n-- @ prefix and /copyright --")
    settings_path = root / "at-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "at-credentials.json")
    document["sessions_dir"] = str(root / "at-sessions")
    write_settings(settings_path, document)
    work = root / "at-work"
    work.mkdir()
    server.clear()
    result = run_harness(settings_path, "openai", prompt="@hello model", cwd=work)
    check(result.returncode == 0, "@ prompt exits zero", result.stderr)
    requests = server.requests
    check(len(requests) >= 1, "@ prompt sends model request")
    if requests:
        messages = requests[0]["body"].get("messages", [])
        user_messages = [m for m in messages if m.get("role") == "user"]
        check(bool(user_messages)
              and user_messages[-1].get("content") == "hello model",
              "@ prefix sends literal text to model", json.dumps(user_messages[-1:]))

    copyright_result = run_harness(
        settings_path, "openai", prompt=None, cwd=work, stdin="/copyright\n/WQ\n"
    )
    check(copyright_result.returncode == 0, "/copyright exits zero",
          copyright_result.stderr)
    expected = (
        "Copyright (C) 2026 Constantine Cayde,\n"
        "The software is the free software licensed under the GNU Affero General Public License v3.0 (AGPL-v3.0). You must comply with AGPL-v3.0, including: providing the complete corresponding source code when you distribute the software or a modified version; if you modify the software and make it available for remote network interaction, prominently offering the corresponding source code to those remote users; retaining copyright, license, and warranty notices and marking modified files; licensing derivative works under AGPL-v3.0; and noting that network use does not exempt you from these obligations.\n\n"
        "This software is provided “AS IS,” without any express or implied warranty, including but not limited to warranties of merchantability or fitness for a particular purpose. In no event shall the copyright holder or distributors be liable for any direct, indirect, incidental, special, exemplary, or consequential damages arising from use of the software, even if advised of the possibility of such damages."
    )
    check(expected in copyright_result.stdout,
          "/copyright prints the full AGPL notice", copyright_result.stdout)


def dialog_commands_test(server: MockServer, root: Path) -> None:
    print("\n-- /new, /clean, and /clear --")
    settings_path = root / "dialog-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "dialog-credentials.json")
    document["sessions_dir"] = str(root / "dialog-sessions")
    write_settings(settings_path, document)
    work = root / "dialog-work"
    work.mkdir()
    server.clear()
    result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        stdin=(
            "/session new dialog-demo\n"
            "write the file\n"
            "/clean\n"
            "/sessions\n"
            "/new fresh-dialog\n"
            "/clear\n"
            "/sessions\n"
            "/WQ\n"
        ),
    )
    check(result.returncode == 0, "dialog commands exit zero", result.stderr)
    check("Dialog cleaned." in result.stdout,
          "/clean clears current dialog", result.stdout)
    check("Started new dialog fresh-dialog." in result.stdout,
          "/new starts a new dialog", result.stdout)
    check("Cleared all dialogs" in result.stdout,
          "/clear clears all dialogs", result.stdout)
    check("No saved sessions." in result.stdout,
          "/clear removes saved sessions", result.stdout)
    session_file = root / "dialog-sessions" / "dialog-demo.json"
    check(not session_file.exists(), "/clear removed dialog session file")


def settings_commands_test(server: MockServer, root: Path) -> None:
    print("\n-- Custom settings commands --")
    settings_path = root / "custom-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "custom-credentials.json")
    document["sessions_dir"] = str(root / "custom-sessions")
    write_settings(settings_path, document)
    work = root / "custom-work"
    work.mkdir()
    server.clear()
    script = (
        "/settings set theme ocean\n"
        "/settings set auto_compaction off\n"
        "/settings set hide_thinking on\n"
        "/settings set http_idle_timeout 33\n"
        "/settings set session_sharing on\n"
        "/settings set session_retention_days 14\n"
        "/settings set transport posix\n"
        "/settings set steering_mode queue\n"
        "/settings set follow_up_mode manual\n"
        "/settings set terminal_progress off\n"
        "/settings set permission_mode readonly\n"
        "/settings set prompt_history off\n"
        "/settings set compute_speed ultrafast\n"
        "/settings set compression on\n"
        "/settings set compression_threshold 75\n"
        "/settings set compression_keep_turns 4\n"
        "/settings set compression_max_tokens 768\n"
        "/settings set currency cny\n"
        "/settings set dialog_style double\n"
        "/settings show\n"
        "/settings set warnings off\n"
        "/settings set notices off\n"
        "/WQ\n"
    )
    result = run_harness(
        settings_path, "openai", prompt=None, cwd=work, stdin=script
    )
    check(result.returncode == 0, "settings set run exits zero", result.stderr)
    check("Theme: ocean" in result.stdout,
          "/settings set theme confirmation", result.stdout)
    check("Permissions: readonly" in result.stdout,
          "/settings set permission_mode confirmation", result.stdout)
    check("Currency: CNY" in result.stdout,
          "/settings set currency confirmation", result.stdout)
    check("Dialog style: double" in result.stdout,
          "/settings set dialog_style confirmation", result.stdout)
    check("Compression threshold: 75%" in result.stdout,
          "/settings set compression_threshold confirmation", result.stdout)
    check("Compute speed: ultrafast" in result.stdout,
          "/settings set compute_speed confirmation", result.stdout)
    check("currency: CNY" in result.stdout and "dialog_style: double" in result.stdout,
          "/settings show includes currency and dialog style", result.stdout)
    check("session_retention_days: 14" in result.stdout,
          "/settings show includes session retention", result.stdout)
    check("compression_threshold: 75%" in result.stdout,
          "/settings show includes compression threshold", result.stdout)
    saved = json.loads(settings_path.read_text(encoding="utf-8"))
    check(saved.get("theme") == "ocean", "theme persisted", json.dumps(saved))
    check(saved.get("auto_compaction") is False,
          "auto_compaction persisted", json.dumps(saved))
    check(saved.get("hide_thinking") is True,
          "hide_thinking persisted", json.dumps(saved))
    check(saved.get("http_idle_timeout") == 33,
          "http_idle_timeout persisted", json.dumps(saved))
    check(saved.get("session_sharing") is True,
          "session_sharing persisted", json.dumps(saved))
    check(saved.get("session_retention_days") == 14,
          "session_retention_days persisted", json.dumps(saved))
    check(saved.get("transport") == "posix",
          "transport persisted", json.dumps(saved))
    check(saved.get("steering_mode") == "queue",
          "steering_mode persisted", json.dumps(saved))
    check(saved.get("follow_up_mode") == "manual",
          "follow_up_mode persisted", json.dumps(saved))
    check(saved.get("terminal_progress") is False,
          "terminal_progress persisted", json.dumps(saved))
    check(saved.get("permissions") == "readonly",
          "permission mode persisted", json.dumps(saved))
    check(saved.get("prompt_history") is False,
          "prompt_history persisted", json.dumps(saved))
    check(saved.get("compute_speed") == "ultrafast",
          "compute_speed persisted", json.dumps(saved))
    check(saved.get("fast_mode") is True, "fast_mode persisted", json.dumps(saved))
    check(saved.get("ultrafast_mode") is True,
          "ultrafast_mode persisted", json.dumps(saved))
    check(saved.get("compression") == "on",
          "compression persisted", json.dumps(saved))
    check(saved.get("compression_threshold") == 75,
          "compression_threshold persisted", json.dumps(saved))
    check(saved.get("compression_keep_turns") == 4,
          "compression_keep_turns persisted", json.dumps(saved))
    check(saved.get("compression_max_tokens") == 768,
          "compression_max_tokens persisted", json.dumps(saved))
    check(saved.get("currency") == "CNY",
          "currency persisted", json.dumps(saved))
    check(saved.get("dialog_style") == "double",
          "dialog_style persisted", json.dumps(saved))
    check(saved.get("warnings") is False,
          "warnings persisted", json.dumps(saved))
    check(saved.get("notices") is False,
          "notices persisted", json.dumps(saved))


def safe_shell_permission_test(server: MockServer, root: Path) -> None:
    print("\n-- Basic shell auto-approval --")
    settings_path = root / "shell-settings.json"
    document = settings_document(server.port, root / "skills")
    document["permissions"] = "ask"
    document["credentials_path"] = str(root / "shell-credentials.json")
    document["sessions_dir"] = str(root / "shell-sessions")
    write_settings(settings_path, document)

    safe_work = root / "safe-shell-work"
    safe_work.mkdir()
    server.clear()
    safe_result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=safe_work,
        stdin="safe shell\n/WQ\n",
    )
    check(safe_result.returncode == 0, "safe shell run exits zero",
          safe_result.stderr)
    check("Allow bash" not in safe_result.stdout,
          "basic shell command runs without permission prompt",
          safe_result.stdout)
    requests = server.requests
    check(len(requests) >= 2, "safe shell made two model calls")
    if len(requests) >= 2:
        tool_messages = [
            message for message in requests[1]["body"].get("messages", [])
            if message.get("role") == "tool"
        ]
        check(bool(tool_messages)
              and "SAFE_SHELL_OK" in str(tool_messages[-1].get("content", "")),
              "basic shell command executed")

    sensitive_work = root / "sensitive-shell-work"
    sensitive_work.mkdir()
    protected = sensitive_work / "protected.txt"
    protected.write_text("keep me", encoding="utf-8")
    server.clear()
    sensitive_result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=sensitive_work,
        stdin="sensitive shell\nn\n/WQ\n",
    )
    check(sensitive_result.returncode == 0, "sensitive shell run exits zero",
          sensitive_result.stderr)
    check("Allow bash" in sensitive_result.stdout,
          "sensitive shell command asks permission", sensitive_result.stdout)
    check("permission denied" in sensitive_result.stdout.lower(),
          "sensitive shell denial reported", sensitive_result.stdout)
    check(protected.exists(), "denied sensitive shell did not delete file")


def settings_modal_pty_test(server: MockServer, root: Path) -> None:
    print("\n-- Settings popup window --")
    if os.name != "posix":
        print("ok   settings popup skipped on non-POSIX host")
        return
    settings_path = root / "modal-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "modal-credentials.json")
    document["sessions_dir"] = str(root / "modal-sessions")
    write_settings(settings_path, document)
    work = root / "modal-work"
    work.mkdir()
    server.clear()
    with PtySession(settings_path, "openai", work) as session:
        started = session.read_until(lambda data: b"openai/mock-openai" in data)
        check(started, "settings popup test starts", session.text()[-500:])
        session.send(b"/settings\n")
        opened = session.read_until(
            lambda data: b"Settings" in data and b"Theme" in data and b"nascence" in data
        )
        check(opened, "interactive settings window opens", session.text()[-1000:])
        session.send(b"\r")
        changed = session.read_until(lambda data: b"ocean" in data, timeout=5.0)
        check(changed, "setting theme cycles in popup", session.text()[-1000:])
        session.send(b"\x1b")
        session.send(b"/wq\n")
        exited, status = session.wait_exit()
        check(exited, "settings popup session exits")
        if exited and status is not None:
            check(os.WIFEXITED(status) and os.WEXITSTATUS(status) == 0,
                  "settings popup exits zero")
    saved = json.loads(settings_path.read_text(encoding="utf-8"))
    check(saved.get("theme") == "ocean",
          "settings popup change persisted", json.dumps(saved))


def interactive_features_pty_test(server: MockServer, root: Path) -> None:
    print("\n-- Thinking display, Ctrl+E, and option completion --")
    if os.name != "posix":
        print("ok   interactive feature tests skipped on non-POSIX host")
        return
    settings_path = root / "features-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "features-credentials.json")
    document["sessions_dir"] = str(root / "features-sessions")
    write_settings(settings_path, document)
    work = root / "features-work"
    work.mkdir()
    server.clear()
    with PtySession(settings_path, "openai", work, rows=34, cols=120) as session:
        started = session.read_until(lambda data: b"openai/mock-openai" in data)
        check(started, "feature test starts", session.text()[-500:])
        session.send(b"write the file\n")
        finished = session.read_until(
            lambda data: b"FILE_OK" in data and b"Mock reasoning" in data,
            timeout=20.0,
        )
        check(finished, "thinking content displayed", session.text()[-1500:])
        text = session.text()
        check("thinking · Ctrl+E to collapse" in text,
              "thinking block is separated from assistant text")
        check("Mock thinking about the next tool call." in text,
              "tool-step thinking rendered")
        check("Mock reasoning for final answer." in text,
              "final answer thinking rendered")
        check("⚙ write_file" in text, "tool command rendered separately")

        session.read_until(lambda data: False, timeout=0.3)
        before = len(session.output)
        session.send(b"\x05")
        session.read_until(lambda data: False, timeout=0.6)
        new_text = bytes(session.output[before:]).decode("utf-8", "ignore")
        check("chars hidden" in new_text,
              "Ctrl+E collapses thinking", new_text[-800:])
        check("Mock thinking about the next tool call." not in new_text,
              "collapsed thinking hides details", new_text[-800:])
        session.read_until(lambda data: False, timeout=0.2)
        before = len(session.output)
        session.send(b"\x05")
        session.read_until(lambda data: False, timeout=0.6)
        new_text = bytes(session.output[before:]).decode("utf-8", "ignore")
        check("Mock thinking about the next tool call." in new_text,
              "Ctrl+E expands thinking again", new_text[-800:])

        for command, expected_option in (
            ("/thinking", "low — quick reasoning pass"),
            ("/switch", "expert — agent"),
            ("/login op", "openai — provider"),
            ("/logout", "deepseek — provider"),
            ("/permissions", "allow — allow all tool calls"),
        ):
            before = len(session.output)
            session.send(b"\x15" + command.encode())
            matched = session.read_until(
                lambda data: expected_option.encode() in bytes(session.output[before:]),
                timeout=5.0,
            )
            check(matched, f"{command} shows completion options",
                  session.text()[-800:])
        session.send(b"\x15/wq\n")
        exited, status = session.wait_exit()
        check(exited, "feature PTY session exits")
        if exited and status is not None:
            check(os.WIFEXITED(status) and os.WEXITSTATUS(status) == 0,
                  "feature PTY session exits zero")


def interrupt_retry_pty_test(server: MockServer, root: Path) -> None:
    print("\n-- ESC interrupt and F5 retry --")
    if os.name != "posix":
        print("ok   interrupt/retry skipped on non-POSIX host")
        return
    settings_path = root / "interrupt-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "interrupt-credentials.json")
    document["sessions_dir"] = str(root / "interrupt-sessions")
    write_settings(settings_path, document)
    work = root / "interrupt-work"
    work.mkdir()
    server.clear()
    with PtySession(settings_path, "openai", work, rows=30, cols=110) as session:
        started = session.read_until(lambda data: b"/64K" in data)
        check(started, "interrupt test starts", session.text()[-500:])
        session.send(b"slow please\n")
        streaming = session.read_until(lambda data: b"SLOW_PART_1" in data,
                                       timeout=10.0)
        check(streaming, "slow response started streaming", session.text()[-800:])
        session.send(b"\x1b")
        interrupted = session.read_until(
            lambda data: b"Interrupted." in data, timeout=10.0
        )
        check(interrupted, "ESC interrupts active turn", session.text()[-800:])
        session.send(b"\x1b[15~")
        retried = session.read_until(
            lambda data: b"SLOW_RETRY_OK" in data, timeout=12.0
        )
        check(retried, "F5 retries interrupted prompt", session.text()[-1000:])
        requests = server.requests
        check(len(requests) >= 2, f"retry sent a second request (got {len(requests)})")
        if len(requests) >= 2:
            user_messages = [
                m for m in requests[1]["body"].get("messages", [])
                if m.get("role") == "user"
            ]
            check(len(user_messages) == 1,
                  "interrupted turn restored conversation before retry",
                  json.dumps(user_messages))
        session.send(b"/wq\n")
        exited, status = session.wait_exit()
        check(exited, "interrupt PTY session exits")
        if exited and status is not None:
            check(os.WIFEXITED(status) and os.WEXITSTATUS(status) == 0,
                  "interrupt PTY session exits zero")


def permission_popup_pty_test(server: MockServer, root: Path) -> None:
    print("\n-- Permission popup --")
    if os.name != "posix":
        print("ok   permission popup skipped on non-POSIX host")
        return
    settings_path = root / "popup-settings.json"
    document = settings_document(server.port, root / "skills")
    document["permissions"] = "ask"
    document["credentials_path"] = str(root / "popup-credentials.json")
    document["sessions_dir"] = str(root / "popup-sessions")
    write_settings(settings_path, document)
    work = root / "popup-work"
    work.mkdir()
    protected = work / "protected.txt"
    protected.write_text("keep", encoding="utf-8")
    server.clear()
    with PtySession(settings_path, "openai", work, rows=30, cols=110) as session:
        started = session.read_until(lambda data: b"/64K" in data)
        check(started, "permission popup test starts", session.text()[-500:])
        session.send(b"sensitive shell\n")
        popup = session.read_until(
            lambda data: b"Permissions Required" in data
            and b"Allow bash" in data
            and b"Deny" in data,
            timeout=12.0,
        )
        check(popup, "permission popup appears", session.text()[-1200:])
        session.send(b"n")
        denied = session.read_until(
            lambda data: b"permission denied" in data, timeout=12.0
        )
        check(denied, "popup denial reported", session.text()[-1000:])
        check(protected.exists(), "popup denial did not delete file")
        session.send(b"/wq\n")
        exited, status = session.wait_exit()
        check(exited, "permission popup session exits")
        if exited and status is not None:
            check(os.WIFEXITED(status) and os.WEXITSTATUS(status) == 0,
                  "permission popup exits zero")


def restart_pty_test(server: MockServer, root: Path) -> None:
    print("\n-- /restart preserves current session --")
    if os.name != "posix":
        print("ok   restart test skipped on non-POSIX host")
        return
    settings_path = root / "restart-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "restart-credentials.json")
    document["sessions_dir"] = str(root / "restart-sessions")
    write_settings(settings_path, document)
    work = root / "restart-work"
    work.mkdir()
    server.clear()
    with PtySession(settings_path, "openai", work, rows=26, cols=110) as session:
        started = session.read_until(lambda data: b"/64K" in data, timeout=15.0)
        check(started, "restart test starts", session.text()[-500:])
        session.send(b"write the file\n")
        answered = session.read_until(lambda data: b"FILE_OK" in data, timeout=20.0)
        check(answered, "first turn completes before restart", session.text()[-800:])
        session.read_until(lambda data: False, timeout=0.3)
        before_restart = len(session.output)
        session.send(b"/restart\n")
        restarted = session.read_until(
            lambda data: b"\x1b[?1049h" in bytes(data[before_restart:])
            and b"openai/mock-openai" in bytes(data[before_restart:]),
            timeout=20.0,
        )
        check(restarted, "restart launches a fresh fullscreen session",
              session.text()[-1000:])
        restarted_text = bytes(session.output[before_restart:]).decode(
            "utf-8", "ignore"
        )
        check("write the file" in restarted_text,
              "restart restores the previous conversation", restarted_text[-800:])
        requests_before = len(server.requests)
        before_follow = len(session.output)
        session.send(b"follow up\n")
        followed = session.read_until(
            lambda data: len(server.requests) > requests_before,
            timeout=15.0,
        )
        check(followed, "restarted session accepts follow-up", session.text()[-800:])
        if len(server.requests) > requests_before:
            body = server.requests[requests_before]["body"]
            check(any("write the file" in json.dumps(message)
                      for message in body.get("messages", [])),
                  "follow-up request keeps old conversation context",
                  json.dumps(body.get("messages", []))[:1500])
        followed_text = session.read_until(
            lambda data: b"FILE_OK" in bytes(data[before_follow:]),
            timeout=20.0,
        )
        check(followed_text, "follow-up answer completes after restart",
              session.text()[-800:])
        session.send(b"/wq\n")
        exited, status = session.wait_exit(timeout=10.0)
        check(exited, "restarted session exits")
        if exited and status is not None:
            check(os.WIFEXITED(status) and os.WEXITSTATUS(status) == 0,
                  "restarted session exits zero")


def auto_update_pty_test(server: MockServer, root: Path) -> None:
    print("\n-- Automatic update check, progress, and apply notice --")
    if os.name != "posix":
        print("ok   auto update test skipped on non-POSIX host")
        return
    settings_path = root / "auto-update-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "auto-update-credentials.json")
    document["sessions_dir"] = str(root / "auto-update-sessions")
    write_settings(settings_path, document)
    work = root / "auto-update-work"
    work.mkdir()
    env_add = {
        "COMMON_HARNESS_NO_UPDATE_CHECK": "0",
        "COMMON_HARNESS_UPDATE_API_BASE": f"http://127.0.0.1:{server.port}",
    }
    server.clear()
    server.state.release_payload = {
        "tag_name": "v0.0.6",
        "name": "Common Harness v0.0.6 - TALOS",
        "html_url": f"http://127.0.0.1:{server.port}/release",
        "tarball_url": f"http://127.0.0.1:{server.port}/source.tar.gz",
        "zipball_url": None,
        "assets": [],
    }
    server.state.release_asset = b"x" * 320000
    server.state.release_delay = 0.05
    with PtySession(settings_path, "openai", work, rows=30, cols=110,
                    env_add=env_add) as session:
        offered = session.read_until(
            lambda data: b"Download it now?" in data, timeout=15.0
        )
        check(offered, "startup auto check offers newer release",
              session.text()[-1200:])
        check("Update available" in session.text(),
              "update offer uses a popup window")
        check("↑/↓ select" in session.text(),
              "update offer advertises Up/Down selection")
        session.send(b"\x1b[A\r")
        downloading = session.read_until(
            lambda data: b"Downloading Common Harness v0.0.6" in data,
            timeout=10.0,
        )
        check(downloading, "agreed download starts automatically",
              session.text()[-1200:])
        progress = session.read_until(
            lambda data: b"KB" in data or b"%" in data,
            timeout=10.0,
        )
        check(progress, "download progress appears in fixed top line",
              session.text()[-1200:])
        done_text = "Update v0.0.6 downloaded — run /update to apply"
        done = session.read_until(
            lambda data: done_text.encode() in data, timeout=20.0
        )
        check(done, "download completion prompts /update",
              session.text()[-1200:])
        noticed = session.read_until(
            lambda data: b"Update v0.0.6 downloaded. Run /update to apply." in data,
            timeout=5.0,
        )
        check(noticed, "download completion notice shown", session.text()[-1200:])
        session.send(b"/wq\n")
        exited, status = session.wait_exit()
        check(exited, "auto update session exits")
        if exited and status is not None:
            check(os.WIFEXITED(status) and os.WEXITSTATUS(status) == 0,
                  "auto update session exits zero")

    server.clear()
    server.state.release_payload = {
        "tag_name": "v0.0.5-patch5",
        "name": "Common Harness v0.0.5-patch5 - TALOS",
        "html_url": f"http://127.0.0.1:{server.port}/release",
        "tarball_url": f"http://127.0.0.1:{server.port}/source.tar.gz",
        "zipball_url": None,
        "assets": [],
    }
    with PtySession(settings_path, "openai", work, rows=30, cols=110,
                    env_add=env_add) as session:
        started = session.read_until(
            lambda data: b"openai/mock-openai" in data, timeout=15.0
        )
        check(started, "current-version update check starts")
        session.read_until(lambda data: False, timeout=1.0)
        text = session.text()
        check("Download it now?" not in text and "Update available" not in text
              and "Downloading Common Harness" not in text,
              "current version shows no update notification", text[-800:])
        session.send(b"/wq\n")
        session.wait_exit()


def api_key_verification_test(server: MockServer, root: Path) -> None:
    print("\n-- API key verification flow --")
    settings_path = root / "verify-settings.json"
    credentials_path = root / "verify-credentials.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(credentials_path)
    document["sessions_dir"] = str(root / "verify-sessions")
    write_settings(settings_path, document)
    work = root / "verify-work"
    work.mkdir()
    server.clear()
    result = run_harness(
        settings_path,
        "openai",
        prompt=None,
        cwd=work,
        stdin="/login openai bad-key\ntest-key\n/wq\n",
    )
    check(result.returncode == 0, "verified login exits zero", result.stderr)
    check("Verifying API Key" in result.stdout,
          "login displays verifying message", result.stdout)
    check(
        "Your OpenAI API Key is invalid. Please re-enter the API Key "
        "or switch another provider to log in." in result.stdout,
        "invalid key message displayed",
        result.stdout,
    )
    check("Re-enter API key for OpenAI (openai)" in result.stdout,
          "re-entry popup prompt shown", result.stdout)
    check(
        "Your OpenAI API Key is valid! Saving to the configuration file"
        in result.stdout,
        "valid key message displayed",
        result.stdout,
    )
    check("Models for OpenAI (openai):" in result.stdout,
          "LLM index fetched after verification", result.stdout)
    check("Usage: 0/64K tokens · $0.000000" in result.stdout,
          "usage shown as zero after login", result.stdout)
    check(credentials_path.exists(), "credentials file created after verification")
    if credentials_path.exists():
        stored = json.loads(credentials_path.read_text(encoding="utf-8"))
        check(
            stored.get("providers", {}).get("openai", {}).get("api_key")
            == "test-key",
            "valid key saved and invalid key discarded",
            json.dumps(stored),
        )

    cancel_path = root / "verify-cancel-settings.json"
    cancel_credentials = root / "verify-cancel-credentials.json"
    cancel_doc = settings_document(server.port, root / "skills")
    cancel_doc["credentials_path"] = str(cancel_credentials)
    cancel_doc["sessions_dir"] = str(root / "verify-cancel-sessions")
    write_settings(cancel_path, cancel_doc)
    cancel_work = root / "verify-cancel-work"
    cancel_work.mkdir()
    cancel = run_harness(
        cancel_path,
        "openai",
        prompt=None,
        cwd=cancel_work,
        stdin="/login openai bad-key\n",
    )
    check(cancel.returncode == 0,
          "cancelled re-entry returns to main interface", cancel.stderr)
    check(
        "Your OpenAI API Key is invalid." in cancel.stdout
        and "Login cancelled." in cancel.stdout,
        "cancel returns cleanly with message",
        cancel.stdout,
    )
    check(
        not cancel_credentials.exists()
        or "bad-key" not in cancel_credentials.read_text(encoding="utf-8"),
        "invalid key is never saved",
    )
    saved = json.loads(cancel_path.read_text(encoding="utf-8"))
    check(
        saved.get("provider") == "openai"
        and saved.get("model", "mock-openai") == "mock-openai",
        "cancelled login keeps current provider and model",
        json.dumps(saved),
    )


def compression_test(server: MockServer, root: Path) -> None:
    print("\n-- Context compression (automatic, threshold, manual) --")
    settings_path = root / "compress-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "compress-credentials.json")
    document["sessions_dir"] = str(root / "compress-sessions")
    document["agent"]["context_length"] = 4096
    document["agent"]["max_tokens"] = 512
    document["compression"] = "auto"
    document["compression_threshold"] = 70
    document["compression_keep_turns"] = 2
    write_settings(settings_path, document)
    work = root / "compress-work"
    work.mkdir()
    server.clear()
    long_prompt = "write the file " + "x" * 4000
    script = (
        long_prompt + "\n"
        + long_prompt + "\n"
        + "/settings set compression_threshold 65\n"
        + long_prompt + "\n"
        + "/compress\n"
        + "/wq\n"
    )
    result = run_harness(
        settings_path, "openai", prompt=None, cwd=work, stdin=script
    )
    check(result.returncode == 0, "compression run exits zero", result.stderr)
    check("Compression threshold: 65%" in result.stdout,
          "compression threshold is customizable", result.stdout[-1200:])
    check("Compressed 1 older conversation turn into a summary" in result.stdout,
          "automatic/manual compression reports summary", result.stdout[-1200:])
    saved = json.loads(settings_path.read_text(encoding="utf-8"))
    check(saved.get("compression_threshold") == 65,
          "custom compression threshold persisted", json.dumps(saved))
    summary_requests = [
        request for request in server.requests
        if isinstance(request.get("body"), dict)
        and "[Conversation transcript to compress]"
        in json.dumps(request["body"])
    ]
    check(len(summary_requests) >= 1,
          "compression sends transcript to provider",
          str([r.get("path") for r in server.requests]))
    normal_requests = [
        request for request in server.requests
        if isinstance(request.get("body"), dict)
        and "[Conversation transcript to compress]"
        not in json.dumps(request["body"])
    ]
    summary_used = any(
        "[Earlier conversation summary" in json.dumps(request["body"].get("messages", []))
        and "COMPRESSED_SUMMARY_TOKEN" in json.dumps(request["body"].get("messages", []))
        for request in normal_requests
    )
    check(summary_used,
          "compressed summary is sent in subsequent model context",
          json.dumps([r["body"].get("messages", [])[-2:]
                      for r in normal_requests[-2:]] )[:1000])


def plan_tool_test(server: MockServer, root: Path) -> None:
    print("\n-- Plan markdown and TODO tool --")
    settings_path = root / "plan-settings.json"
    document = settings_document(server.port, root / "skills")
    document["credentials_path"] = str(root / "plan-credentials.json")
    document["sessions_dir"] = str(root / "plan-sessions")
    write_settings(settings_path, document)
    work = root / "plan-work"
    work.mkdir()
    server.clear()
    result = run_harness(
        settings_path, "openai", prompt="plan task", cwd=work
    )
    check(result.returncode == 0, "plan run exits zero", result.stderr)
    check("PLAN_OK" in result.stdout, "update_plan tool completed",
          result.stdout[-1200:])
    plan_file = work / "PLAN.md"
    check(plan_file.exists(), "plan written to PLAN.md")
    if plan_file.exists():
        content = plan_file.read_text(encoding="utf-8")
        check("# Mock Plan" in content, "plan markdown written", content)
        check("- [x] ~finished example~" in content,
              "completed TODO wrapped with tildes", content)
        check("- [ ] next example" in content, "pending TODO written", content)

    planner_path = root / "plan-planner-settings.json"
    planner_document = settings_document(server.port, root / "skills")
    planner_document["agent"]["name"] = "planner"
    planner_document["credentials_path"] = str(root / "plan-planner-credentials.json")
    planner_document["sessions_dir"] = str(root / "plan-planner-sessions")
    write_settings(planner_path, planner_document)
    planner_work = root / "plan-planner-work"
    planner_work.mkdir()
    server.clear()
    planner_result = run_harness(
        planner_path, "openai", prompt="plan task", cwd=planner_work
    )
    check(planner_result.returncode == 0, "planner run exits zero",
          planner_result.stderr)
    check("PLAN_OK" in planner_result.stdout, "planner completed plan",
          planner_result.stdout[-1200:])
    check("switch to the expert agent" in planner_result.stdout.lower(),
          "planner completion suggests switching to expert",
          planner_result.stdout[-1200:])


def installer_script_test(root: Path) -> None:
    print("\n-- Release installers --")
    sh = which_executable("sh") or "sh"
    script = ROOT / "scripts" / "install-release.sh"
    intel_warning = (
        "The experimental maintenance for this architecture package will end in April 2027, "
        "after which maintenance updates for this architecture will no longer be provided. "
        "We apologize for any inconvenience caused."
    )
    result = subprocess.run(
        [
            sh, str(script),
            "--os", "macos", "--arch", "x86_64",
            "--version", "0.0.5-patch5", "--dry-run",
            "--prefix", str(root / "installer-prefix"),
        ],
        cwd=root,
        env=base_env(),
        text=True,
        capture_output=True,
        timeout=60,
    )
    check(result.returncode == 0, "installer Intel Mac dry-run exits zero",
          result.stderr)
    check(intel_warning in result.stdout,
          "Intel Mac maintenance warning shown before install", result.stdout)
    check("Detected OS:   macos" in result.stdout
          and "Detected arch: x86_64" in result.stdout,
          "installer reports detected OS and architecture", result.stdout)
    check("Platform:   macos-x86_64" in result.stdout,
          "installer selects macos-x86_64 platform", result.stdout)
    check("Asset:      common-harness-0.0.5-patch5-macos-x86_64.tar.gz" in result.stdout,
          "installer selects Intel Mac archive", result.stdout)

    result = subprocess.run(
        [
            sh, str(script),
            "--os", "macos", "--arch", "arm64",
            "--version", "0.0.5-patch5", "--dry-run",
            "--prefix", str(root / "installer-prefix"),
        ],
        cwd=root,
        env=base_env(),
        text=True,
        capture_output=True,
        timeout=60,
    )
    check(result.returncode == 0, "installer Apple Silicon dry-run exits zero",
          result.stderr)
    check(intel_warning not in result.stdout,
          "Apple Silicon does not show Intel Mac warning", result.stdout)
    check("Asset:      common-harness-0.0.5-patch5-macos-arm64.tar.gz" in result.stdout,
          "installer selects Apple Silicon archive", result.stdout)

    class LatestFallbackHandler(BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            if self.path.startswith("/api"):
                self.send_response(503)
                self.end_headers()
                self.wfile.write(b"api unavailable")
            elif self.path.startswith("/latest"):
                self.send_response(200)
                self.send_header("Content-Type", "text/plain")
                self.end_headers()
                self.wfile.write(b"9.9.9\n")
            else:
                self.send_response(404)
                self.end_headers()

        def log_message(self, *args: Any) -> None:
            pass

    httpd = ThreadingHTTPServer(("127.0.0.1", 0), LatestFallbackHandler)
    port = httpd.server_address[1]
    thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    thread.start()
    try:
        env = base_env()
        env["COMMON_HARNESS_RELEASE_API_URL"] = f"http://127.0.0.1:{port}/api"
        env["COMMON_HARNESS_LATEST_URL"] = f"http://127.0.0.1:{port}/latest"
        result = subprocess.run(
            [
                sh, str(script),
                "--os", "linux", "--arch", "arm64", "--dry-run",
                "--prefix", str(root / "installer-prefix"),
            ],
            cwd=root,
            env=env,
            text=True,
            capture_output=True,
            timeout=60,
        )
        check(result.returncode == 0, "installer fallback latest lookup exits zero",
              result.stderr)
        check("Release:    v9.9.9" in result.stdout,
              "installer resolves latest via fallback URL", result.stdout)
        check("Asset:      common-harness-9.9.9-linux-arm64.tar.gz" in result.stdout,
              "installer selects Linux arm64 fallback archive", result.stdout)

        powershell = which_executable("powershell") or which_executable("pwsh")
        if powershell:
            ps_script = ROOT / "scripts" / "install-release.ps1"
            ps_result = subprocess.run(
                [
                    powershell, "-NoProfile", "-ExecutionPolicy", "Bypass",
                    "-File", str(ps_script),
                    "-OS", "macos", "-Arch", "x86_64",
                    "-Version", "0.0.5-patch5", "-DryRun",
                    "-Prefix", str(root / "installer-ps-prefix"),
                ],
                cwd=root,
                env=base_env(),
                text=True,
                capture_output=True,
                timeout=90,
            )
            check(ps_result.returncode == 0, "PowerShell installer Intel Mac dry-run exits zero",
                  ps_result.stderr)
            check(intel_warning in ps_result.stdout,
                  "PowerShell Intel Mac maintenance warning shown", ps_result.stdout)
            check("Platform:   macos-x86_64" in ps_result.stdout,
                  "PowerShell installer selects macos-x86_64", ps_result.stdout)
            ps_fallback = subprocess.run(
                [
                    powershell, "-NoProfile", "-ExecutionPolicy", "Bypass",
                    "-File", str(ps_script),
                    "-OS", "linux", "-Arch", "arm64",
                    "-ApiUrl", env["COMMON_HARNESS_RELEASE_API_URL"],
                    "-LatestUrl", env["COMMON_HARNESS_LATEST_URL"],
                    "-DryRun",
                    "-Prefix", str(root / "installer-ps-prefix"),
                ],
                cwd=root,
                env=base_env(),
                text=True,
                capture_output=True,
                timeout=90,
            )
            check(ps_fallback.returncode == 0,
                  "PowerShell installer fallback latest lookup exits zero",
                  ps_fallback.stderr)
            check("Release:    v9.9.9" in ps_fallback.stdout,
                  "PowerShell installer resolves latest via fallback URL",
                  ps_fallback.stdout + ps_fallback.stderr)
    finally:
        httpd.shutdown()
        httpd.server_close()


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="common-harness-integration-") as temporary:
        root = Path(temporary)
        skills = root / "skills"
        write_skill(skills)
        version_and_help_test(root)
        installer_script_test(root)
        with MockServer() as server:
            (root / "settings.json").write_text(
                json.dumps(settings_document(server.port, skills), indent=2),
                encoding="utf-8",
            )
            openai_test(server, root)
            skill_test(server, root)
            anthropic_test(server, root)
            http_error_test(server, root)
            identity_test(server, root)
            banner_and_commands_test(server, root)
            provider_models_test(server, root)
            bang_command_test(server, root)
            at_and_copyright_test(server, root)
            dialog_commands_test(server, root)
            settings_commands_test(server, root)
            safe_shell_permission_test(server, root)
            settings_modal_pty_test(server, root)
            login_dialog_pty_test(server, root)
            api_key_verification_test(server, root)
            compression_test(server, root)
            interactive_features_pty_test(server, root)
            interrupt_retry_pty_test(server, root)
            permission_popup_pty_test(server, root)
            restart_pty_test(server, root)
            auto_update_pty_test(server, root)
            fullscreen_tui_test(server, root)
            plan_tool_test(server, root)
            capability_tools_test(server, root)
            auth_test(server, root)
            permissions_test(server, root)
            session_commands_test(server, root)
            session_retention_test(server, root)
            skills_commands_test(server, root)
            missing_key_test(server, root)
    if FAILURES:
        print(f"\n{FAILURES} check(s) failed.")
        return 1
    print("\nAll integration checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
