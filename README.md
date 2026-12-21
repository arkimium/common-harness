> **Notice:** First Official Release "V0.4 Timeless Nascence" will be released at April 2027. As the experimental project, it will have an official name in the future.

# Common Harness

**Common Harness v0.0.5-patch5 - TALOS** is a coding-agent harness written in
Common Lisp (SBCL). It provides a fullscreen terminal chat loop, streaming
model/tool transcripts, native file/search/shell tools, model-gated web and
multimodal tools, multiple provider adapters, agents, plans/TODOs, skills,
sessions, permissions, context control, and self-update.

No Quicklisp dependency: the JSON parser/encoder, SSE handling, HTTP transport
(`curl`), tool loop, and TUI are implemented in this repository using only
SBCL, ASDF/UIOP, and optional system tools.

## Highlights

- **Fullscreen TUI** with live slash/option/shell completion, arrow-highlighted
  Tab completion, closed transcript dialog boxes, right-hand TODO plan sidebar,
  popups, themes, coalesced mouse-wheel scrolling with cached transcript
  wrapping, terminal resize adaptation, ESC interrupt, F5 retry, Windows
  console raw-input completion, mouse text selection with clipboard
  copy/paste (`Ctrl+C`/`Ctrl+V`/right-click), a compact bottom-left current
  agent indicator (`Shift+Tab` to cycle), a bottom-right compact git/project
  toolchain info bar, a Shift+Z Session column with ASCII running/current/
  historical markers, and a fixed header showing the active session title.
- **Plans and TODOs**: `update_plan` writes `PLAN.md` and updates a right-hand
  TODO column; finished items render as `~item~`.
- **Providers**: OpenAI-compatible, Anthropic Message, GitHub Copilot, Gemini,
  OpenRouter, local Ollama/LM Studio, and custom endpoints.
- **Login flow**: Tab after `/login` selects a provider subcommand;
  `/login PROVIDER` verifies the API key, reports whether it is valid, saves
  it, fetches the LLM index, and opens dialogs for the model, thinking level
  (`low`/`high`/`max`), and compute speed (`standard`/`fast`/`ultrafast`).
  Invalid keys show a retry popup; cancelling returns to the main interface.
- **Tools**: file read/write/edit with git-style insertion/deletion diffs for
  LLM writes and edits, glob/grep, shell, skills, plans/TODOs,
  `ask_user` (bottom-docked choice/text/secret prompts driven by the LLM with
  Up/Down selection), plus model-gated `web_search`, `web_fetch`, `parse_file`,
  `ocr_image`, `transcribe_audio`, and `text_to_speech`. On Windows, `auto`
  shell transport runs commands directly through PowerShell so native aliases
  behave as they do in a PowerShell terminal; a shell tool command beginning
  with `!` reports a syntax error.
- **Context and cost**: session cost and context usage start at zero after
  login; cost display and pricing accept USD, CNY, EUR, and GBP. Older
  conversation turns are automatically compressed into a model summary at 70%
  of the context limit by default (customizable, or via `/compress`).
- **Customization**: settings JSON, six built-in agents plus custom agents,
  unlimited skills (`SKILL.md`, including a `/skills` management popup for
  loading and deleting), permission modes, context budget/auto-compaction,
  sessions, themes with dialog box styles, and slash commands.
- **Self-update**: `/update` downloads the matching GitHub release archive
  (or refreshes a source checkout) and `/restart` re-execs with the same
  conversation; `/update force` reinstalls the latest release even at the
  same version.

### What's new in v0.0.5-patch5 (TALOS)

- Installer latest-release lookup no longer depends on a single GitHub API
  request: both installers try the release API, a `gh-proxy.com` mirror of the
  API, the static GitHub Pages `/latest` version file, the
  `releases/latest` redirect, and `gh release view` in order.
- Both installers detect host OS and hardware architecture explicitly
  (including Apple Silicon under Rosetta via `sysctl hw.optional.arm64`,
  Windows `PROCESSOR_ARCHITEW6432`/`RuntimeInformation`, and `uname`), select
  the matching release asset, and report unsupported platforms clearly.
- Intel Mac (`macos-x86_64`) users see a maintenance notice before
  installation: experimental maintenance for this package ends in April 2027.
- Archive and `SHA256SUMS` downloads retry through a configurable mirror
  (`COMMON_HARNESS_RELEASE_MIRROR_PREFIX`, default `https://gh-proxy.com/`)
  when direct `github.com` downloads fail.
- GitHub Pages now publishes `/latest` (derived from `+version+`) for installer
  fallback; currency conversion rates were updated (`CNY 6.7`, `EUR 0.94`,
  `GBP 0.78`).

### What's new in v0.0.5-patch4 (TALOS)

- Compact bottom-right git info: `branch [short-sha]` plus `M:` working-tree
  changes (`+insertions`/`-deletions` when nonzero) and `P:` unpushed commit
  count; `M` and `P` are hidden when zero. Example:
  `main [6e4f817] · M: 1 -1 · P:1`.
- The help hint now names the quit command: `/wq quit`.
- Session storage management: saved sessions older than 30 days are deleted
  automatically at startup and on session listing; configure with
  `session_retention_days` (`0` disables auto-deletion). Bare `/session` lists
  current plus historical conversations; `/session cleanup` prunes expired
  files manually.
- `Shift+Z` toggles a left-hand Session column showing the current/running
  session and saved past conversations. The running session uses an ASCII
  spinner (`[|]`, `[/]`, `[-]`, `[\]`), the idle current session uses `[>]`,
  and saved sessions use `[.]`.
