# Common Harness

**Common Harness v0.0.3 - NASCENSE-2** is a coding-agent harness written in Common
Lisp. It provides a fullscreen terminal chat loop with live slash-command and
option completion, streaming thought/tool transcripts, ESC interruption and F5
retry, file/search/shell tools, model-gated web search/fetch, document parsing
and OCR, ASR/TTS tools, built-in and custom agents, API-key login with model,
thinking-level, and compute-speed selection, context length control, auto
compaction, session cost tracking, interactive settings and permission popups,
skill and session management, self-update from GitHub, and OpenAI-compatible or
Anthropic-native provider adapters.

No Quicklisp dependency. The implementation uses SBCL, ASDF/UIOP, and `curl`.
The JSON parser/encoder, SSE handling, and tool loop are in this repository.

## Requirements

- SBCL 2.x (tested with 2.6.11) on Linux, macOS, Windows, or a BSD
- `curl` (streaming HTTP with TLS), available in `PATH`
- Missing SBCL/curl are installed automatically by the config scripts and
  `make build` using the host package manager (winget/scoop/Chocolatey on
  Windows; apt-get/dnf/yum/pacman/zypper/apk/brew/pkg/pkg_add on POSIX).
  Set `COMMON_HARNESS_NO_INSTALL_DEPS=1` or pass `--no-install-deps` to disable
  automatic installation.
- A shell for the `bash` tool: `/bin/sh` on Unix, `cmd.exe` (`COMSPEC`) on Windows
- Optional: `ripgrep` (`rg`) for `grep`; Unix falls back to `grep`, Windows to `findstr`
- Optional: GNU `timeout`/`gtimeout`; otherwise an internal SBCL watchdog enforces timeouts

Builds are native to the host OS/CPU. SBCL does not cross-compile, so run the
build scripts on each target platform (Linux/macOS/BSD/Windows on x86_64,
arm64, x86, arm, ppc64, riscv64, loongarch64, etc. as supported by your SBCL
build).

## Quick start

```sh
cd common-harness
export DEEPSEEK_API_KEY=...
sbcl --script run.lisp
# or, after building/installing:
cm
```

or:

```sh
make run
```

Build the standalone executable release:

```sh
make release
./dist/cm --version
# Common Harness v0.0.3 - NASCENSE-2
```

### Cross-platform build, config, compile, and install scripts

POSIX shells (Linux, macOS, BSD, MSYS/Git Bash):

```sh
./scripts/config.sh                 # detect OS/arch/deps, write build/platform.env
./scripts/compile.sh                # compile all Lisp sources through ASDF
./scripts/build.sh --clean          # native executable + release package/archive
./scripts/install.sh                # install to ~/.local/bin and create config if missing
```

Windows PowerShell equivalents:

```powershell
.\scripts\config.ps1
.\scripts\compile.ps1
.\scripts\build.ps1 -Clean
.\scripts\install.ps1
```

Options and defaults:

- `config.sh`/`config.ps1` accept `--prefix DIR` (or `-Prefix`), `--config-dir DIR`,
  `--sbcl PATH`, `--os OS` (or `-OS`), and `--arch ARCH` (or `-Arch`). OS and
  CPU architecture default to host detection (or `COMMON_HARNESS_OS` /
  `COMMON_HARNESS_ARCH`). They verify SBCL and curl, automatically run
  `scripts/install-deps.sh`/`scripts/install-deps.ps1` when a dependency is
  missing, and write `build/platform.env` (`COMMON_HARNESS_OS`,
  `COMMON_HARNESS_ARCH`, `COMMON_HARNESS_PLATFORM`, tool paths, version).
- `compile.sh`/`compile.ps1` run `scripts/compile.lisp`, which forces an ASDF
  compile of `common-harness` and reloads it.
- `build.sh`/`build.ps1` compile, run `build.lisp` with
  `sb-ext:save-lisp-and-die` (`:save-runtime-options t` so `--version`/`--help`
  reach the app), and package:
  - `dist/cm` (Unix) or `dist/cm.exe` (Windows)
  - `dist/release/common-harness-<version>-<os>-<arch>/` with `cm` and
    `settings.example.json`, `README.md`, example skill, and installer
  - `.tar.gz` on POSIX, `.zip` on Windows
- `install.sh`/`install.ps1` copy `cm`/`cm.exe` to `<prefix>/bin` (defaults:
  `~/.local/bin` or `%LOCALAPPDATA%\Programs\common-harness\bin`), create
  `<config>/settings.json` only if missing, and install the example
  `code-review` skill when absent. They never overwrite existing settings.
- `make configure`, `make compile`, `make build`, `make release`, and
  `make install` use the POSIX scripts on Linux/macOS/BSD and the PowerShell
  scripts on Windows. `make help` lists targets and options.
- Makefile options: `OS=linux|macos|windows|freebsd|...`,
  `ARCH=x86_64|arm64|arm|x86|ppc64le|riscv64|s390x|loongarch64`, `SBCL=PATH`,
  `PYTHON=PATH`, `POWERSHELL=PATH`, `CLEAN=1`, `NO_PACKAGE=1`,
  `PREFIX=DIR`, `CONFIG_DIR=DIR`, `SOURCE=DIR`, `ARGS=...`, `BUILD_ARGS=...`,
  `INSTALL_ARGS=...`. `OS`/`ARCH` default to host detection and are passed
  through to `build/platform.env`.
- Build metadata is written to `build/platform.env`; artifacts go to `dist/`.
- Run the build on the target OS/architecture (or in a CI matrix); the output
  is a native SBCL executable for that platform.

The first run creates the platform config path (`~/.config/common-harness/settings.json`
on Unix, `%APPDATA%\common-harness\settings.json` on Windows, or
`$XDG_CONFIG_HOME/common-harness/settings.json` when set) if no settings file is
found. `COMMON_HARNESS_CONFIG_DIR` overrides the config directory directly. If a
legacy `~/.config/lisp-agent/settings.json` exists, it is copied to the new
location on first default-path startup. Edit the file or use the slash commands.
Runtime setting changes made with `/settings set`,
`/provider`, `/model`, `/switch`, `/thinking`, `/context`, and `/permissions`
are persisted to the active settings file.

Non-interactive use:

```sh
sbcl --script run.lisp --provider deepseek --prompt "list the Lisp files"
```

