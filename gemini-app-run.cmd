@echo off
setlocal EnableExtensions
rem GeminiDock Windows CLI 启动包装：优先 py 启动器，其次 PATH 中的 python
where py >nul 2>&1
if %errorlevel% EQU 0 (
  py -3 "%~dp0gemini-app-run" %*
  exit /b %errorlevel%
)
where python >nul 2>&1
if %errorlevel% EQU 0 (
  python "%~dp0gemini-app-run" %*
  exit /b %errorlevel%
)
echo [gemini-app-run] 未找到 Python 3，请先安装 python.org 或 Microsoft Store 版本 1>&2
exit /b 15