- The fixed fullscreen header now includes `Session: <title>` alongside the
  Common Harness release line and Workspace.

### What's new in v0.0.5-patch3 (TALOS)

- Fixed `!cd` / `!chdir` / `!Set-Location` failing in standalone Windows
  executables with `Don't know how to REQUIRE SB-POSIX`: workspace directory
  changes now call the Win32 `SetCurrentDirectoryW` API directly instead of
  UIOP's `chdir`, which lazily requires SBCL contribs not bundled with release
  binaries.

### What's new in v0.0.5-patch2 (TALOS)

- `!` commands cooperate with the harness: `!cd` / `!chdir` /
  `!Set-Location` update the active Workspace (including `!cd target && cmd`
  and `!cd -`), and pure `cd` no longer prints shell output.
- External command output (PowerShell/`!` commands) uses UTF-8 console
  encoding, trims trailing padding/wrapping whitespace, drops stray leading
  blanks, and collapses duplicate blank lines; slash-command rendering trims
  trailing spaces and preserves compact line spacing.
- The bottom bar shows only `current: <agent>` on the left (`Shift+Tab`
  cycles agents), and moves git plus the **current project's** language
  environments to the right. Toolchain detection uses project files
  (`package.json`, `pyproject.toml`, `go.mod`, `Cargo.toml`, `pom.xml`,
  `pubspec.yaml`, etc.) instead of listing every installed runtime.
- Clipboard and mouse support: drag-select transcript text to copy, `Ctrl+C`
  copies the selection/input/last message, `Ctrl+V` or right-click pastes,
  and bracketed paste is handled in the main input and modal fields.
- LLM file writes/edits render git-style diffs (`---`/`+++`, `@@` hunks,
  green `+` insertions, red `-` deletions, and `+N -M` summary stats).

### What's new in v0.0.5-patch1 (TALOS)

- Mouse-wheel scrolling coalesces queued wheel events and caches wrapped
  transcript lines, making history scrolling responsive.
- Permission prompts are titled `Permissions Required`, dock at the bottom of
  the TUI, and add an `a` always-allow hotkey scoped to the current
  conversation (cleared when switching/clearing conversations). LLM-driven
  multi-option questions use the new bottom-docked `ask_user` tool with
  Up/Down selection, custom answers, and masked secret input.
- Tool activity now renders as `Executing` (including `bash`); thinking and
  executing colors are darker, assistant output is brighter/bold, and
  thinking/executing default to ASCII boxes while assistant replies use
  rounded boxes.
- `/settings` provider and model rows open indexed choosers (fetching the
  provider model index) and require confirmation before changing the displayed
  provider/model or persisted model.
- Separate `fast_mode`/`ultrafast_mode` selections are merged into one
  `compute_speed` (`standard`/`fast`/`ultrafast`) option in `/settings` and
  `/settings set compute_speed`; legacy keys remain readable/persisted.
- `skill0` only introduces Common Harness when the user asks who it is, never
  on the first turn or a greeting.
- The `/settings` popup renders on a themed background color with the rest of
  the TUI dimmed behind it.
- The bottom-left bar lists built-in agents with the current one highlighted;
  `Shift+Tab` cycles agents, and planner replies end with a reminder to switch
  to `expert` before executing the plan.
- The bottom-center bar shows the current git branch, commit count, unpushed
  commit count (or `no upstream`), and installed versions of Node.js, Python,
  Java, Go, Rust, Ruby, PHP, Swift, Dart, Flutter, and MATLAB, refreshed in the
  background.

### What's new in v0.0.5 (TALOS)

- Official v0.0.5 release, codename **TALOS**.
- Fixed duplicate skill warnings when the same skill path is discovered twice;
  duplicate directory/file paths are ignored silently. Skills are scanned
  recursively with no cap on how many can load. Added a `/skills` popup to
  reload/load skills from a path and delete managed skills.
- Terminal title shows `>_ Common Harness`, animates
  `>_Common Harness | Initiate Agent Session...` during dialogue, and shows
  `>_Common Harness | Mission Accomplished.` when the dialogue finishes.
- Added the `update_plan` tool: writes markdown to `PLAN.md`, updates a
  right-column TODO sidebar in the fullscreen TUI, and renders completed items
  wrapped in tildes (`~item~`). Planner agent can create plans.
- Compact tool activity displays `Running Command: ...` while running and
  `OK, <time>`/`FAILED, <time>` when finished; `Ctrl+E` toggles detailed tool
  output live during a turn, including running commands.
- Windows `auto` transport now sends commands directly to PowerShell so
  PowerShell aliases work (`mkdir`, `gci`, `sls`, etc.), with an expanded
  alias completion catalog. Shell tool commands starting with `!` report a
  syntax error (for example `!mkdir workspace`).
- Polished transcript dialog boxes with closed right borders, consistent
  padding, and themed headers.

### What's new in v0.0.4-patch5 (NASCENSE-3)

- Windows temp directory now defaults to `~/AppData/Local/Temp/` under the
  user's home directory; set `COMMON_HARNESS_TEMP_DIR` to override it.
- HTTP request-body and update temp files use the runtime home-temp default
  without falling back to the current working directory for HTTP bodies.

### What's new in v0.0.4-patch4 (NASCENSE-3)

- LLM HTTP request bodies now use a runtime-resolved temporary file instead of
  UIOP's build-time cached temporary directory, fixing `C:\Users\RUNNER~1`
  failures during model requests after login.
- Request-body temp files are removed after each request.

