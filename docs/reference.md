# 技术参考手册（Windows 版：CLI / 退出码 / MCP / UIA 后台架构）

[← 返回 README](../README.md)

---

## 1. CLI 子命令一览（`gemini-app-run.cmd`）

```powershell
# 派发新任务（阻塞等待 .gemini-task/<时间戳>/result.md 末行 DONE 或超时）
gemini-app-run.cmd --dir <项目目录> --brief <任务书.md> [--model <模型名>] [--timeout 15] [--poll 2] [--allow-folder-menu] [--allow-open-panel]

# 在已有 Gemini 对话中追问续做
gemini-app-run.cmd --dir <项目目录> --conv-id <conv_id> --brief <追问.md> [--model <模型名>] [--timeout 15]

# 会话复用池与目录挂载管理
gemini-app-run.cmd prepare-pool --dir <父目录> [--count 2]
gemini-app-run.cmd pool-status
gemini-app-run.cmd pool-free --dir <项目目录> [--json]
gemini-app-run.cmd resolve-mount --dir <项目目录> [--json]
gemini-app-run.cmd setup-roots [父目录 ...]
gemini-app-run.cmd connect-folder --dir <父目录>

# 状态观测与排查
gemini-app-run.cmd status [--all]
gemini-app-run.cmd check
gemini-app-run.cmd dump
gemini-app-run.cmd conv-health
gemini-app-run.cmd conv-activity
gemini-app-run.cmd dismiss-backup-prompt
gemini-app-run.cmd rename-conv --conv-id <id> --title <标题>
gemini-app-run.cmd read-model
```

### 配套脚本一览

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 [-DryRun] [-AddPath] [-SkipCheck] [-InstallDir <目录>]
powershell -ExecutionPolicy Bypass -File .\setup-agent.ps1 -Agent <codex|claude|cursor|antigravity|all> [-DryRun]

