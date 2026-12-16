#requires -Version 5.1
<#
.SYNOPSIS
  把 GeminiDock 的 MCP server 注册到本机宿主 Agent（Windows 版）。
.DESCRIPTION
  用仓库内的 gemini-mcp.cmd 作为 MCP 入口（自带 UTF-8 环境），幂等写入各宿主的 MCP 配置，
  修改前自动备份 .bak。支持 codex / claude / cursor / antigravity / all。
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\setup-agent.ps1 -Agent all
#>
param(
  [Parameter(Mandatory=$true)]
  [ValidateSet("codex","claude","cursor","antigravity","all")]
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
  $data = @{}
  if (Test-Path -LiteralPath $cfg) {
    try { $data = Get-Content -Raw -Encoding UTF8 $cfg | ConvertFrom-Json } catch { $data = @{} }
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

Write-Host "=== GeminiDock MCP 注册 (Windows) ==="
Info "MCP 入口: $MCP_CMD"
switch ($Agent) {
  "codex"       { Setup-Codex }
  "claude"      { Setup-Claude }
  "cursor"      { Setup-Cursor }
  "antigravity" { Setup-Antigravity }
  "all"         { Setup-Codex; Setup-Claude; Setup-Cursor; Setup-Antigravity }
}
Info "完成"
