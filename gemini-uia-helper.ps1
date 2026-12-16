#requires -Version 5.1
<#
.SYNOPSIS
  gemini-uia-helper.ps1 — Windows 版 Gemini 桌面 App 的 UI Automation 驱动助手。
.DESCRIPTION
  对应 macOS 版 ax_helper.swift 的角色：所有对 Gemini 窗口的读写都经由此脚本，
  对外保持同样的「子命令 + stdout 末行 JSON + 退出码」契约。
  仅依赖 Windows 自带的 UIAutomationClient / UIAutomationTypes（PowerShell 5.1 自带 .NET Framework）。
  控件定位走 config/selectors.json 配置 + 内置启发式，便于在真机上用 dump 子命令校准。
#
Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
$VP = [System.Windows.Automation.ValuePattern]::Pattern
$IP = [System.Windows.Automation.InvokePattern]::Pattern
$SIP = [System.Windows.Automation.SelectionItemPattern]::Pattern
$TP = [System.Windows.Automation.TextPattern]::Pattern

$SCRIPT_DIR = Split-Path -Parent $MyInvocation.MyCommand.Path
$CONFIG_DIR = if ($env:GEMINIDOCK_CONFIG_DIR) { $env:GEMINIDOCK_CONFIG_DIR } else { Join-Path $env:APPDATA "geminidock" }
$CONFIG_FILE = Join-Path $SCRIPT_DIR "config\selectors.json"
$CONNECTED_FILE = Join-Path $CONFIG_DIR "connected_folders.json"
$CONV_INDEX_FILE = Join-Path $CONFIG_DIR "conv_index.json"
$DEFAULT_ROOTS = @((Join-Path $env:USERPROFILE "work"), (Join-Path $env:USERPROFILE "Projects"))

