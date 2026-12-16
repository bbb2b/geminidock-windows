#requires -Version 5.1
<#
.SYNOPSIS
  把 GeminiDock 的 MCP server 注册到本机宿主 Agent（Windows 版）。
.DESCRIPTION
  用仓库内的 gemini-mcp.cmd 作为 MCP 入口（自带 UTF-8 环境），幂等写入各宿主的 MCP 配置，
  修改前自动备份 .bak。支持 codex / claude / cursor / antigravity / dsh / vscode / all。
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\setup-agent.ps1 -Agent all
#>
param(
  [Parameter(Mandatory=$true)]
  [ValidateSet("codex","claude","cursor","antigravity","dsh","deepseek","vscode","copilot","all")]
  [string]$Agent,
  [switch]$DryRun
)
$ErrorActionPreference = "Stop"
$REPO = $PSScriptRoot
$MCP_CMD = Join-Path $REPO "gemini-mcp.cmd"
if (-not (Test-Path -LiteralPath $MCP_CMD)) { throw "缺少 $MCP_CMD，请先运行 install.ps1" }
function Info($m) { Write-Host "[geminidock] $m" }
function Backup($p) { if (Test-Path -LiteralPath $p) { Copy-Item -LiteralPath $p -Destination ($p + ".bak") -Force } }
function Ensure-Dir($p) { $d = Split-Path -Parent $p; if ($d -and -not (Test-Path $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null } }

function Json-Merge($cfg) {
  $data = [pscustomobject]@{}
  if (Test-Path -LiteralPath $cfg) {
    try { $data = Get-Content -Raw -Encoding UTF8 $cfg | ConvertFrom-Json } catch { $data = [pscustomobject]@{} }
  }
  if (-not $data.PSObject.Properties["mcpServers"]) { $data | Add-Member -NotePropertyName mcpServers -NotePropertyValue ([pscustomobject]@{}) -Force }
  $entry = [pscustomobject]@{ command = $MCP_CMD; args = @() }
  $data.mcpServers | Add-Member -NotePropertyName "gemini-app" -NotePropertyValue $entry -Force
  return $data
}
function Write-JsonUtf8($cfg, $data) {
  $json = $data | ConvertTo-Json -Depth 20
  if ($DryRun) { Info "[dry-run] 写入 $cfg"; Write-Host $json; return }
  Backup $cfg; Ensure-Dir $cfg
  [System.IO.File]::WriteAllText($cfg, $json + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false)))
}

function Setup-Codex() {
  $cfg = Join-Path $env:USERPROFILE ".codex\config.toml"
  $esc = $MCP_CMD -replace "'", "''"
  $block = "[mcp_servers.gemini-app]`ncommand = '$esc'`nargs = []`ntool_timeout_sec = 3600"
  if ($DryRun) { Info "[dry-run] TOML 段写入 $cfg"; Write-Host $block; return }
  Backup $cfg; Ensure-Dir $cfg
  $text = ""
  if (Test-Path -LiteralPath $cfg) { $text = Get-Content -Raw -Encoding UTF8 $cfg }
  $text = [regex]::Replace($text, "(?ms)^\[mcp_servers\.gemini-app\]\s*\r?\n.*?(?=^\[|\z)", "")
  if ($text.Trim()) { $text = $text.TrimEnd() + "`n`n" + $block } else { $text = $block }
  [System.IO.File]::WriteAllText($cfg, $text + "`n", (New-Object System.Text.UTF8Encoding($false)))
  Info "已写入 Codex MCP: $cfg（重启 Codex / ChatGPT 桌面端生效）"
}
function Setup-Claude() {
  $cfg = Join-Path $env:USERPROFILE ".claude.json"
  $data = Json-Merge $cfg
  Write-JsonUtf8 $cfg $data
  if (-not $DryRun) { Info "已写入 Claude Code 用户级 MCP: $cfg（重启生效）" }
  if (Get-Command claude -ErrorAction SilentlyContinue) {
    if (-not $DryRun) { & claude mcp remove gemini-app 2>$null | Out-Null; & claude mcp add -s user gemini-app -- $MCP_CMD | Out-Null }
    Info "已通过 claude CLI 注册 user 级 MCP"
  } else { Info "未检测到 claude CLI，仅写入 .claude.json（等价 user 级配置）" }
}
function Setup-Cursor() {
  $cfg = Join-Path $env:USERPROFILE ".cursor\mcp.json"
  $data = Json-Merge $cfg
  Write-JsonUtf8 $cfg $data
  if (-not $DryRun) { Info "已写入 Cursor MCP: $cfg（重启生效）" }
}
function Setup-Antigravity() {
  $cfg = Join-Path $env:USERPROFILE ".gemini\config\mcp_config.json"
  $data = Json-Merge $cfg
  Write-JsonUtf8 $cfg $data
  if (-not $DryRun) { Info "已写入 Antigravity/Gemini MCP: $cfg（重启生效）" }
}

