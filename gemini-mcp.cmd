@echo off
setlocal EnableExtensions
rem GeminiDock Windows MCP stdio server 启动包装
set PYTHONUTF8=1
set PYTHONIOENCODING=utf-8
where py >nul 2>&1
if %errorlevel% EQU 0 (
  py -3 "%~dp0mcp_server.py" %*
  exit /b %errorlevel%
)
where python >nul 2>&1
if %errorlevel% EQU 0 (
  python "%~dp0mcp_server.py" %*
  exit /b %errorlevel%
)
echo [gemini-mcp] 未找到 Python 3 1>&2
exit /b 15