### What's new in v0.0.4-patch3 (NASCENSE-3)

- New settings default to `User` and `Assistant` identity labels.
- Windows update temp resolution no longer falls back to UIOP's build-time
  path, and falls back to the executable or working directory if the configured
  temp location cannot be created.
- `/update force` is offered in completion and runs regardless of the tool
  permission mode.
- Update/confirmation popups select with Up/Down keys instead of Left/Right.
- Installations older than v0.0.4-patch2 (including v0.0.4 and
  v0.0.4-patch1) need a one-time reinstall because their packaged updater still
  uses the build runner's temp path.

### What's new in v0.0.4-patch2 (NASCENSE-3)

- Bottom-right context/cost usage stays hidden until login completes, then
  starts at zero (including keyless providers after `/login`).
- Windows `/update` resolves the temp directory at runtime instead of the
  build-time path, clears stale extraction output, replaces the running
  executable safely, and supports `/update force`.

### What's new in v0.0.4-patch1 (NASCENSE-3)

- Windows `/update` replaces the running `cm.exe` by renaming the old image
  aside before moving the new binary into place, restoring it on failure.
- `-patchN` tags publish as stable GitHub releases so `/update` and the
  installers resolve them as the latest release.

### What's new in v0.0.4 (NASCENSE-3)

- API key verification during `/login` with valid/invalid messages and a
  re-entry popup (cancelling returns to the main interface).
- Automatic conversation compression at a customizable percentage of the
  context limit (default 70%), plus manual `/compress`.
- Session cost/context display reset to zero on login; USD/CNY/EUR/GBP cost
  display and pricing currencies.
- Mouse-wheel scrolling, PgUp/PgDn navigation for vertical option lists,
  Left/Right for horizontal option lists, and arrow-highlighted Tab completion.
- Additional themed dialog box styles (`rounded`, `square`, `double`, `heavy`,
  `dashed`, `ascii`) and themed Common Harness header styling.
- Banner skill summary shows the skill name for one skill or `N skills loaded`
  for two or more.
- Bug fixes: DeepSeek `/v1` base URL, Windows atomic config saves, Windows
  timeout handling, PowerShell syntax detection, and settings modal editing.

## Install

### Pre-built binaries (recommended)

Pre-built binaries are published on the
[GitHub Releases page](https://github.com/arkimium/common-harness/releases).
Each release archive contains only the pre-built executable (`cm` or
`cm.exe`), the bundled `skills/` directory, and a default `settings.json`.
Assets are named `common-harness-<version>-<os>-<arch>.tar.gz` (POSIX) or
`.zip` (Windows), with `SHA256SUMS` published alongside them.

| Platform | Pre-built asset | Installer |
| --- | --- | --- |
| Linux x86_64 / arm64 / x86 / arm | `linux-x86_64`, `linux-arm64`, `linux-x86`, `linux-arm` `.tar.gz` | `install` |
| Linux ppc64le / riscv64 / loongarch64 | `linux-ppc64le`, `linux-riscv64`, `linux-loongarch64` `.tar.gz` | `install` |
| macOS x86_64 (Intel) / arm64 (Apple Silicon) | `macos-x86_64`, `macos-arm64` `.tar.gz` | `install` |
| Windows x86_64 / arm64 | `windows-x86_64`, `windows-arm64` `.zip` | `install.ps1` |
| Other SBCL targets (BSD, etc.) | build from source | `scripts/build.sh` / `scripts/build.ps1` |

POSIX (Linux/macOS; `curl`, `tar`):

```sh
curl -fsSL https://arkimium.github.io/common-harness/install | sh

# Pin a version or customize the install:
curl -fsSL https://arkimium.github.io/common-harness/install \
  | sh -s -- --version 0.0.5-patch5 --prefix "$HOME/.local"
```

Windows PowerShell:

```powershell
irm https://arkimium.github.io/common-harness/install.ps1 | iex

# Pin a version or customize the install:
& ([scriptblock]::Create((irm https://arkimium.github.io/common-harness/install.ps1))) `
  -Version 0.0.5-patch5 -Prefix "$env:LOCALAPPDATA\Programs\common-harness"
```

The install scripts served from GitHub Pages are generated from
`scripts/install-release.sh` and `scripts/install-release.ps1`. Both release
installers detect the host OS and hardware CPU architecture, resolve the latest
stable GitHub release when `--version`/`-Version` is omitted (API, mirror,
GitHub Pages `/latest`, `releases/latest` redirect, and `gh` fallbacks),
download the matching asset (retrying via `https://gh-proxy.com/` when direct
GitHub download fails), verify `SHA256SUMS` when available, install
`cm`/`cm.exe`, and copy the packaged `settings.json` and `skills/` only when
those files do not already exist. On an Intel Mac (`macos-x86_64`) the
installer prints the April 2027 experimental-maintenance notice before
installation; Apple Silicon Macs and Rosetta shells resolve `macos-arm64`.
Pre-releases are not returned by GitHub's "latest" endpoint, so pass their
exact version (for example `0.0.3-rc2`). Use `--dry-run`/`-DryRun` to inspect
the detected platform and URL without downloading. Supported overrides include
prefix, config directory, OS/arch, release API URL, latest-version URL,
mirror prefix, and download base URL (environment variables are documented in
the script help).

Default install locations:

- POSIX: `~/.local/bin/cm` (uses `$PREFIX/bin` when `PREFIX` is set)
- Windows: `%LOCALAPPDATA%\Programs\common-harness\bin\cm.exe`
- Config: `~/.config/common-harness` (`$XDG_CONFIG_HOME/common-harness` on
  Unix), `%APPDATA%\common-harness` on Windows, or
  `$COMMON_HARNESS_CONFIG_DIR`