function Setup-Dsh() {
  Write-Host ""
  Info "--- 配置 DeepSeek Harness (dsh) ---"
  $dshHome = if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $env:USERPROFILE ".dsh" }
  $cfg = Join-Path $dshHome "cordis.patch.yml"
  $beginMark = "# BEGIN geminidock mcp-gemini-app"
  $endMark = "# END geminidock mcp-gemini-app"
  $cmdJson = ConvertTo-Json -Compress -InputObject $MCP_CMD
  $blockLines = @(
    $beginMark
    "- insert:"
    "    - id: mcp-gemini-app"
    "      name: '@deepseek-ai/dsh-mcp-client'"
    "      config:"
    "        serverName: gemini-app"
    "        transport: stdio"
    "        command: $cmdJson"
    "        args: []"
    "        toolCallTimeoutMs: 3600000"
    $endMark
  )
  $block = ($blockLines -join "`n") + "`n"
  if ($DryRun) { Info "[dry-run] 将幂等写入 mcp-gemini-app 到 $cfg"; Write-Host $block; return }
  Backup $cfg; Ensure-Dir $cfg
  $text = ""
  if (Test-Path -LiteralPath $cfg) { $text = Get-Content -Raw -Encoding UTF8 $cfg }
  $markerPat = "(?ms)^" + [regex]::Escape($beginMark) + "\r?\n.*?^" + [regex]::Escape($endMark) + "\r?\n?"
  $customPat = "(?m)^\s*-\s*id:\s*['`"]?mcp-gemini-app['`"]?\s*$"
  if ([regex]::IsMatch($text, $markerPat)) {
    $text = [regex]::Replace($text, $markerPat, { $block })
  } elseif ([regex]::IsMatch($text, $customPat)) {
    Info "已存在自定义 mcp-gemini-app 配置（跳过覆盖）: $cfg"
    return
  } else {
    if ($text.Trim()) {
      $sep = if ($text.EndsWith("`n`n")) { "" } elseif ($text.EndsWith("`n")) { "`n" } else { "`n`n" }
      $text = $text + $sep + $block
    } else { $text = $block }
  }
  [System.IO.File]::WriteAllText($cfg, $text, (New-Object System.Text.UTF8Encoding($false)))
  Info "已写入 DeepSeek Harness MCP: $cfg（重启 dsh 生效）"
}

function Write-VscodeMcpJson($cfg) {
  $data = [pscustomobject]@{}
  if (Test-Path -LiteralPath $cfg) {
    try { $data = Get-Content -Raw -Encoding UTF8 $cfg | ConvertFrom-Json } catch { $data = [pscustomobject]@{} }
  }
  if (-not ($data.PSObject.Properties.Name -contains "servers")) {
    $data | Add-Member -NotePropertyName servers -NotePropertyValue ([pscustomobject]@{}) -Force
  }
  if (-not ($data.servers.PSObject.Properties.Name -contains "gemini-app")) {
    $entry = [pscustomobject]@{ type = "stdio"; command = $MCP_CMD; args = @(); env = [pscustomobject]@{ PATH = $env:PATH } }
    $data.servers | Add-Member -NotePropertyName "gemini-app" -NotePropertyValue $entry -Force
  }
  Write-JsonUtf8 $cfg $data
}
function Setup-Vscode() {
  Write-Host ""
  Info "--- 配置 VS Code Copilot ---"
  $srcSkill = Join-Path $env:USERPROFILE ".agents\skills\gemini-app"
  $dstSkill = Join-Path $env:USERPROFILE ".copilot\skills\gemini-app"
  if (Test-Path -LiteralPath $srcSkill) {
    if (-not $DryRun) { Ensure-Dir $dstSkill; Copy-Item -LiteralPath $srcSkill -Destination $dstSkill -Recurse -Force }
    Info "已安装 Copilot Skill: $srcSkill -> $dstSkill"
  } else { Info "未找到 $srcSkill，跳过 Copilot Skill（可先安装 gemini-app skill）" }
  $wrote = 0
  $codeCfg = Join-Path $env:APPDATA "Code\User\mcp.json"
  $insiderCfg = Join-Path $env:APPDATA "Code - Insiders\User\mcp.json"
  $codeInstalled = (Test-Path (Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code")) -or (Test-Path (Join-Path ${env:ProgramFiles} "Microsoft VS Code")) -or (Get-Command code -ErrorAction SilentlyContinue)
  $insiderInstalled = (Test-Path (Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code - Insiders")) -or (Test-Path (Join-Path ${env:ProgramFiles} "Microsoft VS Code - Insiders")) -or (Get-Command code-insiders -ErrorAction SilentlyContinue)
  if ($codeInstalled -or (Test-Path (Split-Path -Parent $codeCfg))) { Write-VscodeMcpJson $codeCfg; if (-not $DryRun) { Info "已写入 VS Code Copilot MCP: $codeCfg（重载窗口生效）" }; $wrote = 1 }
  if ($insiderInstalled -or (Test-Path (Split-Path -Parent $insiderCfg))) { Write-VscodeMcpJson $insiderCfg; if (-not $DryRun) { Info "已写入 VS Code Insiders Copilot MCP: $insiderCfg（重载窗口生效）" }; $wrote = 1 }
  if ($wrote -eq 0) { Write-VscodeMcpJson $codeCfg; if (-not $DryRun) { Info "未检测到 VS Code 安装，已写入默认路径: $codeCfg" } }
}

Write-Host "=== GeminiDock MCP 注册 (Windows) ==="
Info "MCP 入口: $MCP_CMD"
switch ($Agent) {
  "codex"       { Setup-Codex }
  "claude"      { Setup-Claude }
  "cursor"      { Setup-Cursor }
  "antigravity" { Setup-Antigravity }
  "dsh"         { Setup-Dsh }
  "deepseek"    { Setup-Dsh }
  "vscode"      { Setup-Vscode }
  "copilot"     { Setup-Vscode }
  "all" {
    Setup-Codex; Setup-Claude; Setup-Cursor; Setup-Antigravity
    $dshHomeChk = if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $env:USERPROFILE ".dsh" }
    if ((Test-Path $dshHomeChk) -or (Get-Command dsh -ErrorAction SilentlyContinue)) { Setup-Dsh }
    if ((Get-Command code -ErrorAction SilentlyContinue) -or (Test-Path (Join-Path $env:APPDATA "Code")) -or (Get-Command code-insiders -ErrorAction SilentlyContinue)) { Setup-Vscode }
  }
}
Info "完成"