Provider selection and model can also come from `COMMON_HARNESS_PROVIDER`,
`COMMON_HARNESS_MODEL`, and `COMMON_HARNESS_SETTINGS`. The legacy
`LISP_AGENT_*` names remain accepted as fallbacks.

## Fullscreen TUI and identity

Interactive sessions on a TTY open a fullscreen alternate-screen UI with
clearly separated regions:

- top header: `Common Harness v0.0.3 - NASCENSE-2 · Workspace: {path}`;
- a `skills: ...` line and `/help commands · Tab completes · Ctrl+E expand · quit` hint;
- scrollable transcript with distinct bordered blocks for user messages,
  assistant prose, thinking blocks, tool/commands, shell output, notices,
  warnings, and errors;
- completion panel while typing `/`, `!`, or command arguments;
- input box (above the info bar);
- bottom information bar with provider/model/thinking/speed on the far left and
  compact context usage + cost on the far right:
  ```text
  deepseek/deepseek-flash • high • fast                    1.5K/128K $0.005523
  ```
  When the current provider is not logged in (no stored or environment key),
  the left side hides all model information and shows
  `not logged in • run /login to get started` instead.
- The fullscreen frame adapts to the terminal window size, including live
  resizes on POSIX terminals and Windows console windows.
- On Windows, the console is switched to raw keyboard input and virtual
  terminal output, so live slash/option/shell completion, arrow-key editing,
  and popups work in the same TUI as POSIX terminals.

The default built-in skill is `skill0`. Its instructions tell the model to
introduce itself with:
`I am Common Harness, an automated AI programming harness built with Common Lisp. How can I help you?`
The TUI shows only `skills: skill0` (and other loaded names); the skill content
is not rendered in the banner or `/skill skill0`. It is always available to the
model through the `skill` tool and the system prompt.

Thought content and tool commands are rendered in their own blocks, separate
from assistant prose. `Ctrl+E` toggles expansion of thinking and tool details;
`hide_thinking` controls the initial state. Thinking output from OpenAI-style
`reasoning_content`/`reasoning` and Anthropic `thinking` blocks is streamed
live.

Keyboard controls in the fullscreen TUI:

- `Tab` completes or cycles matches; `Up`/`Down` cycle completion candidates or
  prompt history; `Ctrl-P`/`Ctrl-N` navigate prompt history;
- `Ctrl-E` expands/collapses thought and command details;
- `PgUp`/`PgDn`, `Ctrl-Up`/`Ctrl-Down`, or `Up`/`Down` when no completion or
  history is active scroll the conversation;
- `ESC` interrupts the active model request (in `steering_mode=interrupt`, the
  HTTP request is terminated immediately; in `queue` mode the current step
  finishes, then the turn stops);
- `F5` retries the last prompt, both at the idle prompt and while a request is
  running (interrupting it and sending the same prompt again);
- `Ctrl-U` clears the current input; `Ctrl-C` clears the current line; `/wq`
  exits;
- `/settings` opens an interactive popup settings window (arrow keys/Enter/
  Left/Right, text editing for numbers and strings, Esc to close);
- permission confirmations, model-index selection, and settings use centered
  popup windows; `/login` model choice can be selected with digits or arrows.

`Context` is the estimated token count of the current system prompt and
conversation against `agent.context_length`, shown compactly (for example
`1.5K/128K`). `Cost` is the accumulated session estimate from provider/model
pricing (see Cost tracking). `fast`/`ultrafast` in the info bar reflect the
`fast_mode`/`ultrafast_mode` settings (`standard` when both are off).

Settings use general programming defaults: `theme=nascence`,
`auto_compaction=true`, `notices=true`, `warnings=true`, `hide_thinking=false`,
`http_idle_timeout=120`, `session_sharing=false`, `transport=auto`,
`steering_mode=interrupt`, `follow_up_mode=auto`, `terminal_progress=true`,
`prompt_history=true`, `fast_mode=false`, `ultrafast_mode=false`,
`permissions=ask`.

Non-TTY/piped runs keep plain line output. The interactive banner in that mode is:

```text
Common Harness v0.0.3 - NASCENSE-2
Workspace: /home/celinina/Projects/common-harness
Model: deepseek/deepseek-v4-pro in expert with high thinking
skills: skill0
/help commands · Tab completes · Ctrl+E expand · quit
```

The fallback model line is
`Model: {provider}/{model} in {agent} with {thinking} thinking`. Changing
`/provider`, `/model`, `/switch`, or `/thinking` prints the updated line.

Identity labels are configurable per user/assistant and are printed on message
headers:

```text
Celin ❯ write a parser

Nova · deepseek/deepseek-v4-pro
I'll inspect the project first.
  ⚙ glob · **/*.lisp
    ↳ ok **/*.lisp · 0.00s
```

In settings:

```json
{
  "identity": {
    "user": "Celin",
    "assistant": "Nova"
  }
}
```

At runtime:

```text
/identity user Celin
/identity assistant Nova
```

Labels are limited to 40 characters, trimmed, and stripped of terminal control
sequences. Commands are case-insensitive: `/SETTINGS`, `/Settings`, and
`/settings` are equivalent.

## Providers