### From source

Requirements:

- SBCL 2.x (tested with 2.6.11) on Linux, macOS, Windows, or a BSD
- `curl` for provider requests and downloads
- A shell for the `bash` tool (`/bin/sh` on Unix, `cmd.exe`/PowerShell on
  Windows)
- Optional: `rg` (ripgrep) for faster `grep`, `timeout`/`gtimeout`, `pdftotext`
  (PDF extraction fallback is built in), `tesseract` (OCR fallback)

Missing SBCL/curl are installed automatically by the config scripts and
`make build` using the host package manager (apt-get, dnf, yum, pacman, zypper,
apk, brew, pkg, pkg_add, pkgin, xbps-install, eopkg on POSIX;
winget/scoop/Chocolatey on Windows). Disable with
`COMMON_HARNESS_NO_INSTALL_DEPS=1` or `--no-install-deps`.

```sh
git clone https://github.com/arkimium/common-harness.git
cd common-harness
make build                    # builds dist/cm and dist/release/... archive
./dist/cm --version           # Common Harness v0.0.5-patch5 - TALOS

# Run directly from source without building an executable:
export DEEPSEEK_API_KEY=...
sbcl --script run.lisp
# or:
make run
```

Windows PowerShell:

```powershell
.\scripts\build.ps1 -Clean
.\dist\cm.exe --version
```

### Build and install scripts

| Script | Purpose |
| --- | --- |
| `scripts/install-release.sh` / `.ps1` | Download and install a published pre-built release for the detected OS/arch; published as `/install` and `/install.ps1` on GitHub Pages |
| `scripts/config.sh` / `.ps1` | Detect platform, verify/auto-install dependencies, write `build/platform.env` |
| `scripts/compile.sh` / `.ps1` | Compile all Lisp sources through ASDF |
| `scripts/build.sh` / `.ps1` | Build a native executable and package `dist/release/` archive (binary, `skills/`, `settings.json` only) |
| `scripts/install.sh` / `.ps1` | Install from a local build/package directory and create initial config |
| `scripts/install-deps.sh` / `.ps1` | Install missing SBCL/curl via the host package manager |

`Makefile` targets: `run`, `configure`, `compile`, `build`, `release`,
`install`, `unit`, `integration`, `test`, `clean`, `help`. Useful variables:
`OS=linux|macos|windows|freebsd|...`,
`ARCH=x86_64|arm64|x86|arm|ppc64le|riscv64|loongarch64|...`,
`SBCL=PATH`, `PREFIX=DIR`, `CONFIG_DIR=DIR`, `CLEAN=1`, `NO_PACKAGE=1`. SBCL
builds native executables only; run builds on the target OS/architecture (or
in the CI release matrix, which runs Linux secondary architectures inside
QEMU Docker containers).

## First run

Interactive TTY sessions open a fullscreen UI. On first start, a settings file
is created at the platform default path if missing (or copy
`settings.example.json`). Choose a provider and log in:

```text
/login openai                  fetch models, choose model, thinking, and speed
/login openai sk-...           store an API key first, then choose options
/login                         list providers and login status only
/provider                      switch provider
/model INDEX|ID                choose from fetched models or set any model ID
/capabilities                  show active model capabilities and enabled tools
/wq                            exit
```

