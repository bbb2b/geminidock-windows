#requires -Version 5.1
<#
.SYNOPSIS
  GeminiDock Windows 版安装 / 自检脚本。
.DESCRIPTION
  在安装目录建立 CLI 包装（gemini-app-run.cmd / gemini-mcp.cmd），把 bin 目录写入用户 PATH，
  探测 Python 3 与 Gemini.exe，最后跑一次 gemini-app-run check 自检。重复运行幂等。
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install.ps1
  powershell -ExecutionPolicy Bypass -File .\install.ps1 -InstallDir $env:LOCALAPPDATA\geminidock -AddPath -SkipCheck
#>
param(
  [string]$InstallDir = $PSScriptRoot,
  [switch]$AddPath,
  [switch]$SkipCheck,
  [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
function Info($m) { Write-Host "[geminidock] $m" }
function Warn($m) { Write-Warning "$m" }

Info "安装目录: $InstallDir"
if (-not (Test-Path -LiteralPath $InstallDir)) {
  if ($DryRun) { Info "[dry-run] 将创建 $InstallDir" } else { New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null }
}

# 1) 需要文件就位
$need = @('gemini-app-run','mcp_server.py','run_status.py','win_compat.py','gemini-uia-helper.ps1','gemini-app-run.cmd','gemini-mcp.cmd')
foreach ($f in $need) {
  $src = Join-Path $PSScriptRoot $f
  if (-not (Test-Path -LiteralPath $src)) { throw "缺少文件: $src" }
  $dst = Join-Path $InstallDir $f
  if ($DryRun) { Info "[dry-run] 复制 $f -> $dst" }
  else {
    Copy-Item -LiteralPath $src -Destination $dst -Force
  }
}

# 2) Python 3 探测（ py 启动器优先 ）
$pyCmd = $null; $pyArgs = @()
if (Get-Command py -ErrorAction SilentlyContinue) { $pyCmd = 'py'; $pyArgs = @('-3') }
elseif (Get-Command python -ErrorAction SilentlyContinue) { $pyCmd = 'python' }
else { Warn '未找到 Python 3，CLI/MCP 包装将无法运行；请安装 python.org 或 Microsoft Store 版本' }
if ($pyCmd) { Info "Python 启动器: $pyCmd $($pyArgs -join ' ')" }

# 3) Gemini.exe 探测
$gemini = $env:GEMINI_EXE
if (-not $gemini) {
  foreach ($c in @(
      (Join-Path $env:LOCALAPPDATA 'Google\Gemini\Gemini.exe'),
      (Join-Path $env:LOCALAPPDATA 'Programs\Google\Gemini\Gemini.exe'),
      (Join-Path $env:ProgramFiles 'Google\Gemini\Gemini.exe')
    )) { if (Test-Path -LiteralPath $c) { $gemini = $c; break } }
}
if ($gemini) { Info "Gemini.exe: $gemini" } else { Warn '未找到 Gemini.exe；请安装 Windows 版 Gemini 桌面应用 (gemini.google/desktop)' }

# 4) 用户 PATH 追加安装目录与 bin 目录
if ($AddPath) {
  $binDir = Join-Path $InstallDir 'bin'
  if (-not $DryRun -and -not (Test-Path -LiteralPath $binDir)) { New-Item -ItemType Directory -Force -Path $binDir | Out-Null }
  $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
  $parts = if ($userPath) { $userPath -split ';' } else { @() }
  $missing = @($InstallDir, $binDir) | Where-Object { $p = $_; -not ($parts | Where-Object { $_ -ieq $p }) }
  if ($missing.Count -gt 0) {
    $newPath = (($parts + @($missing)) | Where-Object { $_ }) -join ';'
    if ($DryRun) { Info "[dry-run] 追加到用户 PATH: $($missing -join '; ')" }
    else { [Environment]::SetEnvironmentVariable('Path', $newPath, 'User'); Info '已写入用户 PATH（需重开终端生效）' }
  } else { Info 'PATH 已包含安装目录' }
}

# 5) 自检
if (-not $SkipCheck) {
  if ($DryRun) { Info '[dry-run] 跳过 check 自检' }
  elseif (-not $pyCmd) { Warn '无 Python，跳过 check' }
  else {
    Info '运行 gemini-app-run check ...'
    & $pyCmd @pyArgs (Join-Path $InstallDir 'gemini-app-run') check
    Info "check 退出码: $LASTEXITCODE"
  }
}
Info '安装完成'