# 原生 UIA 助手（被 Python 通过 build_helper_cmd 调用，一般无需手动运行）
powershell -ExecutionPolicy Bypass -File .\gemini-uia-helper.ps1 dump
powershell -ExecutionPolicy Bypass -File .\gemini-uia-helper.ps1 check
```

---

## 2. 退出码对照表

| 退出码 | 含义 | 常见原因与处理 |
| :---: | :--- | :--- |
| `0` | 成功 | `result.md` 最后一条非空行为 `DONE`；stdout 末行打印 `result.md` 绝对路径 |
| `2` | 参数错误 | 缺少 `--dir` / `--brief` 或路径不存在 |
| `10` | 缺少 UI Automation 权限 | Windows 版 UIA 一般无需辅助功能授权；低完整性进程/远程会话下若控件不可读，改为交互桌面会话运行 |
| `11` | Gemini 桌面 App 不可用 | 未安装 `Gemini.exe` 或无主窗口；用 `GEMINI_EXE` 指定安装路径 |
| `12` | 会话或任务模式异常 | 无法新建对话或切换任务模式；先用 `dump` 校准 `config/selectors.json` |
| `13` | 目录未连或无空闲槽位 | 在 Gemini App 添加父目录并运行 `gemini-app-run.cmd prepare-pool --dir <父目录> --count 2` |
| `14` | 发送提示词失败 | UIA 写入 ValuePattern 或点击发送按钮失败 |
| `15` | 助手运行 / Python 缺失失败 | 确认 Python 3.9+ 与 PowerShell 5.1；`gemini-app-run.cmd` 找不到解释器时退出 15 |
| `16` | 对话提前停顿无 `DONE` | 先读已生成的 `result.md`，拿到 `conv_id` 后用 `--conv-id` 追问续做 |
| `17` | 等待人工确认超时 | 检查对应 Gemini 对话是否存在未自动放行的确认卡片 |
| `124` | 总超时 | 调大 `--timeout`，或读 `result.md` 后用 `--conv-id` 续跑 |
| `130` | 中断退出 | 收到 Ctrl+C / 终止信号 |

---

## 3. MCP Server 说明（`mcp_server.py`）

极简 JSON-RPC 2.0 stdio MCP 服务（`protocolVersion: "2024-11-05"`，兼容 Python 3.9+，零第三方依赖）。入口为仓库根的 `gemini-mcp.cmd`（自带 UTF-8 环境设置）。

### 暴露工具

1. **`dispatch`**
   - 必填：`dir`（目标项目绝对路径）、`brief_text`（任务书正文）
   - 可选：`timeout` / `timeout_min`（后台总超时，分钟，默认 `15`；`timeout_min` 优先）、`model`、`background`（`true` 时在 2.5s 健康探测后直接返回 `running`）、`wait_seconds`（同步等待上限，默认 `145` 秒、上限 `165` 秒；超时不杀进程，平滑转 `running`）
   - 返回 JSON 文本：完成 `{ status: done, task_id, result_path, conv_id, result }`；运行中 `{ status: running, pid, task_id, conv_id, result_path, log_path }`
2. **`followup`**
   - 必填：`conv_id`、`dir`、`text`；可选参数同 `dispatch`；返回结构同 `dispatch`
3. **`status`**
   - 可选：`all`（布尔）、`task_id`（任务 ID 或 PID，返回结构化状态与最新 `result.md` 正文）
   - `tools/call` 采用 `ThreadPoolExecutor(max_workers=8)` 并发分发，长时 `dispatch` / `followup` 等待期间同一 stdio 上的 `status` / `ping` 立即响应不阻塞。

---

## 4. 环境变量

| 变量名 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `GEMINIDOCK_DIR` | `%LOCALAPPDATA%\geminidock` | 安装根目录 |
| `GEMINI_APP_RUN_BIN` | `<脚本目录>\gemini-app-run.cmd` | 覆盖 `mcp_server.py` 调用的 CLI 路径 |
| `GEMINI_APP_RUN_STATE_DIR` | `%LOCALAPPDATA%\geminidock\gemini-app-run-state` | 任务状态、派发锁 `dispatch.lock`、会话池 `conv_pool.json` 目录 |
| `GEMINIDOCK_CONFIG_DIR` | `%APPDATA%\geminidock` | 目录账本 `connected_folders.json` 与会话索引 `conv_index.json` 目录 |
| `GEMINI_APP_RUN_HELPER_BIN` | `<脚本目录>\gemini-uia-helper.ps1` | 覆盖 UIA 助手脚本路径（测试用） |
| `GEMINI_EXE` | 自动探测 | 覆盖 `Gemini.exe` 路径（非标准安装位置时手动指定） |
| `GEMINI_APP_DEFAULT_MODEL` | 空（沿用界面当前模型） | 派发/追问默认模型名（如 `Neon`） |
| `GEMINI_APP_RUN_PREPARE_IDLE_WAIT_SEC` | `25` | `prepare-pool` 建槽后等待进入空闲的最大秒数 |
| `GEMINI_APP_RUN_ALLOW_OPEN_PANEL` | `0` | 设为 `1` 允许未连目录时回退系统文件选择框 |
| `PYTHONUTF8` / `PYTHONIOENCODING` | `1` / `utf-8` | `gemini-mcp.cmd` 强制 UTF-8 无 BOM，避免中文乱码 |

---

## 5. UIA 纯后台架构原理（Windows 移植对照）

### macOS 版为何会抢焦点

macOS 版点击「文件夹」触发 `ConnectedFolderNSMenu`（`NSMenu.popUp...`），后台时会 `orderFront` 把 Gemini 窗口顶到最前，浮层还会抢键盘焦点。

### Windows 版如何做到 0 浮窗、0 升层、0 抢焦点

- **零弹窗会话复用池（`conv_pool.json`）**：派发全程仅做 UIA 侧边栏控件切换 → `ValuePattern.SetValue` 写入提示词 → `InvokePattern.Invoke` 点击发送，助手不使用 `SetForegroundWindow` / `ShowWindow`（对应 macOS 版移除 `AXRaise` / `activate`）。
- **四重防串话护栏**：
  1. `win_compat.FLockModule`（Windows 用 `msvcrt.locking`，其余平台 `fcntl.flock`）在 `dispatch.lock` 下原子租用 `conv_id` 并绑定存活进程 PID（`pid_alive` 用 OpenProcess + GetExitCodeProcess）；
  2. 实时检查侧边栏「进行中 / 需要注意」状态与 stop 按钮；
  3. 跳过侧边栏检查正文精确 `mount_dir` 路径与自动化特征，防止混淆同名目录并杜绝误用私聊；
  4. 每次派发独立生成 `<项目>\.gemini-task\<task_id>\` 目录，并在开场词附带「独立新任务：忽略本对话此前所有历史消息」隔离声明。

### 平台差异对照

| 关注点 | macOS 版 | Windows 移植版 |
| :--- | :--- | :--- |
| 原生助手 | `gemini-ax-helper`（Swift / AX） | `gemini-uia-helper.ps1`（PowerShell 5.1 / UIAutomation） |
| 控件选择器 | Swift AX 角色/标题 | `config/selectors.json`（type/name/name_contains/automation_id/class_name） |
| 进程存活 | `os.kill(pid, 0)` | `OpenProcess(0x1000) + GetExitCodeProcess` |
| 强杀 | `os.kill(SIGTERM)` | `taskkill /PID /F /T` |
| 文件锁 | `fcntl.flock` | `msvcrt.locking`（统一到 `win_compat.FLockModule`） |
| 后台进程 | `start_new_session=True` | `CREATE_NEW_PROCESS_GROUP | DETACHED_PROCESS` |
| 状态目录 | `/tmp/gemini-app-run-state` | `%LOCALAPPDATA%\geminidock\gemini-app-run-state` |
| Gemini 路径 | `/Applications/Gemini.app` | 自动探测 `Gemini.exe` / `GEMINI_EXE` 覆盖 |
| 账号配置 | plist + account_config | 目录账本 + 会话索引（JSON） |
| PATH 分隔 | `:` | `;`（`win_compat.extend_path`） |

### 真机校准提示

UIA 选择器是按 macOS AX 契约推测的，首次在 Windows 真机部署必须运行 `gemini-app-run.cmd dump` 查看控件树，把实际 `Name` / `AutomationId` / `ControlType` / `ClassName` 补进 `config/selectors.json`，再跑 `check` 确认。
