"""
win_compat — Windows 平台兼容层：集中承接 macOS 版 fcntl/signal/os.kill/后台进程等 POSIX 依赖。
目标：让移植后的 gemini-app-run / run_status.py / mcp_server.py 主逻辑尽量保持原样。
"""
from __future__ import annotations
import os
import sys
import subprocess
from pathlib import Path

IS_WINDOWS = (os.name == "nt")
try:
    import msvcrt
except ImportError:
    msvcrt = None

LOCK_EX = 2
LOCK_NB = 4
LOCK_UN = 8

_LOCKED_FDS = set()

def flock_compat(handle, op):
    fd = handle if isinstance(handle, int) else handle.fileno()
    fobj = None if isinstance(handle, int) else handle
    if IS_WINDOWS:
        if op & LOCK_UN:
            if fd in _LOCKED_FDS:
                msvcrt.locking(fd, msvcrt.LK_UNLCK, 1)
                _LOCKED_FDS.discard(fd)
            return
        if fobj is not None:
            fobj.seek(0)
        flags = msvcrt.LK_NBLCK if (op & LOCK_NB) else msvcrt.LK_LOCK
        msvcrt.locking(fd, flags, 1)
        _LOCKED_FDS.add(fd)
    else:
        import fcntl as _f
        po = 0
        if op & LOCK_EX: po |= _f.LOCK_EX
        if op & LOCK_NB: po |= _f.LOCK_NB
        if op & LOCK_UN: po |= _f.LOCK_UN
        _f.flock(fd, po)


def pid_alive(pid: int) -> bool:
    if not pid or pid <= 0:
        return False
    if IS_WINDOWS:
        import ctypes
        k = ctypes.windll.kernel32
        h = k.OpenProcess(0x1000, False, int(pid))
        if not h:
            return False
        try:
            code = ctypes.c_ulong()
            ok = k.GetExitCodeProcess(h, ctypes.byref(code))
            return bool(ok) and code.value == 259
        finally:
            k.CloseHandle(h)
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True

def kill_pid(pid: int) -> None:
    if pid <= 0:
        return
    if IS_WINDOWS:
        subprocess.run(["taskkill", "/PID", str(pid), "/F", "/T"], capture_output=True, text=True, timeout=10)
    else:
        import signal
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass

def detached_popen_kwargs() -> dict:
    if IS_WINDOWS:
        # Windows 专属常量在 macOS/Linux 的 subprocess 上不存在；用数值常量
        # (CREATE_NEW_PROCESS_GROUP=0x200, DETACHED_PROCESS=0x8) 保证跨平台可测。
        flags = getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0x200) | \
                getattr(subprocess, "DETACHED_PROCESS", 0x8)
        return {"creationflags": flags, "close_fds": False}
    return {"start_new_session": True}

def default_state_dir() -> Path:
    raw = os.environ.get("GEMINI_APP_RUN_STATE_DIR", "").strip()
    if raw:
        return Path(raw).expanduser()
    if IS_WINDOWS:
        base = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
        return Path(base) / "geminidock" / "gemini-app-run-state"
    return Path("/tmp/gemini-app-run-state")

def path_sep() -> str:
    return ";" if IS_WINDOWS else ":"

def extend_path(env: dict, extra_dirs) -> dict:
    sep = path_sep()
    cur = [p for p in env.get("PATH", "").split(sep) if p]
    for p in extra_dirs:
        if str(p) not in cur:
            cur.append(str(p))
    env["PATH"] = sep.join(cur)
    return env

def safe_print(text: str) -> None:
    try:
        print(text)
    except UnicodeEncodeError:
        sys.stdout.buffer.write((text + "\n").encode("utf-8", "replace"))

def build_helper_cmd(helper_path, args: list) -> list:
    if IS_WINDOWS and str(helper_path).lower().endswith(".ps1"):
        return ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(helper_path)] + list(args)
    return [str(helper_path)] + list(args)

def helper_script_path(script_dir: Path) -> Path:
    override = os.environ.get("GEMINI_APP_RUN_HELPER_BIN")
    if override:
        return Path(override)
    return Path(script_dir) / ("gemini-uia-helper.ps1" if IS_WINDOWS else "gemini-ax-helper")

GEMINI_PROCESS_NAME = "Gemini.exe"


def win_gemini_pids():
    """Windows 上返回 Gemini.exe 进程 [(pid, uptime_sec)]。"""
    out = []
    try:
        import datetime
        ps_cmd = (
            "Get-CimInstance Win32_Process -Filter "
            "\"name='Gemini.exe'\" | "
            "ForEach-Object { \"$($_.ProcessId),$($_.CreationDate.Ticks)\" }"
        )
        ps = subprocess.run(
            ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps_cmd],
            capture_output=True, text=True, timeout=8,
        )
        if ps.returncode != 0:
            return out
        epoch = datetime.datetime(1, 1, 1)
        for line in ps.stdout.splitlines():
            parts = line.strip().split(",")
            if len(parts) != 2:
                continue
            try:
                pid = int(parts[0]); ticks = int(parts[1])
            except ValueError:
                continue
            created = epoch + datetime.timedelta(microseconds=ticks // 10)
            up = max(0.0, (datetime.datetime.utcnow() - created).total_seconds())
            out.append((pid, up))
    except Exception:
        pass
    return out

def find_gemini_exe():
    candidates = [
        os.environ.get("GEMINI_EXE", ""),
        str(Path(os.environ.get("LOCALAPPDATA", "")) / "Google" / "Gemini" / "Gemini.exe"),
        str(Path(os.environ.get("LOCALAPPDATA", "")) / "Programs" / "Google" / "Gemini" / "Gemini.exe"),
        str(Path(os.environ.get("ProgramFiles", "")) / "Google" / "Gemini" / "Gemini.exe"),
    ]
    for c in candidates:
        if c and Path(c).exists():
            return c
    return ""

def win_restart_gemini(probe_conv_id="", eprint=None):
    import time
    emit = eprint or (lambda m: print(m, file=sys.stderr))
    t0 = time.monotonic()
    for pid, _up in win_gemini_pids():
        subprocess.run(["powershell.exe", "-NoProfile", "-Command", f"(Get-Process -Id {pid}).CloseMainWindow()"], capture_output=True, timeout=10)
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline and win_gemini_pids():
        time.sleep(0.5)
    for pid, _up in win_gemini_pids():
        kill_pid(pid)
    time.sleep(1)
    exe = find_gemini_exe()
    if not exe:
        return False, "gemini_not_installed", max(0.0, time.monotonic() - t0)
    try:
        subprocess.Popen([exe], **detached_popen_kwargs())
    except Exception as exc:
        return False, f"start_failed({exc})", max(0.0, time.monotonic() - t0)
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        if win_gemini_pids():
            return True, "ok", max(0.0, time.monotonic() - t0)
        time.sleep(0.5)
    return False, "start_timeout", max(0.0, time.monotonic() - t0)



# 供 Python 主程序 fcntl = FLockModule 直接替换标准 fcntl 模块使用
FLockModule = type(
    "F",
    (),
    {
        "LOCK_EX": LOCK_EX,
        "LOCK_NB": LOCK_NB,
        "LOCK_UN": LOCK_UN,
        "flock": staticmethod(flock_compat),
    },
)