You can also use environment variables such as `OPENAI_API_KEY`,
`DEEPSEEK_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, etc., and
`COMMON_HARNESS_PROVIDER`, `COMMON_HARNESS_MODEL`, `COMMON_HARNESS_SETTINGS`.
Non-interactive example:

```sh
cm --provider deepseek --prompt "list the Lisp files"
# or from source:
sbcl --script run.lisp --provider deepseek --prompt "list the Lisp files"
```

## Model support

### Built-in providers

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

Aliases are accepted (`z.ai`/`glm`/`zhipu` → `zai`, `lmstudio` →
`lm-studio`, `moonshot` → `kimi`, etc.). Defaults may drift; override with
`/model` or settings. Only streaming Chat Completions/Messages adapters are
implemented; OAuth login is not supported (API keys only).

### Login and credentials

- `/login` alone lists providers and status (`logged in (stored key)`,
  `logged in (environment key)`, `not logged in`, `no API key required`) and
  hides models until login.
- Tab after `/login` selects a provider subcommand (for example
  `/login deepseek`). `/login PROVIDER` asks for the API key (when required),
  displays `Verifying API Key...`, validates it against the provider, and on
  success displays `Your PROVIDER API Key is valid! Saving to the configuration
  file`, saves the key, fetches the LLM index, and presents dialogs for the
  model, thinking level, and compute speed. Fullscreen TUI uses centered
  picker dialogs, bottom-docked permission and `ask_user` prompts, and a
  layered `/settings` panel; line-based interactive terminals use prompts;
  piped scripts keep defaults.
- An invalid key (HTTP 401/403) displays `Your PROVIDER API Key is invalid.
  Please re-enter the API Key or switch another provider to log in.` and opens
  a popup to re-enter the key. Cancelling the popup returns to the main
  interface without saving or switching providers.
- Keys are stored in `<settings-dir>/credentials.json` (`0600` on POSIX);
  `settings.json` never contains API keys. Stored keys take precedence over
  environment variables; `/logout [PROVIDER]` removes a stored key.
- Local keyless providers (`ollama`, `lm-studio`) skip the API key prompt.
- When a provider is not logged in, the bottom-left status shows
  `not logged in • run /login to get started` instead of model information.
- After login, the status bar shows context usage and session cost, both
  initialized to zero.

### Thinking, speed, and context

- Thinking levels: `low`, `high`, `max` (`/thinking [LEVEL]`). Mapped to
  `reasoning_effort` for OpenAI-compatible providers, `thinking` fields for
  Z.AI, and `budget_tokens` for Anthropic; `none` providers still receive
  guidance in the system prompt.
- Compute speed: `standard`, `fast`, `ultrafast` selected through the single
  `/settings` **Compute speed** option or `/settings set compute_speed VALUE`
  (persisted as `compute_speed` with legacy `fast_mode`/`ultrafast_mode`
  compatibility, shown in the status bar, included in prompt guidance).
  Provider and model rows in `/settings` fetch the provider model index and
  require confirmation before changing the displayed provider or model.
- Context: `agent.context_length` (default `128000`), `agent.max_tokens`,
  `auto_compaction` (default on), and automatic compression. Compression
  summarizes older complete turns into a model summary when context usage
  reaches `compression_threshold` percent of the limit (default `70`,
  customizable via `/settings` or `/settings set compression_threshold N`);
  `compression` accepts `auto`, `on`, or `off`, and
  `compression_keep_turns` / `compression_max_tokens` tune recent turns kept
  verbatim and the summary size. Use `/compress` to compress manually and
  `/context [TOKENS]` to inspect or change the budget.
- Cost: session usage accumulates provider pricing in USD and displays in the
  configured currency (`currency`: `USD`, `CNY`, `EUR`, or `GBP`). Provider
  and model pricing overrides accept an optional `"currency"` field with the
  same four currencies; built-in conversion rates are approximations.
- Non-model output: warnings, errors, command output, and login
  notifications render in a separate feedback area outside the conversation
  transcript and are never added to the model context.

### Themes

Set the TUI palette with `/settings set theme NAME` or the settings popup
(`/settings`). Built-in themes:

`nascence` (default), `ocean`, `forest`, `amber`, `mono`, `light`, `github`,
`dracula`, `gruvbox`, `iceberg`, `moonfly`, `night-owl`, `nightly`,
`tokyo-night`, `afterglow`, `the-foundation` (The Foundation, Arknights:
Endfield: `#002FA7`, `#F0F4FA`, `#CDB272`, `#BC1C26`), `endfield`
(`#F2C900`, `#D6DCE5`, `#1B1F26`, `#5C687A`), and `rhodes-island`
(light blue, hazard yellow, and white). Names are case-insensitive and spaces
are accepted (`Tokyo Night`, `Night Owl`, `The Foundation`, `Rhodes Island`).
Modern palettes emit 24-bit ANSI truecolor sequences.

Themes also style every dialog box (user messages, assistant replies,
reasoning, tools, modals, and the `You` input box at the bottom) and the
`Common Harness` header line. Dialog boxes have closed right borders,
consistent wrapping/padding, and themed headers. Built-in dialog box styles
are `rounded`, `square`, `double`, `heavy`, `dashed`, and `ascii`; each theme
selects a default style and `/settings set dialog_style NAME` (or `theme` to
follow the active theme) overrides it. By default (`dialog_style = theme`),
thinking and executing boxes use ASCII borders while assistant replies use
rounded boxes; thinking/executing colors are darker and assistant text is
brighter bold for contrast. The `/settings` popup layers a themed background
panel over a dimmed TUI.

### Model capabilities

Capabilities are model-specific; only capable models receive the matching
tool schemas and prompt instructions.

| Capability | Tool | Behavior |
| --- | --- | --- |
| `search` | `web_search` | Search the web (DuckDuckGo HTML endpoint; override with `COMMON_HARNESS_SEARCH_URL`) and return titles/URLs/snippets |
| `fetch` | `web_fetch` | Fetch an HTTP(S) URL and return extracted text |
| `file-parse` | `parse_file` | Extract text from text, HTML, XML, PDF (`pdftotext` or built-in fallback), DOCX, XLSX, PPTX, EPUB, and RTF |
| `ocr` | `ocr_image` | OCR an image using the active model's vision request or `tesseract` |
| `asr` | `transcribe_audio` | Transcribe audio via the provider `/audio/transcriptions` endpoint |
| `tts` | `text_to_speech` | Synthesize speech via `/audio/speech` and save the audio file |

Built-in rules enable:

- Gemini, GPT-6/GPT-5/GPT-4o, Qwen, MiniMax: `search`, `fetch`, `file-parse`,
  `ocr`, `asr`, `tts`
- Claude, Kimi, GLM, Grok, Big Pickle: `search`, `fetch`, `file-parse`, `ocr`
- DeepSeek, GPT-OSS: `search`, `fetch`, `file-parse`
- Gemma/Llama: `file-parse`

Override per provider with `capabilities` and `model_capabilities` (including
`"*"`), and set `asr_model`, `tts_model`, `ocr_model` in settings. Harness
warnings (tool truncation, capability failures), errors, and login or command
notifications are shown in the TUI feedback area and are never included in
the model conversation context.

## Customization

Settings resolve in this order: `--settings PATH`, `COMMON_HARNESS_SETTINGS`,
`./settings.json`, then the platform default config path. A minimal file is
created if absent. Example:

```json
{
  "provider": "deepseek",
  "identity": { "user": "User", "assistant": "Assistant" },
  "agent": {
    "name": "expert",
    "thinking": "high",
    "context_length": 128000,
    "max_steps": 24,
    "max_tokens": 8192
  },
  "permissions": "ask",
  "theme": "nascence",
  "currency": "USD",
  "dialog_style": "theme",
  "auto_compaction": true,
  "compression": "auto",
  "compression_threshold": 70,
  "compression_keep_turns": 2,
  "compression_max_tokens": 1024,
  "session_retention_days": 30,
  "transport": "auto",
  "compute_speed": "standard",
  "tools": { "timeout_seconds": 120, "max_output_chars": 30000 },
  "providers": {
    "local": {
      "api": "openai",
      "base_url": "http://127.0.0.1:8080/v1",
      "model": "my-coder",
      "api_key_required": false,
      "thinking_style": "none",
      "stream_usage": false,
      "capabilities": ["search", "file-parse"],
      "model_capabilities": { "vision-model": ["ocr", "tts"] },
      "asr_model": "whisper-1",
      "tts_model": "tts-1",
      "ocr_model": "vision-model"
    }
  }
}
```

Common settings: `identity`, `agent` (`name`, `thinking`, `context_length`,
`max_steps`, `max_tokens`, `temperature`), `permissions`/`permission_mode`
(`ask`, `allow`, `readonly`), `theme`, `currency` (`USD`, `CNY`, `EUR`, `GBP`),
`dialog_style` (`theme`, `rounded`, `square`, `double`, `heavy`, `dashed`,
`ascii`), `auto_compaction`, `compression` (`auto`, `on`, `off`),
`compression_threshold`, `compression_keep_turns`, `compression_max_tokens`,
`notices`, `warnings`, `hide_thinking`, `http_idle_timeout`,
`session_sharing`, `session_retention_days` (default `30`; `0` disables
auto-deletion), `transport` (`auto`, `posix`, `powershell`, `cmd`),
`steering_mode`, `follow_up_mode`, `terminal_progress`, `prompt_history`,
`compute_speed` (`standard`, `fast`, `ultrafast`; legacy `fast_mode` and
`ultrafast_mode` are still accepted), `tools`, and `agents`. Provider overrides
support `api` (`openai`/`anthropic`), `base_url`, `model`, `label`,
`api_key_env`/`_envs`, `api_key_required`, `max_tokens_param`,
`echo_reasoning`, `thinking_style` (`reasoning_effort`, `zai`, `thinking`,
`none`), `stream_usage`, `pricing`/`model_pricing` (optional `"currency"` of
`USD`, `CNY`, `EUR`, or `GBP`), `headers`, `capabilities`,
`model_capabilities`, `asr_model`, `tts_model`, and `ocr_model`.

### Agents

| Agent | Purpose | Tool access |
| --- | --- | --- |
| `expert` (default) | End-to-end coding work | all tools |
| `planner` | Produce ordered, executable plans | read-only + `update_plan` |
| `general` | General-purpose work | all tools |
| `explorer` | Locate and summarize code with file:line refs | read-only |
| `toolmaker` | Build, repair, and verify tools/scripts | all tools |
| `teacher` | Explain code/concepts without edits | read-only |

Switch with `/switch NAME`, `/agents`, or `Shift+Tab` in the fullscreen input
(the bottom-left bar shows only `current: <agent>`, and `Shift+Tab` cycles the
built-in agents in order). Custom agents can be defined under `agents` in
settings with `description`, `prompt`/`system`, and `tools`. Subagent
delegation is not implemented. When the planner agent finishes a reply, the
TUI reminds you to switch to `expert` before executing the plan.

### Permissions, skills, and sessions

- Permission modes: `ask` (default; prompts before mutating tools/sensitive
  shell commands in interactive sessions, denies in non-interactive runs),
  `allow` (no confirmation), `readonly` (no write/edit tools; sensitive shell
  commands denied). Basic read-only shell commands auto-run in `ask`/`readonly`.
  Fullscreen permission prompts dock at the bottom, navigate with Up/Down or
  `y`/`n`, and support `a` to always allow that tool for the current
  conversation only (cleared by `/new`, `/session new|load`, `/clean`, and
  `/clear`). LLM-initiated questions use the `ask_user` tool, which also docks
  at the bottom with Up/Down option selection, custom answers, and masked
  secret input.
- Skills live in `<settings-dir>/skills/<name>/SKILL.md` (plus built-in
  `skill0`, which only introduces Common Harness when the user explicitly asks
  who it is), with nested directories scanned recursively and no limit on the
  number of skills loaded. The same directory/file path discovered twice is
  ignored silently. In fullscreen mode `/skills` opens a management popup
  (`↑/↓` navigate, `Enter` load/reload, `l` load from path, `d` delete managed
  skill, `r` reload all, `Esc` close); non-fullscreen and direct commands are
  `/skills`, `/skills reload`, `/skills add|load PATH`, `/skills remove NAME`,
  and `/skill NAME`. The banner displays the skill name when one skill is
  loaded, or `N skills loaded` when two or more are loaded. Frontmatter
  supports a small top-level YAML subset.
- Sessions are private JSON transcripts under `<settings-dir>/sessions/`.
  Saved sessions older than `session_retention_days` (default 30) are removed
  automatically at startup/listing; `0` disables cleanup. Bare `/session`
  (and `/session list`) lists current plus historical conversations. Manage
  with `/sessions`, `/session new|save|load|delete|rename|share|cleanup`,
  `/new`, `/clean`, `/clear`. Session sharing requires `session_sharing`
  enabled. In the fullscreen TUI, `Shift+Z` toggles a left-hand Session column
  showing the active/running session (ASCII spinner while running) and past
  saved sessions; the fixed top header shows `Session: <title>`.

