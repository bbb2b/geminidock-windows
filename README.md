<!-- dsh-ignore -->
# GeminiDock for Windows

**中文** | [English](README.en.md)

把 **Windows 版 Gemini 桌面 App 的 Task 模式** 当成一台纯后台 CLI / MCP 帮手来用：通过 Windows UI Automation 读写 Gemini 窗口，在项目目录的 `.gemini-task/<task_id>/` 里用 `brief.md` → `result.md`（末行 `DONE`）完成交接，全程尽量做到零弹窗、零抢焦点。

这是 macOS 版 geminidock 的 Windows 移植：Swift + AX 助手换成 PowerShell 5.1 + UIAutomation，POSIX 依赖（`fcntl` / `os.kill` / `start_new_session` / 硬编码路径）统一收敛到 `win_compat.py` 一层。

> 状态：**实验性移植**。UIA 选择器尚未在 Windows 真机验证，首次部署需按 [真机校准](#6-真机校准重要) 步骤用 `dump` 补齐选择器。

---

## 1. 来源

本项目是 [geminidock（macOS 原版）](https://github.com/) 思路的 Windows 再实现。原版通过 AppleScript / Swift Accessibility API 驱动 macOS 版 Gemini App 的 Task 模式，把 Claude Code / Codex 之类的编码 Agent 与 Gemini 的本地文件夹任务打通。

移植的动机来自 2026-12 起 Google 为 **Windows 版 Gemini 桌面 App** 上线了 Task 模式连接本地文件夹的能力，使得同一套「本地目录 + 任务书 + 结果文件」的交接模型在 Windows 上成为可能。

- 原版能力参考：macOS geminidock 仓库内的 `gemini-app-run`（CLI）、`mcp_server.py`（stdio MCP）、`run_status.py`（状态）、`ax_helper.swift`（Swift AX 驱动）。
- Windows 能力依据：Google 官方发布说明与多家媒体报道（见 [致谢](#9-致谢)）。
- 许可证：MIT（见 [LICENSE](LICENSE)）。

---

## 2. 代码改造

macOS 原版到 Windows 版的改造集中在「原生助手」与「平台兼容层」两块，业务主流程（会话池、目录挂载、状态机、JSON-RPC 分发）基本原样复用。

| 关注点 | macOS 原版 | Windows 移植版 |
| --- | --- | --- |
| 原生助手 | `gemini-ax-helper`（Swift / Accessibility API，编译二进制） | `gemini-uia-helper.ps1`（PowerShell 5.1 / UIAutomation 脚本） |
| 控件选择器 | Swift AX 角色 / 标题硬编码 | `config/selectors.json` 外置（type / name / name_contains / automation_id / class_name） |
| 进程存活 | `os.kill(pid, 0)` | `OpenProcess(0x1000) + GetExitCodeProcess` |
| 强杀进程 | `os.kill(SIGTERM)` | `taskkill /PID /F /T` |
| 文件锁 | `fcntl.flock` | `win_compat.FLockModule`（Windows 走 `msvcrt.locking`，其余平台 `fcntl.flock`） |
| 后台进程 | `start_new_session=True` | `CREATE_NEW_PROCESS_GROUP | DETACHED_PROCESS`（数值常量 + getattr 降级，跨平台可测） |
| 状态目录 | `/tmp/gemini-app-run-state` | `%LOCALAPPDATA%\geminidock\gemini-app-run-state` |
| 配置 / 账本 | `~/.local/share/geminidock`、plist / account_config | `%APPDATA%\geminidock`（connected_folders.json / conv_index.json） |
| Gemini 路径 | `/Applications/Gemini.app` | 自动探测 `Gemini.exe`，`GEMINI_EXE` 可覆盖 |
| PATH 分隔 | `:` | `;`（`win_compat.extend_path`） |
| 编码 | 默认 UTF-8 | 强制 `PYTHONUTF8=1` / `PYTHONIOENCODING=utf-8`，JSON 无 BOM |
| 安装 / 注册 | bash `install.sh` / `setup-mcp.sh` | PowerShell `install.ps1` / `setup-agent.ps1` |
| CLI / MCP 入口 | `gemini-app-run` / python | `gemini-app-run.cmd` / `gemini-mcp.cmd` |

关键实现说明：

- **兼容层单边收敛**：主脚本顶部的 `fcntl` 在 Windows 被重定向到 `win_compat.FLockModule`，因此 `gemini-app-run`、`run_status.py`、`mcp_server.py` 的业务代码几乎不用改。
- **零抢焦点会话池**：派发全程只做 UIA 侧边栏控件切换 → `ValuePattern.SetValue` 写入提示词 → `InvokePattern.Invoke` 点发送，助手不调用 `SetForegroundWindow` / `ShowWindow`（对应 macOS 版移除 `AXRaise` / `activate`）。
- **四重防串话护栏**：`dispatch.lock` 下原子租用 conv_id 并绑定 PID；实时检查侧边栏「进行中 / 需要注意」与停止按钮；校验正文精确 mount_dir；每次派发独立 `.gemini-task/<task_id>/` 目录并在开场词声明隔离。
- **退出码沿用原版语义**：`0` 成功 / `2` 参数错 / `10` UIA 权限 / `11` Gemini 不可用 / `12` 会话异常 / `13` 目录未连或无槽位 / `14` 发送失败 / `15` 助手或 Python 缺失 / `16` 无 DONE 提前停顿 / `17` 确认超时 / `124` 总超时 / `130` 中断。

---

## 3. 文件清单

```
geminidock-windows/
├── gemini-app-run          # 主 CLI：派发 / 会话池 / 目录挂载 / 状态观测
├── gemini-app-run.cmd      # CLI 启动包装（py -3 优先）
├── mcp_server.py           # stdio MCP server（dispatch / followup / status）
├── gemini-mcp.cmd          # MCP 启动包装（自带 UTF-8 环境）
├── run_status.py           # 任务状态读写
├── win_compat.py           # Windows 兼容层（锁 / 进程 / 路径 / 编码 / 后台进程）
├── gemini-uia-helper.ps1   # PowerShell UIAutomation 助手（替代 Swift AX helper）
├── config/selectors.json   # UIA 控件选择器（真机校准用）
├── install.ps1             # 安装 / 自检（幂等）
├── setup-agent.ps1         # 注册 MCP 到 codex / claude / cursor / antigravity / dsh / vscode
├── README.md
└── docs/reference.md       # CLI / 退出码 / MCP / 架构参考
```

---

## 4. 能力前提

- Windows 10 19041+ / Windows 11，x64 或 ARM64。
- **Gemini 桌面 App**（Windows 版 Task 模式支持连接本地文件夹，2026-12 起可用），安装见 [gemini.google/desktop](https://gemini.google/desktop)。
- Python 3.9+（[python.org](https://www.python.org/) 或 Microsoft Store）。
- PowerShell 5.1（系统自带）。
- 账号：个人账号 18+，部分地区不可用（EEA / Nigeria / Switzerland / UK 等）。

---

## 5. 用法

### 5.1 安装

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -AddPath
```

安装脚本校验依赖文件、探测 Python 与 Gemini.exe、（可选 `-AddPath`）把目录写入用户 PATH、跑 `gemini-app-run check` 自检。重复运行幂等；`-DryRun` 只打印不落盘，`-SkipCheck` 跳过自检，`-InstallDir` 指定目标目录。

### 5.2 注册到宿主 Agent

```powershell
powershell -ExecutionPolicy Bypass -File .\setup-agent.ps1 -Agent all
# 或单个：-Agent codex | claude | cursor | antigravity | dsh | vscode
# 别名：dsh=deepseek，vscode=copilot
```

按宿主幂等写入 `gemini-app` MCP 条目（入口统一为仓库内的 `gemini-mcp.cmd`），改动前自动备份 `.bak`：

| `-Agent` | 配置文件 |
|---|---|
| `codex` | `%USERPROFILE%\.codex\config.toml` |
| `claude` | `%USERPROFILE%\.claude.json` |
| `cursor` | `%USERPROFILE%\.cursor\mcp.json` |
| `antigravity` | `%USERPROFILE%\.gemini\config\mcp_config.json` |
| `dsh` / `deepseek` | `%USERPROFILE%\.dsh\cordis.patch.yml`（`DSH_HOME` 可覆盖；标记块幂等替换，重启 dsh 生效） |
| `vscode` / `copilot` | `%APPDATA%\Code\User\mcp.json` 与 `%APPDATA%\Code - Insiders\User\mcp.json`（存在则写），并安装 Copilot Skill 到 `%USERPROFILE%\.copilot\skills\gemini-app`（重载窗口生效） |

重启或重载宿主生效。`-Agent all` 会按检测到的宿主自动接入。

### 5.3 CLI 派发

```powershell
# 新任务（阻塞等待 .gemini-task/<时间戳>/result.md 末行 DONE，默认 15 分钟）
gemini-app-run.cmd --dir .\myproj --brief .\brief.md [--model Neon] [--timeout 15]

# 追问已有会话
gemini-app-run.cmd --dir .\myproj --conv-id <conv_id> --brief .\followup.md

# 会话池 / 目录挂载 / 排查
gemini-app-run.cmd prepare-pool --dir .\work --count 2
gemini-app-run.cmd pool-status
gemini-app-run.cmd resolve-mount --dir .\myproj --json
gemini-app-run.cmd setup-roots C:\Users\me\work
gemini-app-run.cmd status --all
gemini-app-run.cmd check
gemini-app-run.cmd dump
```

### 5.4 MCP 工具

- **dispatch**：必填 `dir` + `brief_text`；可选 `timeout`/`timeout_min`/`model`/`background`/`wait_seconds`。完成返回 `{ status: done, task_id, result_path, conv_id, result }`，运行中返回 `{ status: running, pid, task_id, conv_id, result_path, log_path }`。
- **followup**：必填 `conv_id` + `dir` + `text`，参数同 dispatch。
- **status**：可选 `all` / `task_id`，长时派发期间同一 stdio 上的 status / ping 并发不阻塞。

### 5.5 环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `GEMINIDOCK_DIR` | `%LOCALAPPDATA%\geminidock` | 安装根目录 |
| `GEMINI_APP_RUN_BIN` | `<脚本目录>\gemini-app-run.cmd` | 覆盖 MCP 调用的 CLI 路径 |
| `GEMINI_APP_RUN_STATE_DIR` | `%LOCALAPPDATA%\geminidock\gemini-app-run-state` | 状态 / 锁 / 会话池目录 |
| `GEMINIDOCK_CONFIG_DIR` | `%APPDATA%\geminidock` | 目录账本 / 会话索引目录 |
| `GEMINI_APP_RUN_HELPER_BIN` | `<脚本目录>\gemini-uia-helper.ps1` | 覆盖 UIA 助手路径 |
| `GEMINI_EXE` | 自动探测 | 覆盖 Gemini.exe 路径 |
| `GEMINI_APP_DEFAULT_MODEL` | 空 | 默认模型名（如 Neon） |
| `PYTHONUTF8` / `PYTHONIOENCODING` | `1` / `utf-8` | `gemini-mcp.cmd` 强制 UTF-8 无 BOM |

---

## 6. 真机校准（重要）

UIA 选择器是按 macOS AX 契约推测的，**未在任何 Windows 真机验证**。首次部署：

1. 打开 Gemini 桌面 App，登录账号，进入 Task 模式。
2. 运行 `gemini-app-run.cmd dump`，查看控件树中输入框 / 发送按钮 / 模型按钮 / 任务模式按钮 / 文件夹按钮的实际 `Name`、`AutomationId`、`ControlType`、`ClassName`。
3. 把实际值补进 `config/selectors.json` 对应数组（每项形如 `{ "name": "...", "type": "Edit" }`，支持 `name` / `name_contains` / `automation_id` / `class_name` / `type` 五种匹配）。
4. 运行 `gemini-app-run.cmd check` 确认 `trusted: true`、`gemini_running: true`。

---

## 7. 开发 / 验证

本体为纯 Python 3.9+（零第三方依赖）+ PowerShell 5.1，无构建步骤。语法自检：

```bash
python3 -c "import ast; [ast.parse(open(f,encoding='utf-8').read()) for f in ['gemini-app-run','mcp_server.py','run_status.py','win_compat.py']]"
```

`win_compat.py` 的 Windows 分支用数值常量与 getattr 降级实现，可在非 Windows 机器上模拟 `IS_WINDOWS=True` 做单元测试。

---

## 8. 已知边界

- 自动重启 Gemini 走 `CloseMainWindow` → `taskkill /F /T` → 重新启动 exe；非标准安装位置请设 `GEMINI_EXE`。
- 低完整性进程 / 远程桌面会话下 UIA 可能读不到控件，需在交互桌面会话运行。
- 退出码 `10`（缺 UIA 权限）在 Windows 上一般触发不到，保留以对齐原版语义。
- 账号地区限制、模型名称（Neon / Hydrogen 等）随 Google 侧变化，需按实际情况调整。

---

## 9. 致谢

- **原版 geminidock 作者与贡献者**：本项目的架构、会话池与交接协议完全建立在你们的工作之上。
- **Google Gemini 团队**：Task 模式与本地文件夹连接能力让这套 Windows 工作流成为可能。
- **社区报道**：CNET、9to5Google、Gadgets360 等关于 Windows 版 Gemini Task 模式与本地文件夹访问的报道，为本移植提供了能力核验依据。
- **Anthropic / OpenAI 生态**：Claude Code、Codex 等宿主 Agent 的 MCP 协议支持，使本项目能作为后台帮手接入日常开发流。

---

## License

MIT © 2026 GeminiDock-Windows contributors