| Name | API | Base URL | API key environment | Default model |
| --- | --- | --- | --- | --- |
| `kimi` | OpenAI-compatible | `https://api.moonshot.ai/v1` | `MOONSHOT_API_KEY` or `KIMI_API_KEY` | `kimi-k3.1-pro` |
| `kimi-cn` | OpenAI-compatible | `https://api.moonshot.cn/v1` | `MOONSHOT_API_KEY` or `KIMI_API_KEY` | `kimi-k3.1-pro` |
| `minimax` | OpenAI-compatible | `https://api.minimax.io/v1` | `MINIMAX_API_KEY` | `MiniMax-M4` |
| `deepseek` | OpenAI-compatible | `https://api.deepseek.com` | `DEEPSEEK_API_KEY` | `deepseek-v4-pro` |
| `qwen` | OpenAI-compatible | DashScope compatible mode | `DASHSCOPE_API_KEY` | `qwen3.7-plus` |
| `zai` | OpenAI-compatible | `https://api.z.ai/api/paas/v4` | `ZAI_API_KEY` or `Z_AI_API_KEY` or `ZHIPUAI_API_KEY` | `glm-5.4` |
| `xai` | OpenAI-compatible | `https://api.x.ai/v1` | `XAI_API_KEY` | `grok-4.7` |
| `nvidia` | OpenAI-compatible | `https://integrate.api.nvidia.com/v1` | `NVIDIA_API_KEY` or `NVIDIA_NIM_API_KEY` | `nvidia/llama-3.1-70b-instruct` |
| `openrouter` | OpenAI-compatible | `https://openrouter.ai/api/v1` | `OPENROUTER_API_KEY` | `openrouter/auto` |
| `vercel` | OpenAI-compatible | `https://ai-gateway.vercel.sh/v1` | `AI_GATEWAY_API_KEY` or `VERCEL_OIDC_TOKEN` | `openai/gpt-6-astra` |
| `google` | OpenAI-compatible (Gemini) | `https://generativelanguage.googleapis.com/v1beta/openai` | `GEMINI_API_KEY` or `GOOGLE_API_KEY` | `gemini-3.6-flash` |
| `opencode` | OpenAI-compatible (OpenCode Zen) | `https://opencode.ai/inference/openai/v1` | `OPENCODE_API_KEY` | `big-pickle` |
| `claude` | Anthropic Messages | `https://api.anthropic.com` | `ANTHROPIC_API_KEY` | `claude-sonnet-5` |
| `openai` | OpenAI Chat Completions | `https://api.openai.com/v1` | `OPENAI_API_KEY` | `gpt-6-astra` |
| `github` | GitHub Copilot Chat Completions | `https://api.githubcopilot.com` | `GITHUB_TOKEN` or `GH_TOKEN` | `claude-sonnet-5` |
| `huggingface` | OpenAI-compatible router | `https://router.huggingface.co/v1` | `HF_TOKEN` or `HUGGING_FACE_HUB_TOKEN` | `openai/gpt-oss-120b` |
| `ollama` | OpenAI-compatible (local) | `http://127.0.0.1:11434/v1` | none required (optional `OLLAMA_API_KEY`) | `gemma4:31b` |
| `lm-studio` | OpenAI-compatible (local) | `http://127.0.0.1:1234/v1` | none required | `local-model` |

Notes:

- Provider aliases are accepted: `z.ai`, `glm`, `zhipu` → `zai`; `lmstudio`
  and `lm_studio` → `lm-studio`; `nvidia-nim` → `nvidia`; `opencode-zen` →
  `opencode`; `moonshot` → `kimi`; `moonshot-cn` → `kimi-cn`.
- For local providers, start Ollama or LM Studio with its local server enabled,
  then select `/provider ollama` or `/provider lm-studio` and set the loaded
  model with `/model ID` (or override `providers.<name>.model` in settings).
  Local endpoints do not require an API key.
- Defaults are current as of December 2026 and are expected to drift. Override
  `model` or `providers.<name>.model` at any time.
- OAuth-only provider flows are not implemented in this beta. Login uses API
  keys only; providers that require OAuth can be configured as custom
  OpenAI-compatible/Anthropic-compatible endpoints when they expose a key.
- All providers use streaming. The harness does not implement the OpenAI
  Responses API or Anthropic extended-thinking display; image/audio workflows
  are exposed through the model-gated OCR/ASR/TTS tools described under Model
  capabilities.
- `/provider` hides the model for API-key providers until they are logged in
  (or an environment key is present). Authorized providers show their current
  or default model.
- Logging in to a provider queries its `/models` endpoint (OpenAI-compatible
  `base_url/models` or Anthropic `/v1/models`) and lists the returned models
  with 1-based indices. Interactive sessions prompt for an index; piped scripts
  keep the current model when it appears in the list, otherwise select the first
  one. Use `/model INDEX` to choose from the fetched list later.
- List providers and login status in the app with `/provider` or run `--help`.

## Login and logout

API keys can come from the environment or from `/login`:

```text
/login                         list providers and login status only (no models)
/login openai                  prompt for the API key, fetch models, choose model/thinking/speed
/login openai sk-...           store the key, fetch models, choose model/thinking/speed
/logout                        remove the stored login for the current provider
/logout openai                 remove the stored login for a provider
```

`/login` with no arguments lists each provider with its login status only
(`logged in (stored key)`, `logged in (environment key)`, `not logged in`, or
`no API key required`); unauthenticated providers never show models. Supplying
a provider prints `Fetching Model Index...`, calls the provider's model-list
endpoint, prints indexed models, and opens a popup model chooser in the
fullscreen TUI (digits or Up/Down + Enter; Enter keeps the current model when
listed). After the model is chosen, `/login` opens a thinking-level chooser
(`low`, `high`, `max`) and then a compute-speed chooser (`standard`, `fast`,
`ultrafast`), persisting all three choices and updating the bottom status bar.
After all selections it prints `MODEL READY.`. In non-fullscreen interactive
terminals the same three selections are read as line prompts; piped/non-TTY
scripts keep the current model when listed (or the first model otherwise) and
keep the current thinking/speed, still printing `MODEL READY.`. Keyless local
providers (`ollama`, `lm-studio`) skip the API key prompt and still fetch and
choose models. If listing fails (for example, a local server is not running),
login still succeeds with a warning and keeps the current model. `/model INDEX`
selects from the cached list; `/model ID` sets an arbitrary model ID. `/logout`
clears the cached list.

`/login` writes keys to `credentials.json` next to the active settings file
(`~/.config/common-harness/credentials.json` by default) with `0600`
permissions. Stored keys take precedence over environment variables; after
`/logout`, environment variables remain a fallback and `/logout` warns when an
environment key is still active. Settings files never contain API keys.
Typed keys are read from standard input at the prompt and may be visible in the
terminal or in piped stdin; environment variables are safer for shared shells.

## Settings

Resolution order:

1. `--settings PATH`
2. `COMMON_HARNESS_SETTINGS` (fallback: `LISP_AGENT_SETTINGS`)
3. `./settings.json`
4. Platform default config directory: `COMMON_HARNESS_CONFIG_DIR` if set,
   else `$XDG_CONFIG_HOME/common-harness` on Unix, `%APPDATA%\common-harness`
   on Windows, or `~/.config/common-harness` (`settings.json` inside it)

A minimal default file is created if the resolved path does not exist. The
repository includes [`settings.example.json`](settings.example.json):