# 退出码：0 ok / 2 参数 / 10 UIA 不可用 / 11 无窗口 / 12 模式或新对话失败 / 13 未连接或无槽 / 14 输入提交失败
function Emit([int]$code, [hashtable]$obj) {
  if (-not $obj.ContainsKey("code")) { $obj["code"] = $code }
  if (-not $obj.ContainsKey("ok")) { $obj["ok"] = ($code -eq 0) }
  [Console]::Out.WriteLine(($obj | ConvertTo-Json -Compress -Depth 12))
  [Console]::Out.Flush()
  exit $code
}
function Ok([hashtable]$obj) { Emit 0 $obj }
function Fail([int]$code, [string]$msg) { Emit $code @{ ok = $false; error = $msg } }
function Ensure-Dir([string]$path) { $d = Split-Path -Parent $path; if ($d -and -not (Test-Path $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null } }
function Read-Json([string]$path) { if (Test-Path $path) { try { return (Get-Content -Raw -Encoding UTF8 $path | ConvertFrom-Json) } catch { return $null } } return $null }
function Write-Json([string]$path, $obj) { Ensure-Dir $path; $obj | ConvertTo-Json -Depth 12 | Set-Content -Encoding UTF8 -Path $path }
function Canon([string]$raw) {
  if (-not $raw) { return "" }
  if ($raw -eq "~") { return $env:USERPROFILE }
  if ($raw.StartsWith("~\") -or $raw.StartsWith("~/")) { $raw = $env:USERPROFILE + $raw.Substring(1) }
  try { return (Resolve-Path -LiteralPath $raw).ProviderPath } catch {}
  try { return [System.IO.Path]::GetFullPath($raw) } catch { return $raw }
}

function Get-Selectors() {
  $d = @{
    window_name_contains = @("Gemini")
    task_mode_button = @(@{ name = "Task"; type = "Button" }, @{ name = "任务"; type = "Button" })
    new_task_button = @(@{ name = "New task"; type = "Button" }, @{ name = "新任务"; type = "Button" })
    composer_edit = @(@{ type = "Edit" }, @{ automation_id = "composer" })
    send_button = @(@{ name = "Send"; type = "Button" }, @{ name = "发送"; type = "Button" })
    stop_button = @(@{ name = "Stop"; type = "Button" }, @{ name = "停止"; type = "Button" })
    folder_attach = @(@{ name = "Add files"; type = "Button" }, @{ name = "添加文件"; type = "Button" })
    model_button = @(@{ name = "Model"; type = "Button" }, @{ name = "模型"; type = "Button" })
    confirm_button = @(@{ name = "Continue"; type = "Button" }, @{ name = "继续"; type = "Button" }, @{ name = "OK"; type = "Button" })
  }
  if (Test-Path $CONFIG_FILE) { try { $u = Get-Content -Raw -Encoding UTF8 $CONFIG_FILE | ConvertFrom-Json; foreach ($p in $u.PSObject.Properties) { $d[$p.Name] = $p.Value } } catch {} }
  return $d
}
function Match-Spec($el, $spec) {
  try {
    if ($spec.type -and ($el.Current.ControlType.ProgrammaticName -notlike ("ControlType." + $spec.type + "*"))) { return $false }
    if ($spec.name -and $el.Current.Name -ne $spec.name) { return $false }
    if ($spec.name_contains -and $el.Current.Name -notlike ("*" + $spec.name_contains + "*")) { return $false }
    if ($spec.automation_id -and $el.Current.AutomationId -ne $spec.automation_id) { return $false }
    if ($spec.class_name -and $el.Current.ClassName -ne $spec.class_name) { return $false }
    return $true
  } catch { return $false }
}
function Find-BySpecs($root, $specs) {
  if (-not $root -or -not $specs) { return $null }
  $all = $root.FindAll($TS::Descendants, $AE::TrueCondition)
  foreach ($el in $all) { foreach ($spec in $specs) { if (Match-Spec $el $spec) { return $el } } }
  return $null
}
function Find-AllBySpecs($root, $specs) {
  $out = @()
  if (-not $root -or -not $specs) { return $out }
  $all = $root.FindAll($TS::Descendants, $AE::TrueCondition)
  foreach ($el in $all) { foreach ($spec in $specs) { if (Match-Spec $el $spec) { $out += $el; break } } }
  return $out
}
function Get-GeminiWindow() {
  $wins = $AE::RootElement.FindAll($TS::Children, $AE::TrueCondition)
  $names = @((Get-Selectors).window_name_contains)
  foreach ($w in $wins) { $n = $w.Current.Name; foreach ($nm in $names) { if ($n -like ("*" + $nm + "*")) { return $w } } }
  foreach ($w in $wins) { if ($w.Current.ClassName -like "*Chrome_WidgetWin*") { return $w } }
  return $null
}
function Find-GeminiProcess() { return Get-Process -Name "Gemini" -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } }
function Invoke-El($el) {
  if (-not $el) { return $false }
  try { $p = $el.GetCurrentPattern($IP); $p.Invoke(); return $true } catch {}
  try { $p = $el.GetCurrentPattern($SIP); $p.Select(); return $true } catch {}
  try { $r = $el.Current.BoundingRectangle; if ($r.Width -gt 0 -and $r.Height -gt 0) {
      $pt = New-Object System.Drawing.Point ([int]($r.X + $r.Width / 2)), ([int]($r.Y + $r.Height / 2))
      [System.Windows.Forms.Cursor]::Position = $pt; return $true } } catch {}
  return $false
}
function Set-ElValue($el, [string]$text) {
  if (-not $el) { return $false }
  try { $p = $el.GetCurrentPattern($VP); $p.SetValue($text); return $true } catch {}
  try { $p = $el.GetCurrentPattern($TP); $p.SetText($text); return $true } catch {}
  return $false
}

# ---------- check / dump ----------
function Cmd-Check() {
  $uiaOk = $true; try { $null = $AE::RootElement.Current.Name } catch { $uiaOk = $false }
  if (-not $uiaOk) { Emit 10 @{ ok = $false; error = "UI Automation 不可用"; trusted = $false } }
  $proc = Find-GeminiProcess; $win = Get-GeminiWindow
  if (-not $proc -or -not $win) { Emit 11 @{ ok = $false; error = "未找到 Gemini.exe 主窗口"; gemini_installed = $false; gemini_running = $false } }
  Ok @{ message = "Gemini 窗口与 UIA 均可用"; trusted = $true; gemini_installed = $true; gemini_running = $true; window_title = $win.Current.Name; process_id = $proc.Id }
}
function Dump-El($el, [int]$depth, [int]$maxDepth, $sb) {
  if ($null -eq $el -or $depth -gt $maxDepth) { return }
  try {
    $c = $el.Current; $indent = "  " * $depth
    $tag = $c.ControlType.ProgrammaticName -replace "ControlType\.", ""
    [void]$sb.AppendLine(($indent + "- " + $tag + " | name=" + $c.Name + " | id=" + $c.AutomationId + " | class=" + $c.ClassName))
    foreach ($k in $el.FindAll($TS::Children, $AE::TrueCondition)) { Dump-El $k ($depth + 1) $maxDepth $sb }
  } catch {}
}
function Cmd-Dump([int]$maxDepth = 25) {
  $win = Get-GeminiWindow; if (-not $win) { Emit 11 @{ ok = $false; error = "未找到 Gemini 主窗口" } }
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.AppendLine(("WINDOW: " + $win.Current.Name)); Dump-El $win 0 $maxDepth $sb
  Ok @{ dump = $sb.ToString(); window_title = $win.Current.Name }
}

# ---------- 目录连接账本 ----------
function Read-Connected() { $j = Read-Json $CONNECTED_FILE; if ($j -and $j.folders) { return @($j.folders) } return @() }
function Save-Connected([string[]]$folders, [string]$userAlias = "") { Write-Json $CONNECTED_FILE @{ folders = @($folders | Sort-Object -Unique); active_user_alias = $userAlias; updated_at = (Get-Date).ToString("o") } }
function Find-BestRoot([string]$target, [string[]]$roots) {
  $best = ""; foreach ($r in $roots) { if (-not $r) { continue }
    if ($target -eq $r -or $target.StartsWith($r + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) { if ($r.Length -gt $best.Length) { $best = $r } } }
  return $best
}
function Cmd-ResolveMount([string]$dir) {
  if (-not $dir) { Fail 2 "resolve-mount 需要 --dir 参数" }
  $abs = Canon $dir; $connected = Read-Connected; $best = Find-BestRoot $abs $connected
  $mode = if (-not $best) { "unconnected" } elseif ($best -eq $abs) { "exact" } else { "parent" }
  $j = Read-Json $CONNECTED_FILE; $alias = if ($j -and $j.active_user_alias) { $j.active_user_alias } else { "" }
  Ok @{ message = "已解析目录挂接点"; folder_mode = $mode; mount_dir = $best; target_dir = $abs; connected_folders = $connected; active_user_alias = $alias; recommended_roots = @{} }
}
function Cmd-ConnectFolder([string]$dir, [switch]$Ui) {
  if (-not $dir) { Fail 2 "connect-folder 需要 --dir 参数" }
  $abs = Canon $dir; if (-not (Test-Path -LiteralPath $abs)) { Fail 2 "目录不存在：$abs" }
  $connected = @((Read-Connected) + @($abs)) | Sort-Object -Unique; Save-Connected $connected
  $fg = 0.0
  if ($Ui) { $win = Get-GeminiWindow; if ($win) { $sel = Get-Selectors; $btn = Find-BySpecs $win $sel.folder_attach; if ($btn) { $null = Invoke-El $btn; Start-Sleep -Milliseconds 400 } }; $fg = 0.4 }
  Ok @{ message = "父目录已登记到 geminidock 连接账本"; folder_mode = "exact"; mount_dir = $abs; foreground_sec = $fg; connected_folders = $connected }
}
function Cmd-SetupRoots([string[]]$roots) {
  foreach ($r in $roots) { $abs = Canon $r; if (Test-Path -LiteralPath $abs) { Save-Connected @((Read-Connected) + @($abs)) } }
  Ok @{ message = "推荐父目录已登记"; folders = (Read-Connected) }
}

# ---------- 会话索引 ----------
function New-ConvId() { return "conv-" + (Get-Date).ToString("yyyyMMddHHmmssfff") + "-" + ([guid]::NewGuid().ToString("N").Substring(0, 8)) }
function Read-ConvIndex() {
  $h = @{ conversations = @{} }; $j = Read-Json $CONV_INDEX_FILE
  if ($j -and $j.conversations) { foreach ($p in $j.conversations.PSObject.Properties) { $h.conversations[$p.Name] = $p.Value } }
  return $h
}
function Save-ConvIndex($idx) { Write-Json $CONV_INDEX_FILE $idx }
function Cmd-PreparePoolSlot([string]$dir) {
  if (-not $dir) { Fail 2 "prepare-pool-slot 需要 --dir 参数" }
  $win = Get-GeminiWindow; if (-not $win) { Emit 11 @{ ok = $false; error = "未找到 Gemini 主窗口" } }
  $sel = Get-Selectors; $btn = Find-BySpecs $win $sel.new_task_button
  if (-not $btn) { Emit 12 @{ ok = $false; error = "未找到新建任务按钮；请用 dump 校准 new_task_button" } }
  $null = Invoke-El $btn; Start-Sleep -Milliseconds 500
  $cid = New-ConvId; $idx = Read-ConvIndex
  $idx.conversations[$cid] = @{ mount_dir = (Canon $dir); created_at = (Get-Date).ToString("o"); status = "idle" }
  Save-ConvIndex $idx
  Ok @{ conv_id = $cid; mount_dir = (Canon $dir); slot_idle_ready = $true; message = "已新建空闲任务槽" }
}

# ---------- 任务模式 / 会话辅助 ----------
function Ensure-TaskMode($win) {
  $sel = Get-Selectors
  $btn = Find-BySpecs $win $sel.task_mode_button
  if (-not $btn) { return $false }
  $null = Invoke-El $btn; Start-Sleep -Milliseconds 450
  return $true
}
function Sidebar-Conversations($win) {
  $sel = Get-Selectors
  $items = Find-AllBySpecs $win @(@{ type = "ListItem" }, @{ type = "Button"; name_contains = "·" })
  return $items
}
function Conv-ByIndexId($win, [string]$cid) {
  $idx = Read-ConvIndex
  $entry = if ($idx.conversations.ContainsKey($cid)) { $idx.conversations[$cid] } else { $null }
  $items = Sidebar-Conversations $win
  if ($entry -and $entry.title) { foreach ($it in $items) { if ($it.Current.Name -eq $entry.title) { return $it } } }
  return $null
}

# ---------- composer-ready（只读草稿检查，对齐 macOS composer-ready） ----------
function Get-ElValue($el, [switch]$IncludeText) {
  $val = ""
  try { $p = $el.GetCurrentPattern($VP); $val = [string]$p.Current.Value } catch {}
  if (-not $val) { try { $p = $el.GetCurrentPattern($TP); $val = [string]$p.Document.GetText(0, -1) } catch {} }
  $len = if ($val) { $val.Length } else { 0 }
  $o = @{ composer_ready = [bool]$el; composer_has_draft = ($len -gt 0); composer_draft_len = $len }
  if ($IncludeText) { $o["composer_draft_text"] = $val }
  return $o
}
function Cmd-ComposerReady([switch]$IncludeDraft) {
  $win = Get-GeminiWindow; if (-not $win) { Emit 11 @{ ok = $false; error = "未找到 Gemini 主窗口" } }
  $sel = Get-Selectors; $edit = Find-BySpecs $win $sel.composer_edit
  $o = Get-ElValue $edit -IncludeText:$IncludeDraft
  Ok $o
}
# ---------- dispatch（核心派发） ----------
function Cmd-Dispatch([hashtable]$a) {
  $dir = $a.dir; $prompt = $a.prompt
  if (-not $dir -or -not $prompt) { Fail 2 "dispatch 需要 --dir 与 --prompt" }
  $win = Get-GeminiWindow; if (-not $win) { Emit 11 @{ ok = $false; error = "未找到 Gemini 主窗口" } }
  $mount = if ($a["mount-dir"]) { Canon $a["mount-dir"] } else { Canon $dir }
  # 1) 目录登记（Windows 侧 geminidock 账本）
  if (-not ((Read-Connected) -contains $mount)) { Save-Connected @((Read-Connected) + @($mount)) }
  # 2) 选会话：preferred-conv 优先，否则新建任务槽；排除 exclude-conv
  $excluded = @(); if ($a["exclude-conv"]) { $excluded = @($a["exclude-conv"]) }
  $preferred = @(); if ($a["preferred-conv"]) { $preferred = @($a["preferred-conv"]) }
  $cid = ""
  foreach ($p in $preferred) { if ($excluded -notcontains $p) { $cid = $p; break } }
  $reused = $false
  if ($cid) { $existing = Conv-ByIndexId $win $cid; if ($existing) { $null = Invoke-El $existing; $reused = $true; Start-Sleep -Milliseconds 450 } else { $cid = "" } }
  if (-not $cid) {
    # 不在池内则新建：优先用无历史的空白会话，靠新任务按钮
    $sel = Get-Selectors; $newBtn = Find-BySpecs $win $sel.new_task_button
    if ($newBtn) { $null = Invoke-El $newBtn; Start-Sleep -Milliseconds 450 }
    $cid = New-ConvId
  }
  # 3) 切任务模式（best-effort：已在该模式时按钮不存在也继续）
  $null = Ensure-TaskMode $win
  # 4) 找输入框并写入提示词
  $sel = Get-Selectors; $edit = Find-BySpecs $win $sel.composer_edit
  if (-not $edit) { Emit 14 @{ ok = $false; error = "未找到输入框；请用 dump 校准 composer_edit" } }
  if (-not (Set-ElValue $edit $prompt)) { Emit 14 @{ ok = $false; error = "写入输入框失败" } }
  Start-Sleep -Milliseconds 250
  # 5) 点发送（best-effort，真机需校准 send_button）
  $send = Find-BySpecs $win $sel.send_button
  $sent = $false; if ($send) { $sent = Invoke-El $send }
  if (-not $sent) {
    # 兜底：把光标放输入框按 Enter
    try { $edit.SetFocus(); [System.Windows.Forms.SendKeys]::SendWait("{ENTER}"); $sent = $true } catch {}
  }
  if (-not $sent) { Emit 14 @{ ok = $false; error = "提交失败；请用 dump 校准 send_button" } }
  # 6) 更新会话索引
  $idx = Read-ConvIndex
  $entry = if ($idx.conversations.ContainsKey($cid)) { $idx.conversations[$cid] } else { @{} }
  $entry.mount_dir = $mount; $entry.status = "busy"; $entry.last_used_at = (Get-Date).ToString("o")
  $idx.conversations[$cid] = $entry; Save-ConvIndex $idx
  if (-not $a["skip-post-wait"]) { Start-Sleep -Milliseconds 600 }
  Ok @{ conv_id = $cid; mount_dir = $mount; dispatch_mode = if ($reused) { "reuse" } else { "new" };
       message = "任务已提交"; model_tier = ""; model_readable = $false; model_changed = $false; slot_idle_ready = $false }
}

# ---------- conv-status ----------
function Cmd-ConvStatus([string]$cid) {
  if (-not $cid) { Fail 2 "conv-status 需要 --conv-id" }
  $win = Get-GeminiWindow; if (-not $win) { Emit 11 @{ ok = $false; error = "未找到 Gemini 主窗口" } }
  $sel = Get-Selectors
  $stopBtn = Find-BySpecs $win $sel.stop_button
  $hasStop = [bool]$stopBtn
  $idx = Read-ConvIndex; $found = $idx.conversations.ContainsKey($cid)
  $desc = ""; $item = Conv-ByIndexId $win $cid; if ($item) { $desc = $item.Current.Name }
  Ok @{ conv_found = $found; in_progress = $hasStop; needs_attention = $false; sidebar_busy = $hasStop;
       has_stop_button = $hasStop; sidebar_desc = $desc; continued = $false }
}

# ---------- stop / click-stop ----------
function Cmd-StopConv([string]$cid, [switch]$ClickOnly) {
  if (-not $cid) { Fail 2 "stop-conv 需要 --conv-id" }
  $win = Get-GeminiWindow; if (-not $win) { Emit 11 @{ ok = $false; error = "未找到 Gemini 主窗口" } }
  $sel = Get-Selectors; $btn = Find-BySpecs $win $sel.stop_button
  $stopped = $false; if ($btn) { $stopped = Invoke-El $btn }
  $idx = Read-ConvIndex; if ($idx.conversations.ContainsKey($cid)) { $idx.conversations[$cid].status = "stopped"; Save-ConvIndex $idx }
  if (-not $stopped) { Ok @{ stopped = $false; message = "未找到停止按钮（可能已结束）；索引已标记 stopped" } }
  Ok @{ stopped = $true; message = "已点击停止按钮" }
}

# ---------- dismiss-backup-prompt ----------
function Cmd-DismissBackup() {
  $win = Get-GeminiWindow; if (-not $win) { Emit 11 @{ ok = $false; error = "未找到 Gemini 主窗口" } }
  $sel = Get-Selectors; $btn = Find-BySpecs $win $sel.confirm_button
  $skipped = $false; if ($btn) { $skipped = Invoke-El $btn }
  Ok @{ backup_skipped = $skipped; message = "备份上限提示卡片处理完成" }
}

# ---------- read-model ----------
function Cmd-ReadModel() {
  $win = Get-GeminiWindow; if (-not $win) { Emit 11 @{ ok = $false; error = "未找到 Gemini 主窗口" } }
  $sel = Get-Selectors; $btn = Find-BySpecs $win $sel.model_button
  $tier = ""; if ($btn) { $tier = $btn.Current.Name }
  Ok @{ model_readable = [bool]$tier; model_tier = $tier; available_models = @(); message = "模型档位读取结果" }
}

# ---------- rename-conv ----------
function Cmd-RenameConv([string]$cid, [string]$title) {
  if (-not $cid -or -not $title) { Fail 2 "rename-conv 需要 --conv-id 与 --title" }
  $idx = Read-ConvIndex
  if (-not $idx.conversations.ContainsKey($cid)) { $idx.conversations[$cid] = @{} }
  $idx.conversations[$cid].title = $title; Save-ConvIndex $idx
  Ok @{ renamed = $true; conv_title = $title; conv_id = $cid; message = "会话标题已登记（Windows 侧账本）" }
}

# ---------- plan-desktop-restore（对齐 macOS 版占位命令） ----------
function Cmd-PlanRestore([string]$state) {
  $steps = @(); if ($state -ne "front") { $steps += "activate_window" }
  Ok @{ desktop_restored = ($steps.Count -gt 0); gemini_prev_state = $state; restore_steps = $steps; restore_sec = 0.0 }
}

# ---------- main 分派 ----------
function Get-Arg([string[]]$argv, [string]$name, [string]$default = "") {
  for ($i = 0; $i -lt $argv.Count; $i++) { if ($argv[$i] -eq $name -and ($i + 1) -lt $argv.Count) { return $argv[$i + 1] } }
  return $default
}
function Has-Flag([string[]]$argv, [string]$name) { return ($argv -contains $name) }
function Get-ArgMulti([string[]]$argv, [string]$name) {
  $out = @(); for ($i = 0; $i -lt $argv.Count; $i++) { if ($argv[$i] -eq $name -and ($i + 1) -lt $argv.Count) { $out += $argv[$i + 1] } }; return $out
}

$argv = @($args)
if ($argv.Count -lt 1) { Fail 2 "用法: gemini-uia-helper.ps1 <check|composer-ready|dump|resolve-mount|connect-folder|setup-roots|prepare-pool-slot|dispatch|conv-status|continue-conv|stop-conv|click-stop|dismiss-backup-prompt|read-model|rename-conv|plan-desktop-restore> [选项]" }
$cmd = $argv[0]
try {
  switch ($cmd) {
    "check" { Cmd-Check }
    "composer-ready" { Cmd-ComposerReady -IncludeDraft:(Has-Flag $argv "--include-draft") }
    "dump" { Cmd-Dump ([int](Get-Arg $argv "--depth" "25")) }
    "resolve-mount" { Cmd-ResolveMount (Get-Arg $argv "--dir") }
    "connect-folder" { Cmd-ConnectFolder (Get-Arg $argv "--dir") -Ui:(Has-Flag $argv "--allow-folder-menu") }
    "setup-roots" { Cmd-SetupRoots @($argv[1..($argv.Count - 1)]) }
    "prepare-pool-slot" { Cmd-PreparePoolSlot (Get-Arg $argv "--dir") }
    "dispatch" {
      $da = @{
        dir = (Get-Arg $argv "--dir"); prompt = (Get-Arg $argv "--prompt");
        "mount-dir" = (Get-Arg $argv "--mount-dir"); model = (Get-Arg $argv "--model");
        "preferred-conv" = @(Get-ArgMulti $argv "--preferred-conv");
        "exclude-conv" = @(Get-ArgMulti $argv "--exclude-conv");
        "skip-post-wait" = (Has-Flag $argv "--skip-post-wait")
      }
      Cmd-Dispatch $da
    }
    "conv-status" { Cmd-ConvStatus (Get-Arg $argv "--conv-id") }
    "continue-conv" {
      $ca = @{ dir = (Get-Arg $argv "--dir"); prompt = (Get-Arg $argv "--prompt");
        "mount-dir" = (Get-Arg $argv "--mount-dir"); "preferred-conv" = @((Get-Arg $argv "--conv-id"));
        "skip-post-wait" = $true }
      Cmd-Dispatch $ca
    }
    "stop-conv" { Cmd-StopConv (Get-Arg $argv "--conv-id") }
    "click-stop" { Cmd-StopConv (Get-Arg $argv "--conv-id") -ClickOnly }
    "dismiss-backup-prompt" { Cmd-DismissBackup }
    "read-model" { Cmd-ReadModel }
    "rename-conv" { Cmd-RenameConv (Get-Arg $argv "--conv-id") (Get-Arg $argv "--title") }
    "plan-desktop-restore" { Cmd-PlanRestore (Get-Arg $argv "--gemini-state" "front") }
    default { Fail 2 ("未知子命令: " + $cmd) }
  }
} catch {
  Fail 13 ("helper 异常: " + $_.Exception.Message)
}