### Tools and commands

Tools: `bash`, `read_file`, `write_file`, `edit_file`, `glob`, `grep`, `skill`,
`update_plan`, `ask_user`, and the capability-gated tools above. `write_file`
and `edit_file` attach a unified diff to the tool entry: expanded output shows
`---`/`+++` headers, `@@` hunks, green `+` insertions, red `-` deletions, and a
`+N -M` summary (collapsed rows keep the stats). `update_plan` writes a
markdown plan (default `PLAN.md`) and drives the right-hand TODO sidebar;
completed items render as `~item~`. Tool output is capped; harness warnings
stay out of model context. Command timeout uses `timeout`/`gtimeout` when
available or an internal watchdog. On Windows, `auto` transport runs commands
through PowerShell so aliases work natively; shell tool commands beginning
with `!` report a syntax error instead of running.

Common commands: `/help`, `/login`, `/logout`, `/provider`, `/model`,
`/thinking`, `/capabilities`, `/context`, `/permissions`, `/switch`,
`/agents`, `/settings`, `/identity`, `/skills [manage]`, `/skill`, `/sessions`,
`/session`, `/new`, `/compress`, `/clean`, `/clear`, `/update [check|force]`,
`/restart`, `/reload`, `/copyright`, `/wq`; `!COMMAND` runs a local shell
command, `@TEXT` sends text literally, `//text` sends a literal leading slash.
Leading `!cd` / `!chdir` / `!Set-Location` commands update the harness
Workspace (relative paths, `~`, `$HOME`, quoting, `!cd -`, and chains such as
`!cd sub && ls`), without printing shell directory output for a pure `cd`.
Shell output is UTF-8 normalized (CRLF handled, trailing padding trimmed,
duplicate blank lines collapsed) and slash-command output preserves compact
line spacing. Slash and option completion is live: Enter/Tab applies
completions, the highlighted item is marked with `▸`, and Tab cycles matches.
Option and confirmation popups (model/thinking/speed/settings/update/skills)
navigate with Up/Down or PgUp/PgDn. Slash commands run locally and are not
gated by the model tool permission mode. `Ctrl+E` toggles detailed thinking
and tool output live, including while a command is running; compact command
output shows `Executing: ...`, then `OK, <time>` or `FAILED, <time>`. The
conversation scrolls with the mouse wheel (queued wheel events are coalesced
and transcript wrapping is cached), PgUp/PgDn, or Ctrl+Up/Down. Dragging with
the left mouse button selects and copies transcript text; `Ctrl+C` copies the
selection, current input, or last message, `Ctrl+V` (or right-click) pastes
into the input or a modal text field, and bracketed paste is supported. The
bottom-left bar shows `current: <agent>` (`Shift+Tab` cycles agents), and the
bottom-right bar shows compact git state (`branch [sha]`, working-tree changes
`M:` and unpushed commits `P:`, omitting zero values) plus only the language
environments detected for the current project. `Shift+Z` toggles the left
Session column; the fixed header includes the current session title.
Run
`/help` in the app or `cm --help` for CLI options (`--provider`, `--model`,
`--agent`, `--thinking`, `--context-length`, `--permissions`, `--settings`,
`--skills-dir`, `--prompt`, `--no-color`, `--resume-file`, `--version`).

## Architecture

```text
run.lisp              ASDF loader + argv
build.lisp            native executable builder (dist/cm)
common-harness.asd    ASDF system definition
src/package.lisp      package
src/util.lisp         conditions, strings, paths, ANSI sanitization, encoders
src/platform.lisp     OS/arch detection, config paths, executable lookup, argv
src/win32.lisp        Windows console raw input, UTF-16 output, terminal size, VT
src/json.lisp         dependency-free JSON reader/writer
src/commands.lisp     slash-command metadata, options, completion helpers
src/agents.lisp       built-in/custom agent profiles and tool allowlists
src/credentials.lisp  private API-key store
src/settings.lisp     provider catalog, capabilities, settings persistence
src/skills.lisp       SKILL.md discovery/frontmatter and skill management
src/http.lisp         curl transport: JSON, SSE streaming, multipart, downloads
src/tools.lisp        tool schemas/execution, shell capture, parsing, OCR/media
src/providers.lisp    OpenAI Chat Completions + Anthropic Messages adapters
src/sessions.lisp     session JSON persistence and listing
src/ui.lisp           fullscreen TUI, transcripts, status bar, modals, input
src/update.lisp       GitHub release check and binary/source self-update
src/agent.lisp        system prompt, trimming, permissions, tool loop
src/main.lisp         CLI, REPL, slash commands
scripts/*.sh|*.ps1    dependency, config, compile, build, install, release scripts
tests/                unit (Lisp) and mocked end-to-end (Python) tests
```

Model loop: `chat -> stream text/tool calls -> execute tools -> append
results -> repeat` until the model answers or `agent.max_steps` is reached.
The conversation transcript contains only user prompts, assistant output,
thinking, and tool activity; system feedback (warnings, errors, command
output, and login notifications) is stored separately and never enters the
model context.

Data locations (defaults):

- Settings: `~/.config/common-harness/settings.json` or
  `%APPDATA%\common-harness\settings.json`
- Credentials: `<settings-dir>/credentials.json`
- Sessions: `<settings-dir>/sessions/`
- Skills: `<settings-dir>/skills/`
- Update staging: platform temp directory