```json
{
  "provider": "deepseek",
  "identity": {
    "user": "Celin",
    "assistant": "Nova"
  },
  "agent": {
    "name": "expert",
    "thinking": "high",
    "context_length": 128000,
    "max_steps": 24,
    "max_tokens": 8192
  },
  "permissions": "ask",
  "tools": {
    "timeout_seconds": 120,
    "max_output_chars": 30000
  }
}
```

Effective settings:

- `provider`: default provider name.
- `model`: optional global model override. A per-provider `model` is used when
  no global model is set.
- `identity.user`, `identity.assistant`: chat labels.
- `agent.name`: selected built-in or custom agent (`expert` by default).
- `agent.thinking`: `low`, `high` (default), or `max`.
- `agent.context_length`: custom context budget in tokens (default `128000`,
  minimum `1024`; must exceed `agent.max_tokens`).
- `agent.max_steps`: maximum model calls per user turn (tool loops included).
- `agent.max_tokens`: request output limit. Sent as `max_tokens` or
  `max_completion_tokens` according to the provider.
- `agent.temperature`: optional. Omit or set to `null` to let the provider
  choose.
- `permissions` / `permission_mode`: `ask` (default), `allow`, or `readonly`.
  An object with `"mode"` is also accepted.
- `theme`: TUI palette (`nascence` default, `ocean`, `forest`, `amber`, `mono`,
  `light`) used for transcript blocks, header, input, completions, popups, and
  status bar.
- `auto_compaction`: boolean (default `true`). When enabled, oldest complete
  conversation turns are dropped automatically when context is full. When
  disabled, overflow raises an error asking you to `/clean` or raise `/context`.
- `notices`: boolean (default `true`) — show informational notices.
- `warnings`: boolean (default `true`) — show warnings.
- `hide_thinking`: boolean (default `false`). Hides thought blocks initially
  (display only; `Ctrl+E` can still expand them; model thinking is unaffected).
- `http_idle_timeout`: seconds (default `120`) of network inactivity before a
  provider request is aborted (`curl --speed-limit/--speed-time`).
- `session_sharing`: boolean (default `false`). Enables `/session share` to
  export a Markdown transcript next to session files.
- `transport`: shell transport for the `bash` tool and `!` commands —
  `auto` (default), `posix`, `powershell`, or `cmd`. On Windows `auto` uses
  PowerShell when available (falling back to `cmd.exe`); on Unix `auto` uses
  `/bin/sh` and detects PowerShell cmdlet syntax when `pwsh`/`powershell` is
  installed.
- `steering_mode`: `interrupt` (default — ESC aborts the active HTTP request
  immediately) or `queue` (ESC lets the current model/tool step finish, then
  stops the turn).
- `follow_up_mode`: `auto` (default — continue the agent loop automatically
  after tool results) or `manual` (return control to the user after a tool
  round).
- `terminal_progress`: boolean (default `true`) — emit terminal progress OSC
  markers and a busy indicator in the status bar while working.
- `prompt_history`: boolean (default `true`) — persist submitted prompts to
  `<settings-dir>/history.json` and recall them with Up/Down or Ctrl-P/Ctrl-N.
- `fast_mode`: boolean (default `false`) — concise, low-preamble behavior and
  `fast` in the status bar.
- `ultrafast_mode`: boolean (default `false`) — minimal deliberation and
  shortest useful replies; shows `ultrafast` in the status bar.
- `tools.timeout_seconds`: default `bash` timeout (1–600).
- `tools.max_output_chars`: cap for tool output and shell capture.
- `skills_dirs`: optional directories scanned for skills. `~` and relative paths
  are supported. When omitted, `./skills` and the managed skills directory
  (`<settings-dir>/skills`) are scanned. The managed directory is always
  included. `--skills-dir` adds one before these directories.
- `agents`: optional custom/override agent map, described below.
- `sessions_dir`: optional override for the sessions directory (default
  `<settings-dir>/sessions`).
- `credentials_path`: optional override for `credentials.json` (default
  `<settings-dir>/credentials.json`).
- `ui.color`: set to `false` to disable ANSI color. `NO_COLOR` also disables it.

Manage settings at runtime:

```text
/settings                          open interactive settings window in fullscreen TUI
/settings show                     show effective settings and paths
/settings set KEY VALUE            update and persist one setting
/thinking low|high|max             set thinking effort
/context N                         set context length
/permissions ask|allow|readonly    set permission mode
```

In the fullscreen TUI, `/settings` opens a centered interactive window: Up/Down
or `j`/`k` navigate, Left/Right or Enter change choices/toggle booleans, Enter
opens text/integer fields for editing, and Esc/q closes. Changes apply and
persist immediately.

Supported `/settings set` keys: `provider`, `model`, `agent`, `thinking`,
`context_length`, `permissions` / `permission_mode`, `max_steps`, `max_tokens`,
`temperature`, `identity.user`, `identity.assistant`, `color`, `theme`,
`auto_compaction`, `notices`, `warnings`, `hide_thinking`,
`http_idle_timeout`, `session_sharing`, `transport`, `steering_mode`,
`follow_up_mode`, `terminal_progress`, `prompt_history`, `fast_mode`,
`ultrafast_mode`.

### Provider overrides and custom providers

```json
{
  "provider": "local",
  "providers": {
    "local": {
      "api": "openai",
      "base_url": "http://127.0.0.1:8080/v1",
      "model": "my-coder",
      "api_key_env": "LOCAL_LLM_KEY",
      "api_key_required": false,
      "max_tokens_param": "max_tokens",
      "thinking_style": "reasoning_effort",
      "stream_usage": true,
      "pricing": {
        "input": 0.5,
        "output": 2.0
      },
      "model_pricing": {
        "my-other-model": {
          "input": 1.0,
          "output": 4.0
        }
      },
      "headers": {
        "X-Team": "tools"
      }
    }
  }
}
```

Supported override fields:

- `api`: `openai` (Chat Completions) or `anthropic` (Messages).
- `base_url`, `model`, `label`.
- `api_key_env` (string) or `api_key_envs` (array).
- `api_key_required`: `false` for local/keyless endpoints.
- `max_tokens_param`: field used for the output limit.
- `echo_reasoning`: resend `reasoning_content` in assistant history. Enabled for
  Kimi, MiniMax, DeepSeek, Z.AI, and OpenCode by default.
