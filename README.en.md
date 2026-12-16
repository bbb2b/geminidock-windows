<!-- dsh-ignore -->
# GeminiDock for Windows

[中文](README.md) | **English**

Use the **Task mode of the Windows Gemini desktop app** as a pure background CLI / MCP helper: drive the Gemini window through Windows UI Automation, hand off work via `brief.md` → `result.md` (last line `DONE`) inside `.gemini-task/<task_id>/` in your project directory, with no popups and no focus stealing.

This is a Windows port of the macOS geminidock: the Swift + Accessibility helper is replaced by PowerShell 5.1 + UIAutomation, and all POSIX dependencies (`fcntl` / `os.kill` / `start_new_session` / hard-coded paths) are funneled into a single `win_compat.py` layer.

> Status: **experimental port**. The UIA selectors have not been verified on a real Windows machine; on first deployment follow [Real-machine calibration](#6-real-machine-calibration-important) to fill in selectors using `dump`.

---

## 1. Origin

This project is a Windows reimplementation of the ideas in [geminidock (macOS original)](https://github.com/). The original drives the macOS Gemini app's Task mode through AppleScript / the Swift Accessibility API, connecting coding agents such as Claude Code / Codex with Gemini's local-folder tasks.

The port became possible when, starting 2026-12, Google added local-folder connection to Task mode in the **Windows Gemini desktop app**, making the same "local directory + task brief + result file" handoff model viable on Windows.

- Original capabilities: `gemini-app-run` (CLI), `mcp_server.py` (stdio MCP), `run_status.py` (state), `ax_helper.swift` (Swift AX driver) from the macOS geminidock repo.
- Windows capability basis: Google's official release notes and coverage by several media outlets (see [Acknowledgments](#9-acknowledgments)).
- License: MIT (see [LICENSE](LICENSE)).

---

## 2. Code changes

The port focuses on two areas: the native helper and the platform compatibility layer. The core business flow (session pool, folder mounting, state machine, JSON-RPC dispatch) is reused almost verbatim.

| Concern | macOS original | Windows port |
| --- | --- | --- |
| Native helper | `gemini-ax-helper` (Swift / Accessibility API, compiled binary) | `gemini-uia-helper.ps1` (PowerShell 5.1 / UIAutomation script) |
| Control selectors | hard-coded Swift AX roles / titles | external `config/selectors.json` (type / name / name_contains / automation_id / class_name) |
| Process liveness | `os.kill(pid, 0)` | `OpenProcess(0x1000) + GetExitCodeProcess` |
| Kill process | `os.kill(SIGTERM)` | `taskkill /PID /F /T` |
| File lock | `fcntl.flock` | `win_compat.FLockModule` (`msvcrt.locking` on Windows, `fcntl.flock` elsewhere) |
| Detached process | `start_new_session=True` | `CREATE_NEW_PROCESS_GROUP | DETACHED_PROCESS` (numeric constants + getattr fallback, cross-platform testable) |
| State dir | `/tmp/gemini-app-run-state` | `%LOCALAPPDATA%\geminidock\gemini-app-run-state` |
| Config / ledger | `~/.local/share/geminidock`, plist / account_config | `%APPDATA%\geminidock` (connected_folders.json / conv_index.json) |
| Gemini path | `/Applications/Gemini.app` | auto-detect `Gemini.exe`, overridable with `GEMINI_EXE` |
| PATH separator | `:` | `;` (`win_compat.extend_path`) |
| Encoding | UTF-8 by default | force `PYTHONUTF8=1` / `PYTHONIOENCODING=utf-8`, JSON without BOM |
| Install / register | bash `install.sh` / `setup-mcp.sh` | PowerShell `install.ps1` / `setup-agent.ps1` |
| CLI / MCP entry | `gemini-app-run` / python | `gemini-app-run.cmd` / `gemini-mcp.cmd` |

Key implementation notes:

- **One-sided compatibility layer**: `fcntl` at the top of the main scripts is redirected to `win_compat.FLockModule` on Windows, so the business code in `gemini-app-run`, `run_status.py`, and `mcp_server.py` barely changes.
- **Zero-focus-stealing session pool**: dispatch only does UIA sidebar control switching → `ValuePattern.SetValue` to write the prompt → `InvokePattern.Invoke` to click send; the helper never calls `SetForegroundWindow` / `ShowWindow` (mirroring removal of `AXRaise` / `activate` in the macOS version).
- **Four cross-talk guards**: atomically lease a conv_id bound to a PID under `dispatch.lock`; check sidebar "in progress / needs attention" and the stop button in real time; verify the exact mount_dir in the body; give each dispatch its own `.gemini-task/<task_id>/` directory with an isolation statement in the opening prompt.
- **Exit codes keep the original semantics**: `0` success / `2` bad args / `10` UIA permission / `11` Gemini unavailable / `12` session error / `13` folder not connected or no free slot / `14` send failed / `15` helper or Python missing / `16` stopped before DONE / `17` confirmation timeout / `124` total timeout / `130` interrupted.

---

## 3. File layout

```
geminidock-windows/
├── gemini-app-run          # main CLI: dispatch / pool / folder mount / status
├── gemini-app-run.cmd      # CLI launcher (prefers py -3)
├── mcp_server.py           # stdio MCP server (dispatch / followup / status)
├── gemini-mcp.cmd          # MCP launcher (sets UTF-8 environment)
├── run_status.py           # task state read/write
├── win_compat.py           # Windows compatibility (locks / process / paths / encoding / background)
├── gemini-uia-helper.ps1   # PowerShell UIAutomation helper (replaces Swift AX helper)
├── config/selectors.json   # UIA selectors (for real-machine calibration)
├── install.ps1             # install / self-check (idempotent)
├── setup-agent.ps1         # register MCP with codex / claude / cursor / antigravity / dsh / vscode
├── README.md               # 中文文档
├── README.en.md            # English documentation
└── docs/reference.md       # CLI / exit codes / MCP / architecture reference
```

---

## 4. Prerequisites

- Windows 10 19041+ / Windows 11, x64 or ARM64.
- **Gemini desktop app** (Task mode folder connection available since 2026-12), install from [gemini.google/desktop](https://gemini.google/desktop).
- Python 3.9+ ([python.org](https://www.python.org/) or Microsoft Store).
- PowerShell 5.1 (built in).
- Account: personal account 18+, unavailable in some regions (EEA / Nigeria / Switzerland / UK, etc.).

---

## 5. Usage

### 5.1 Install

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -AddPath
```

The installer validates dependency files, probes Python and Gemini.exe, optionally writes the directory to the user PATH (`-AddPath`), and runs `gemini-app-run check`. It is idempotent; `-DryRun` prints without writing, `-SkipCheck` skips the self-check, and `-InstallDir` sets the target directory.

### 5.2 Register with host agents

```powershell
powershell -ExecutionPolicy Bypass -File .\setup-agent.ps1 -Agent all
# or a single one: -Agent codex | claude | cursor | antigravity | dsh | vscode
# aliases: dsh=deepseek, vscode=copilot
```

Idempotently writes a `gemini-app` MCP entry per host (entry point is always the bundled `gemini-mcp.cmd`), backing up each file as `.bak`:

| `-Agent` | Config file |
|---|---|
| `codex` | `%USERPROFILE%\.codex\config.toml` |
| `claude` | `%USERPROFILE%\.claude.json` |
| `cursor` | `%USERPROFILE%\.cursor\mcp.json` |
| `antigravity` | `%USERPROFILE%\.gemini\config\mcp_config.json` |
| `dsh` / `deepseek` | `%USERPROFILE%\.dsh\cordis.patch.yml` (override with `DSH_HOME`; marker block replaced idempotently, restart dsh) |
| `vscode` / `copilot` | `%APPDATA%\Code\User\mcp.json` and `%APPDATA%\Code - Insiders\User\mcp.json` when present, plus Copilot Skill installed to `%USERPROFILE%\.copilot\skills\gemini-app` (reload window) |

Restart or reload the host to take effect. `-Agent all` registers every detected host.

### 5.3 CLI dispatch

```powershell
# new task (blocks until .gemini-task/<timestamp>/result.md ends with DONE, default 15 min)
gemini-app-run.cmd --dir .\myproj --brief .\brief.md [--model Neon] [--timeout 15]

# follow up on an existing conversation
gemini-app-run.cmd --dir .\myproj --conv-id <conv_id> --brief .\followup.md

# session pool / folder mount / troubleshooting
gemini-app-run.cmd prepare-pool --dir .\work --count 2
gemini-app-run.cmd pool-status
gemini-app-run.cmd resolve-mount --dir .\myproj --json
gemini-app-run.cmd setup-roots C:\Users\me\work
gemini-app-run.cmd status --all
gemini-app-run.cmd check
gemini-app-run.cmd dump
```

### 5.4 MCP tools

- **dispatch**: requires `dir` + `brief_text`; optional `timeout`/`timeout_min`/`model`/`background`/`wait_seconds`. Returns `{ status: done, task_id, result_path, conv_id, result }` on completion and `{ status: running, pid, task_id, conv_id, result_path, log_path }` while running.
- **followup**: requires `conv_id` + `dir` + `text`; other params same as dispatch.
- **status**: optional `all` / `task_id`; status / ping on the same stdio stay responsive during long dispatches.

### 5.5 Environment variables

| Variable | Default | Description |
| --- | --- | --- |
| `GEMINIDOCK_DIR` | `%LOCALAPPDATA%\geminidock` | install root |
| `GEMINI_APP_RUN_BIN` | `<scripts>\gemini-app-run.cmd` | override CLI path used by MCP |
| `GEMINI_APP_RUN_STATE_DIR` | `%LOCALAPPDATA%\geminidock\gemini-app-run-state` | state / lock / session pool dir |
| `GEMINIDOCK_CONFIG_DIR` | `%APPDATA%\geminidock` | folder ledger / conv index dir |
| `GEMINI_APP_RUN_HELPER_BIN` | `<scripts>\gemini-uia-helper.ps1` | override UIA helper path |
| `GEMINI_EXE` | auto-detect | override Gemini.exe path |
| `GEMINI_APP_DEFAULT_MODEL` | empty | default model name (e.g. Neon) |
| `PYTHONUTF8` / `PYTHONIOENCODING` | `1` / `utf-8` | `gemini-mcp.cmd` forces UTF-8 without BOM |

---

## 6. Real-machine calibration (important)

The UIA selectors are inferred from the macOS AX contract and **have not been verified on a real Windows machine**. On first deployment:

1. Open the Gemini desktop app, sign in, and enter Task mode.
2. Run `gemini-app-run.cmd dump` and inspect the control tree for the actual `Name`, `AutomationId`, `ControlType`, and `ClassName` of the composer / send button / model button / task-mode button / folder button.
3. Fill those values into the matching arrays in `config/selectors.json` (each entry like `{ "name": "...", "type": "Edit" }`, supporting `name` / `name_contains` / `automation_id` / `class_name` / `type` matching).
4. Run `gemini-app-run.cmd check` to confirm `trusted: true` and `gemini_running: true`.

---

## 7. Development / verification

Pure Python 3.9+ (zero third-party dependencies) + PowerShell 5.1, with no build step. Syntax self-check:

```bash
python3 -c "import ast; [ast.parse(open(f,encoding='utf-8').read()) for f in ['gemini-app-run','mcp_server.py','run_status.py','win_compat.py']]"
```

The Windows branch of `win_compat.py` uses numeric constants with a getattr fallback, so it can be unit-tested on non-Windows machines by simulating `IS_WINDOWS=True`.

---

## 8. Known limitations

- Auto-restart uses `CloseMainWindow` → `taskkill /F /T` → relaunch; set `GEMINI_EXE` for non-standard install locations.
- UIA may be unreadable from low-integrity processes or remote desktop sessions; run in an interactive desktop session.
- Exit code `10` (missing UIA permission) normally does not trigger on Windows; it is kept to align with the original semantics.
- Account region restrictions and model names (Neon / Hydrogen, etc.) change on Google's side; adjust as needed.

---

## 9. Acknowledgments

- **Original geminidock authors and contributors**: the architecture, session pool, and handoff protocol are entirely built upon your work.
- **Google Gemini team**: Task mode and local-folder connection make this Windows workflow possible.
- **Community coverage**: CNET, 9to5Google, Gadgets360 and others reported on Windows Gemini Task mode and local-folder access, providing capability verification for this port.
- **Anthropic / OpenAI ecosystem**: MCP support in host agents such as Claude Code and Codex lets this project act as a background helper in daily development workflows.

---

## License

MIT © 2026 GeminiDock-Windows contributors