Security: this is a local coding agent with shell/file privileges and no
sandbox. `ask` adds approvals but is not isolation. API keys are stored in
plaintext JSON with private permissions (not encrypted); prefer environment
variables on shared machines. Request headers are passed to `curl` via stdin,
not argv, and temporary request bodies are private. ANSI/control sequences
from model/tool text are stripped before display. Session transcripts contain
sensitive source and tool output.

## OS and platform support

| OS | Architectures | Pre-built release | Source build | TUI / shell notes |
| --- | --- | --- | --- | --- |
| Linux | `x86_64`, `arm64`, `x86`, `arm` (armv7), `ppc64le`, `riscv64`, `loongarch64` | Yes (GitHub Actions) | Yes | POSIX raw `sb-posix` TUI, `/bin/sh` tool |
| macOS | `x86_64` (Intel), `arm64` (Apple Silicon) | Yes (GitHub Actions) | Yes | POSIX raw TUI, `/bin/sh` tool |
| Windows | `x86_64`, `arm64` | Yes (GitHub Actions) | Yes | Win32 console raw-input TUI, PowerShell/cmd tool transport |
| FreeBSD/OpenBSD/NetBSD/DragonFly/Solaris | SBCL-supported | Not published | Yes (native SBCL) | POSIX scripts; ANSI TUI |

- SBCL native executables cannot be cross-compiled; run builds on the target
  platform. The `Release` GitHub Actions workflow builds eleven pre-built
  assets on `v*` tag pushes: native runners for Linux/macOS/Windows x86_64 and
  arm64, plus QEMU-emulated Debian containers for Linux x86, arm, ppc64le,
  riscv64, and loongarch64 (using `ghcr.io/loong64/debian:forky` for loong64
  with SBCL installed from Debian unstable, and Debian bookworm for armhf
  where sid no longer ships SBCL). Each archive is validated to contain only
  the binary, `skills/`, and `settings.json` before publishing;
  `scripts/install-release.sh`/`.ps1` select the matching asset and verify
  checksums. Pre-release tags (for example `-rcN`) are published as GitHub
  pre-releases with `--latest=false`; `-patchN` releases are stable latest.
- Windows console support uses Win32 APIs for raw key input, UTF-16 output,
  terminal sizing/resize, and VT processing, so live completion and popups
  work there too. Optional `rg` is recommended; otherwise Windows `grep` uses
  `findstr` and Unix uses `grep -E`.
- Live completion uses raw mode where available; non-TTY/canonical streams
  fall back to line input. `chmod 0600` enforcement is Unix-only; Windows relies
  on inherited ACLs for credential/settings files.
- `install-deps.sh`/`.ps1` install missing SBCL/curl via the host package
  manager during configuration/build (disable with
  `COMMON_HARNESS_NO_INSTALL_DEPS=1` or `--no-install-deps`).
- The TUI enables terminal mouse reporting (`1000`/`1006`) on POSIX terminals
  while fullscreen and maps wheel events to conversation scrolling; Windows
  consoles read `MOUSE_EVENT_RECORD` wheel events through Win32 console input
  mode.

## Testing

Tests require no network or API keys; Python integration tests use local mock
streaming providers.

```sh
make unit          # Lisp unit tests
make integration   # mocked OpenAI/Anthropic loops, tools, TUI, commands
make test          # both
```

The integration suite covers streaming/tool round-trips, thinking fields,
capability tools (search/fetch/parse/OCR/ASR/TTS), agents, TUI/fullscreen and
resize behavior, API key verification and re-entry, model selection,
context compression, currency and UI settings, permissions, sessions, skills,
completion, mouse/settings hotkeys, and mocked update flows.

## Limitations

- API-key login only; no OAuth flows, no OpenAI Responses API, no subagent
  delegation.
- Image/audio support is through model-gated tools, not generic chat
  attachments. Automatic compression summarizes older turns with the active
  provider before coarse oldest-turn trimming applies.
- Model listing depends on provider `/models` endpoint; failures warn and keep
  the configured model. Built-in prices are approximations.
- `/login` uses the API key prompt without hiding typed input from terminal
  echo; prefer environment variables on shared terminals. API key validation
  depends on the provider's `/models` endpoint; network or server errors other
  than HTTP 401/403 abort login without saving.
- Tools run sequentially. The skill frontmatter parser is a small YAML subset.
- PowerShell scripts mirror the POSIX workflow; Windows TUI uses Win32 console
  APIs and was verified separately from the POSIX test suite.
- Command timeouts use external `timeout`/`gtimeout` when present or an SBCL
  watchdog thread; without either, commands run unbounded.
- `/update` requires network access to GitHub, `curl`, and `tar` (or `unzip`/
  PowerShell for zip archives); `/update force` reinstalls the latest release.
  Startup performs a background update check; disable with
  `COMMON_HARNESS_NO_UPDATE_CHECK=1`.

## Copyright and license

Copyright (C) 2026 Constantine Cayde. Licensed under the **GNU Affero General
Public License v3.0 (AGPL-v3.0)**; see [`LICENSE`](LICENSE). You must comply
with AGPL-v3.0, including providing complete corresponding source code when
distributing the software or modified versions, offering source to remote users
when modifying it for network interaction, retaining notices, marking modified
files, and licensing derivative works under AGPL-v3.0.

This software is provided “AS IS,” without any express or implied warranty,
including merchantability or fitness for a particular purpose. The copyright
holder or distributors are not liable for direct, indirect, incidental,
special, exemplary, or consequential damages arising from use of the software.
The same notice is available in the TUI with `/copyright`.