- `thinking_style`: `reasoning_effort` (default pattern for OpenAI-compatible
  cloud providers), `zai` (sends `thinking.type=enabled` plus
  `reasoning_effort`), `thinking` (sends only `thinking.type=enabled`), or
  `none` (no API field; effort is still described in the system prompt). Local
  providers default to `none`.
- `stream_usage`: request OpenAI streaming usage via
  `stream_options: {include_usage: true}` (default `true`). Set to `false` for
  endpoints that reject `stream_options`.
- `pricing`: optional `{ "input": number, "output": number }` in USD per 1M
  tokens, used for session cost estimates.
- `model_pricing`: optional map of model ID to the same pricing object; takes
  precedence over `pricing` for that model.
- `headers`: extra HTTP headers.
- `capabilities`: optional provider-level capability array or `{ "search":
  true, ... }` object added to every model offered by the provider (valid
  names: `search`, `fetch`, `file-parse`, `ocr`, `asr`, `tts`).
- `model_capabilities`: optional map of model ID to a capability array/object;
  `"*"` applies to every model. Capabilities are merged with the built-in model
  rules (see Model capabilities below).
- `asr_model`, `tts_model`, `ocr_model`: optional model IDs used for audio
  transcription, speech synthesis, and OCR requests; defaults are `whisper-1`,
  `tts-1`, and the active model respectively.

`temperature` is not a per-provider override; use `agent.temperature`.

### Cost tracking

Usage is captured from provider responses: OpenAI-compatible streams request
usage chunks, and Anthropic `message_start`/`message_delta` usage is merged so
input and output token counts are both retained. The harness accumulates session
input/output tokens and cost per request; the bottom status line shows the total
estimated cost. Built-in providers have approximate default prices per 1M tokens
for their default models; override them with `providers.<name>.pricing` or
`providers.<name>.model_pricing`. Local Ollama/LM Studio default to `$0.000000`.
Custom providers without pricing show `Cost: n/a`.

## Model capabilities

Capabilities are model-specific: only models that advertise a capability get
the corresponding tool in the model request and system prompt.

| Capability | Tool | Behavior |
| --- | --- | --- |
| `search` | `web_search` | Search the web (DuckDuckGo HTML endpoint by default, override with `COMMON_HARNESS_SEARCH_URL`) and return numbered title/URL/snippet results. |
| `fetch` | `web_fetch` | Fetch an HTTP(S) URL with curl and return extracted text (HTML converted to plain text). |
| `file-parse` | `parse_file` | Extract text from text, HTML, XML, PDF (via `pdftotext` or built-in literal-string fallback), DOCX, XLSX, PPTX, EPUB, and RTF files. |
| `ocr` | `ocr_image` | OCR images using the active model's vision request (OpenAI-compatible or Anthropic image blocks) or `tesseract` when installed. |
| `asr` | `transcribe_audio` | Transcribe audio through the provider's `/audio/transcriptions` endpoint. |
| `tts` | `text_to_speech` | Synthesize speech through the provider's `/audio/speech` endpoint and save the audio file. |

Built-in rules map current multimodal/search models to their capabilities
(for example Gemini, GPT-6/GPT-5/GPT-4o, Qwen, and MiniMax models get
`search`, `fetch`, `file-parse`, `ocr`, `asr`, and `tts`; Claude, Kimi, GLM,
Grok, and Big Pickle get `search`, `fetch`, `file-parse`, and `ocr`; DeepSeek
and GPT-OSS get `search`, `fetch`, and `file-parse`; Gemma/Llama get
`file-parse`). Override or extend them per provider with `capabilities` and
`model_capabilities` in settings. `/capabilities` shows the active model's
capabilities and enabled tools. Harness warnings (including truncation and
capability errors) are shown in the TUI only and are never injected into the
model's conversation context.

## Thinking

Thinking effort has three levels: `low`, `high`, `max`. The active level is
shown in the model line, included in the system prompt guidance, and mapped to
provider request fields where supported:

- OpenAI-compatible providers with `reasoning_effort` style (Kimi, Kimi CN,
  DeepSeek, xAI, OpenRouter, Vercel, Google, OpenCode, OpenAI) send
  `reasoning_effort`.
- Z.AI GLM sends `thinking: {"type":"enabled"}` and `reasoning_effort`.
- Anthropic uses extended thinking with a `budget_tokens` derived from the
  level and capped below `max_tokens`; thinking is omitted when `max_tokens`
  is too small to leave room.
- `none` providers send no extra field; the system prompt still explains the
  requested effort. Use `/provider` + `thinking_style` override to customize.

## Agents

The beta includes six built-in primary agent profiles, modeled on OpenCode's
primary/subagent agent design (a named system prompt plus tool permissions):

| Agent | Purpose | Tool access |
| --- | --- | --- |
| `expert` | Default coding agent for end-to-end engineering work | all tools |
| `planner` | Turn requests into ordered, executable plans without edits | read-only tools |
| `general` | General-purpose agent with broad tool access | all tools |
| `explorer` | Locate and summarize code with file:line references | read-only tools |
| `toolmaker` | Build, repair, and verify tools and scripts | all tools |
| `teacher` | Explain code and concepts without modifying files | read-only tools |

Read-only agents receive only `read_file`, `glob`, `grep`, and `skill`.
Switch at runtime:

```text
/agents                            list agents and current selection
/switch                            same list
/switch planner                    switch to planner
```

Custom agents (or overrides of built-in agents) can be defined in settings
under `agents`:

```json
{
  "agents": {
    "reviewer": {
      "description": "Reviews changes for correctness.",
      "prompt": "Review only. Do not modify files.",
      "tools": ["read_file", "glob", "grep", "skill"]
    }
  }
}
```

`prompt` (or `system`) sets the agent instructions; `tools` is an array of tool
names, or omitted/`null` for all tools. Subagent delegation is not implemented
yet; all agents are primary profiles selected with `/switch`.

## Permissions

Permission modes control mutating tools (`bash`, `write_file`, `edit_file`) and
sensitive shell commands:

- Basic read-only shell commands (`ls`, `pwd`, `cat`, `head`, `tail`, `grep`,
  `rg`, `git status/diff/log`, PowerShell `Get-ChildItem`, `Get-Content`,
  `Select-String`, etc.) run automatically in `ask` and `readonly` modes.
  Shell metacharacters that write/execute (`>`, `<`, backticks, `$(...)`, `&`)
  and destructive commands (`rm`, `sudo`, `git push`, `Remove-Item`,
  `Invoke-WebRequest`, ...) are classified as sensitive.
- `ask` (default): interactive sessions open a centered popup
  (`Permission required`, `Allow` / `Deny`, with `y`/`n` shortcuts) before
  sensitive shell commands or file-mutating tools. Non-interactive `--prompt`
  mode has no prompt, so sensitive calls are denied unless `allow` is configured.
- `allow`: mutating tools and sensitive shell commands run without confirmation.
- `readonly`: `write_file`/`edit_file` are excluded and denied; basic read-only
  shell commands remain available, while sensitive shell commands are denied.

Agent tool allowlists are enforced independently; for example `planner`,
`explorer`, and `teacher` never receive write tools. Use `/permissions` to
inspect or change the mode; the setting is also exposed as `permission_mode`
in `/settings`.

## Context length

`agent.context_length` is a custom token budget (default `128000`). Before each
model call, the harness estimates prompt tokens (approximately 4 characters
per token, plus per-message overhead) against
`context_length - max_tokens`. When `auto_compaction` is enabled (default), the
oldest complete user turns are dropped until the prompt fits, with a warning;
the most recent user turn is never dropped. When `auto_compaction` is
disabled, overflow raises an error instead of silently trimming. This is coarse
trimming, not model summarization.

```text
/context                           show length, estimate, and max output
/context 64000                     set and persist context length
```

## Skills

Skills follow the common directory + `SKILL.md` layout:

```text
skills/
  code-review/
    SKILL.md
```

```markdown
---
name: code-review
description: Review a change for correctness, regressions, and missing tests.
---

# Code review

1. Inspect the diff.
2. Trace affected callers.
3. Run the narrowest relevant tests.
4. Report findings as file:line with a concrete failure case.
```

The frontmatter parser intentionally supports a small YAML subset: top-level
`key: value` pairs, with optional matching quotes. Nested YAML, multiline
frontmatter values, and anchors are not parsed.

The built-in `skill0` is always loaded before directory skills:
`I am Common Harness, an automated AI programming harness built with Common
Lisp. How can I help you?`

At startup and reload:

- each configured directory is scanned for `SKILL.md` directly or one level
  below;
- duplicate skill names are skipped, with a warning;
- skill names and descriptions are added to the system prompt;
- the model loads the full body with the `skill` tool.

Manage skills at runtime:

```text
/skills                            list loaded skills
/skills reload                     reload skills and rebuild the prompt
/skills add PATH                   copy a skill directory or SKILL.md into the managed dir
/skills remove NAME                delete a managed skill and reload
/skill NAME                        print a skill's full instructions
```

`/skills add` copies into `<settings-dir>/skills/<name>/` (by default
`~/.config/common-harness/skills`). `/skills remove` refuses to delete skills
outside the managed directory. The example
[`skills/code-review`](skills/code-review/SKILL.md) is ready to try.

## Sessions

Sessions store the full message transcript (including tool calls) as private
JSON files under `<settings-dir>/sessions/` (default
`~/.config/common-harness/sessions`). Session names use letters, digits, `.`,
`_`, and `-` (max 64 characters); path traversal is rejected.

```text
/sessions                          list saved sessions
/session                           show current session name and message count
/session new [NAME]                clear conversation and optionally name it
/session save [NAME]               save current conversation (auto-saves if named)
/session load NAME                 load a saved conversation
/session delete NAME               delete a saved session
/session rename NAME               rename the current named session
/session share [NAME]              export Markdown when session_sharing is enabled
```

Dialogs:

- `/new [NAME]` starts a new dialog (the previous dialog stays in memory); the
  current conversation view is reset;
- `/clean` clears the current dialog's messages and session name;
- `/clear` clears all in-memory dialogs and removes saved session files in the
  sessions directory.

Once named (by `/session save NAME`, auto-load, or `/session new NAME`), each
completed user turn auto-saves to the session file. Saved metadata records the
provider/model/agent/thinking used, but loading a session restores the message
transcript only; it does not switch providers or agents. Enable
`session_sharing` (`/settings set session_sharing on`) before using
`/session share`; it writes a Markdown transcript next to the session JSON.

## Tools

| Tool | Behavior |
| --- | --- |
| `bash` | Run `COMMAND` through the configured `transport` (`auto`/`posix`/`powershell`/`cmd`) with a timeout. Basic read-only commands are auto-approved; sensitive commands follow the permission mode. Returns exit code and combined stdout/stderr, truncated to `max_output_chars`. |
| `read_file` | Read UTF-8 text, optional `offset`/`limit`, up to 5000 lines and 5 MiB. |
| `write_file` | Create or overwrite a UTF-8 file; creates parent directories. |
| `edit_file` | Exact string replacement; requires a unique match unless `replace_all` is true. |
| `glob` | Relative path glob supporting `*`, `?`, and `**`; skips `.git`, `.hg`, `.svn`. |
| `grep` | Search with a regular expression; uses `rg` when available, otherwise `grep -E`. |
| `skill` | Load a skill's full instructions by name. |
| `web_search` | Enabled by the `search` model capability. Search the web and return result titles, URLs, and snippets. |
| `web_fetch` | Enabled by the `fetch` model capability. Fetch an HTTP(S) URL and return extracted text. |
| `parse_file` | Enabled by the `file-parse` capability. Extract text from text, HTML, XML, PDF, DOCX, XLSX, PPTX, EPUB, and RTF files. |
| `ocr_image` | Enabled by the `ocr` capability. OCR an image using the model's vision request or `tesseract`. |
| `transcribe_audio` | Enabled by the `asr` capability. Transcribe audio through the provider's audio endpoint. |
| `text_to_speech` | Enabled by the `tts` capability. Synthesize speech and save the audio file. |

Tool output is capped; harness truncation warnings are shown in the TUI only
and are not included in the model's context. Tool errors (including permission
denials) are returned to the model as text instead of terminating the session.

## CLI options

```text
Usage: cm [options]
--provider NAME       select a provider
--model ID            override the model
--agent NAME          built-in or custom agent (expert, planner, general, ...)
--thinking LEVEL      low, high, or max
--context-length N    custom context length in tokens
--permissions MODE    allow, ask, or readonly
--settings PATH       choose a settings file
--skills-dir PATH     add a skills directory (repeatable)
--prompt TEXT, -p     run one prompt and exit
--no-color            disable ANSI color
--resume-file PATH    resume an internal restart snapshot
--help, -h            show help
--version, -v         show version
```

## Commands

All commands are case-insensitive (`/SETTINGS` = `/settings`). `/wq` is the
only exit command (EOF on stdin also exits). A message beginning with `//` is
sent literally with one slash removed.

| Command | Meaning |
| --- | --- |
| `/help` | Show commands |
| `/settings [show\|set KEY VALUE]` | Interactive settings popup (TUI) or show/change settings |
| `/capabilities` | Show the active model's capabilities and enabled tools |
| `/provider [NAME]` | Show providers (models hidden until login) or switch provider |
| `/model [ID\|INDEX]` | Show/choose a fetched model index or set any model ID |
| `/switch [AGENT]` | Show/switch the built-in agent |
| `/agents` | List agents |
| `/thinking [low\|high\|max]` | Show/set thinking effort |
| `/context [TOKENS]` | Show/set context length |
| `/permissions [allow\|ask\|readonly]` | Show/set permission mode |
| `/login [PROVIDER [API_KEY]]` | List login status, or log in, fetch models, and choose model, thinking level, and compute speed (`Fetching Model Index...` → `MODEL READY.`) |
| `/logout [PROVIDER]` | Remove stored login |
| `/identity [user\|assistant LABEL]` | Show/set labels |
| `/skills [reload\|add PATH\|remove NAME]` | Manage skills |
| `/skill NAME` | Print a skill's full instructions |
| `/sessions` | List saved sessions |
| `/session [new\|save\|load\|delete\|rename\|share ...]` | Manage sessions |
| `/new [NAME]` | Start a new dialog |
| `/clean` | Clear the current ongoing dialog |
| `/clear` | Clear all dialogs and saved session files |
| `/copyright` | Print the AGPL-v3.0 copyright and warranty notice |
| `/update [check]` | Check GitHub for a newer release and apply it from the release binary/source |
| `/restart` | Re-exec the harness while keeping the current session and conversation |
| `/reload` | Reload settings, credentials, and skills, keeping the conversation |
| `/wq` | Exit |
| `!COMMAND` | Run a local POSIX shell or PowerShell command (Tab completes executables/paths) |
| `@TEXT` | Send `TEXT` to the model without command parsing (replaces `!!TEXT`) |

### Shell commands (!)

A line beginning with `!` runs directly on the host without calling the model
and without adding to the model conversation context:

```text
!git status
!ls src
```

- Transport follows the `transport` setting: `auto` (default), `posix`
  (`/bin/sh -c`), `powershell` (`pwsh`/`powershell.exe -NoLogo -NoProfile
  -Command`), or `cmd` (`cmd.exe /d /s /c`). On Windows `auto` prefers
  PowerShell, falling back to `cmd.exe`; on Unix `auto` also detects PowerShell
  verb-noun cmdlets when PowerShell is installed.
- Output is shown in the conversation, capped by `tools.max_output_chars`,
  with command timeouts controlled by `tools.timeout_seconds`. Nonzero exits
  and timeouts are reported.
- Use `@TEXT` to send text to the model without command parsing (for example
  `@!literal` sends `!literal`); `!` always starts a local shell command.
- Completion: `!` shows a shell-specific hint; `!prefix` completes shell
  builtins/cmdlets/aliases for the active shell (POSIX shell, non-POSIX cmd.exe,
  or PowerShell) plus executable names from `PATH`; `!command prefix` completes
  files and directories from the current working directory. `Tab`
  completes/cycles and `Up`/`Down` cycle
  candidates. Slash commands also complete their parameters (`/thinking
  low|high|max`, `/switch <agent>`, `/login <provider>`, `/logout <provider>`,
  `/permissions <mode>`, `/settings <subcommand>`, ...).
- Because `!` is an explicit user command, it does not use the agent permission
  prompt; it has the same local privileges as your shell.

## Copyright and license

```
Copyright (C) 2026 Constantine Cayde,
The software is the free software licensed under the GNU Affero General Public License v3.0 (AGPL-v3.0). You must comply with AGPL-v3.0, including: providing the complete corresponding source code when you distribute the software or a modified version; if you modify the software and make it available for remote network interaction, prominently offering the corresponding source code to those remote users; retaining copyright, license, and warranty notices and marking modified files; licensing derivative works under AGPL-v3.0; and noting that network use does not exempt you from these obligations.

This software is provided “AS IS,” without any express or implied warranty, including but not limited to warranties of merchantability or fitness for a particular purpose. In no event shall the copyright holder or distributors be liable for any direct, indirect, incidental, special, exemplary, or consequential damages arising from use of the software, even if advised of the possibility of such damages.
```

The same text is available in the TUI with `/copyright`.

## Architecture

```text
run.lisp              ASDF loader + argv
build.lisp            release executable builder (dist/cm)
common-harness.asd    ASDF system definition
src/package.lisp      package
src/util.lisp         conditions, strings, paths, ANSI sanitization
src/platform.lisp     OS/arch detection, config dirs, executable lookup, POSIX/PowerShell argv
src/win32.lisp        Windows console raw input, UTF-16 output, terminal size, VT mode
src/json.lisp          dependency-free JSON reader/writer
src/commands.lisp     slash-command metadata, subcommands/options, completion helpers
src/agents.lisp       built-in and custom agent profiles + tool allowlists
src/credentials.lisp  private API-key credential store
src/settings.lisp     provider catalog, settings resolution/persistence
src/skills.lisp       SKILL.md discovery/frontmatter and skill management
src/http.lisp         curl SSE transport
src/tools.lisp        tool schemas, execution, shell capture, glob/grep
src/providers.lisp    OpenAI Chat Completions + Anthropic Messages adapters
src/sessions.lisp     session JSON persistence and listing
src/ui.lisp           fullscreen TUI: separated transcripts, themes, status bar, modals, input/completion
src/update.lisp       GitHub release check, binary/source self-update
src/agent.lisp        system prompt, context trimming, permissions, tool loop
src/main.lisp         CLI, REPL, slash commands
scripts/common.sh     shared POSIX build helpers
scripts/config.sh     host detection, dependency check/install, build/platform.env
scripts/install-deps.sh   automatic POSIX dependency installation
scripts/install-deps.ps1  automatic Windows dependency installation
scripts/compile.sh    ASDF compile wrapper (calls scripts/compile.lisp)
scripts/compile.lisp  forced ASDF compile/load driver
scripts/build.sh      native build, release package, tar.gz
scripts/install.sh    self-contained POSIX installer
scripts/*.ps1         Windows PowerShell config/compile/build/install scripts
```

The model loop is `chat -> stream text/tool calls -> execute tools -> append
results -> repeat` until the model answers or `agent.max_steps` is exhausted.

## Security

This is a coding agent with local privileges:

- It can run arbitrary shell commands and read/write files as your user. The
  `ask` permission mode adds approval prompts for mutating tools in interactive
  sessions and denies them in non-interactive runs, but there is still no
  sandbox. Use it in repositories you trust and prefer `readonly` when you only
  need analysis.
- API keys are read from the credentials store (`credentials.json`, mode
  `0600`) or the environment. Settings files never contain API keys. `/logout`
  removes the stored key; environment variables remain a fallback.
- Login keys are stored in plaintext in `credentials.json` (private permissions,
  not encrypted). Protect the file and prefer environment variables on shared
  machines.
- Request bodies use a temporary file that the harness chmods to `0600`; it is
  deleted after the request. Headers (including API keys) are passed to `curl`
  through its stdin config, not as command-line arguments.
- Settings, credentials, and session files are written via temporary files
  chmodded to `0600` (best effort; on Windows ACLs are left to the OS) and
  renamed into place.
- ANSI/control sequences from model text and tool summaries are stripped before
  display, to avoid terminal escape injection.
- Session files contain full transcripts (prompts, tool output, source text).
  Treat them as sensitive.
- Tool output, file contents, and repository text are still sent to the model.
  Treat prompts and source trees as untrusted input.

## Testing

The repository includes unit tests and an end-to-end test with local mock
streaming providers. No network or API keys are required.

```sh
make unit          # JSON, settings, providers, agents, thinking, auth, sessions, skills, tools
make integration   # mock OpenAI-compatible + Anthropic loops, CLI commands
make test          # both
make configure     # dependency check + platform.env (POSIX/PowerShell scripts)
make compile       # ASDF compile
make build         # native executable + package
make release       # alias for build
make install       # build then install
make help          # targets, variables, and current platform
```
Run `make help` for platform options and defaults. `OS` and `ARCH` default to
host detection; builds are native to the host SBCL target.

The unit suite exercises the portable timeout watchdog, platform detection,
custom provider login without an API key env var, and file-permission checks
skipped on Windows.

The integration test verifies:

- streaming text and tool-call deltas, plus tool-result round-tripping;
- custom thinking fields for OpenAI-compatible and Anthropic requests;
- model capability gating plus mocked web search/fetch, document parsing, OCR,
  ASR, and TTS tool round-trips;
- built-in agent switching, case-insensitive slash commands, and `/wq` only;
- Workspace/Model TUI lines and Common Harness release identity;
- provider listing hiding models until login, model-list fetch and indexed selection;
- `!` shell execution (without model calls) and shell/path/option completion;
- `@` model prefix replacing `!!`, plus `/copyright` exact-text check;
- new dialog commands (`/new`, `/clean`, `/clear`), custom setting persistence,
  basic shell auto-approval and permission popups;
- fullscreen alternate-screen TUI, bottom status bar, cost updates, live command
  completion, ESC interrupt/F5 retry, thinking blocks + Ctrl+E, settings popup,
  and indexed model choice in PTY tests;
- login/logout credential storage and permissions;
- session save/load/rename/delete/share and skill add/remove;
- update version comparison and mocked release application;
- identity labels, missing-key, and HTTP error reporting.

## Limitations

- No OAuth login flows; API keys only.
- No subagent delegation; built-in/custom agents are switchable primary profiles.
- OpenAI Chat Completions and Anthropic Messages only; no Responses API.
- Image/audio inputs are exposed through the model-gated `ocr_image`,
  `transcribe_audio`, and `text_to_speech` tools and document parsing tools,
  not as generic chat attachments.
- Context compaction is coarse trimming (oldest full turns dropped using a
  rough character-based token estimate), not model summarization.
- Thinking/tool expansion uses the same `Ctrl+E` toggle; with `hide_thinking`
  enabled thoughts start collapsed but can still be revealed.
- `/update` requires network access to GitHub, `curl`, and `tar`; it replaces
  the running executable or source checkout after downloading the latest
  release. `/update` applies a downloaded/staged update and `/restart` relaunches
  it while preserving the conversation. GitHub OAuth is not implemented;
  `/login` uses API keys only.
- Startup performs a background update check (disable with
  `COMMON_HARNESS_NO_UPDATE_CHECK=1`). Current versions show nothing; newer
  releases use a popup, download with a fixed progress line after consent, and
  prompt to apply with `/update`.
- Settings/theme popups and interactive model selection require the fullscreen
  raw TUI; piped/non-TTY runs use line prompts and printed settings.
- PowerShell transport requires `pwsh`/`powershell` on the machine; Windows
  scripts are not executed by the Linux test suite.
- Auto-compaction, prompt history, and terminal progress are functional in the
  TUI and non-interactive runs where applicable; progress OSC markers are only
  emitted in fullscreen raw mode.
- Live character-by-character command completion uses `sb-posix` raw mode on
  POSIX and Win32 console raw input on Windows; non-console or canonical-mode
  streams fall back to line input.
- Built-in cost rates are approximations; verify against your provider or set
  explicit `pricing`/`model_pricing`.
- Model listing depends on each provider's `/models` endpoint; providers that
  do not implement it show a warning after login and keep the configured model.
- Tools run sequentially.
- The skill frontmatter parser is a small YAML subset.
- Command timeouts use `timeout`/`gtimeout` when present and an SBCL watchdog
  thread otherwise; if SBCL was built without thread support and no timeout
  binary exists, commands run unbounded.
- `/login` input is not hidden from terminal echo.
- Windows support uses Win32 console APIs for the fullscreen TUI (raw input,
  completion, UTF-16 output, VT processing) and `cmd.exe`/PowerShell for the
  `bash` tool, with `findstr` as the grep fallback when `rg` is absent.
- `chmod 0600` protections are Unix-only; Windows relies on inherited ACLs.
- PowerShell scripts mirror the POSIX workflow but are not exercised by the
  Linux test suite.
- Update downloads and binary replacement are unit-tested with mocked release
  data; the live GitHub release flow requires a published release and network.
