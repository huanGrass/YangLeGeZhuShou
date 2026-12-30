"""Test the Windows ZIP on a private desktop using Python 3 and pywin32.

After build-portable.ps1, use its build/portable-<timestamp> as $out.
Compile the test fixture against that exact startup_files.inc with Zig 0.13.

zig c++ -target x86_64-windows-gnu -std=c++17 -municode -U_WIN32_WINNT -D_WIN32_WINNT=0x0A00 -DWINVER=0x0A00 '-Wl,--subsystem,windows' "-I$out" tool/test-startup.cpp -luser32 -lbcrypt -o "$out/simulate.exe"
python -B tool/test-startup.py $zip "$out/simulate.exe"

All test modifications are confined to a disposable extraction under build/.
"""
import argparse
import ctypes as C
import ctypes.wintypes as W
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
from zipfile import ZipFile
import win32event
import win32file
import win32process

ui = C.WinDLL("user32", use_last_error=True)
callback = C.WINFUNCTYPE(W.BOOL, W.HWND, W.LPARAM)
ui.CreateDesktopW.argtypes = [W.LPCWSTR, W.LPCWSTR, C.c_void_p, W.DWORD, W.DWORD, C.c_void_p]
ui.CreateDesktopW.restype = W.HANDLE
ui.CloseDesktop.argtypes = [W.HANDLE]
ui.GetThreadDesktop.argtypes = [W.DWORD]
ui.GetThreadDesktop.restype = W.HANDLE
ui.SetThreadDesktop.argtypes = [W.HANDLE]
ui.EnumDesktopWindows.argtypes = [W.HANDLE, callback, W.LPARAM]
ui.EnumChildWindows.argtypes = [W.HWND, callback, W.LPARAM]
ui.GetClassNameW.argtypes = [W.HWND, W.LPWSTR, C.c_int]
ui.GetWindowTextW.argtypes = [W.HWND, W.LPWSTR, C.c_int]
ui.GetWindowThreadProcessId.argtypes = [W.HWND, C.POINTER(W.DWORD)]
ui.PostMessageW.argtypes = [W.HWND, W.UINT, W.WPARAM, W.LPARAM]
ui.SendMessageTimeoutW.argtypes = [
    W.HWND, W.UINT, W.WPARAM, W.LPARAM, W.UINT, W.UINT, C.c_void_p]


def windows(desktop):
    result = []

    @callback
    def visit(hwnd, _):
        name = C.create_unicode_buffer(256)
        title = C.create_unicode_buffer(256)
        pid = W.DWORD()
        ui.GetClassNameW(hwnd, name, len(name))
        ui.GetWindowTextW(hwnd, title, len(title))
        ui.GetWindowThreadProcessId(hwnd, C.byref(pid))
        result.append((hwnd, pid.value, name.value, title.value))
        return True

    ui.EnumDesktopWindows(desktop, visit, 0)
    return result


def dialog_text(hwnd):
    lines = []

    @callback
    def visit(child, _):
        s = C.create_unicode_buffer(4096)
        ui.SendMessageTimeoutW(child, 0xD, len(s), C.addressof(s), 2, 500, None)
        lines.append(s.value)
        return True

    ui.EnumChildWindows(hwnd, visit, 0)
    return "\n".join(lines)


def test(args, temp, desktop, desktop_name):
    root = temp / "中文路径 有空格"
    root.mkdir()
    with ZipFile(args.zip) as z:
        assert z.testzip() is None
        assert len([n for n in z.namelist() if n.lower().endswith(".exe")]) == 1
        assert not any("startup-" in Path(n).name and n.endswith(".txt") for n in z.namelist())
        z.extractall(root)
    app, = root.glob("*/羊了个助手.exe")
    folder = app.parent
    fixture = folder / "simulate.exe"
    shutil.copyfile(args.fixture, fixture)
    logs = temp / "备用日志"
    logs.mkdir()

    def run(case, expected=None, *, simulated=False, code=None):
        before = set(temp.rglob("startup-*.txt"))
        si = win32process.STARTUPINFO()
        si.lpDesktop = desktop_name
        # The test desktop is never switched to the interactive screen.
        si.dwFlags = subprocess.STARTF_USESHOWWINDOW
        si.wShowWindow = subprocess.SW_HIDE
        command = [str(fixture), case] if simulated else [str(app)]
        process, thread, app_pid, _ = win32process.CreateProcess(
            command[0], subprocess.list2cmdline(command), None, None, False,
            0x400, dict(os.environ, TEMP=str(logs), TMP=str(logs)), str(temp), si)
        thread.Close()
        begin = time.monotonic()
        window = None
        message = ""
        seconds = 25 if case in ("no-frame", "normal") else 8
        try:
            while time.monotonic() - begin < seconds:
                for hwnd, pid, cls, title in windows(desktop):
                    if cls == "#32770" and title == "羊了个助手 · 启动检查":
                        # EnumDesktopWindows can see the dialog before Windows
                        # has created its message label. Do not dismiss it yet.
                        text = dialog_text(hwnd)
                        if "当前阶段" not in text:
                            continue
                        message = text
                        if not ui.PostMessageW(hwnd, 0x10, 0, 0):
                            raise C.WinError(C.get_last_error())
                        break
                    if pid == app_pid and cls == "TileSnapshotPreview":
                        window = hwnd
                if message:
                    break
                if window and not expected and time.monotonic() - begin >= 21:
                    break
                time.sleep(.06)
            if window and win32event.WaitForSingleObject(process, 0) == win32event.WAIT_TIMEOUT:
                ui.PostMessageW(window, 0x10, 0, 0)  # WM_CLOSE in this test only
            assert win32event.WaitForSingleObject(process, 6000) == 0, (case, message, windows(desktop))
            rc = win32process.GetExitCodeProcess(process) & 0xffffffff
            time.sleep(.25)
            written = set(temp.rglob("startup-*.txt")) - before
            if expected:
                assert len(written) == 1, (case, written, message)
                report = written.pop()
                body = report.read_text("utf-8-sig")
                assert str(report) in message, (case, message)
                assert str(temp) not in body and "tile_memory" not in body, body
                assert expected in body and expected in message, (case, message, body)
                if case == "log-fallback":
                    assert report.parent == logs
                if case == "abort":
                    assert "SIGABRT" in body and " + 0x" in body, body
                if case == "incomplete":
                    assert "data\\app.so" in body and "flutter_windows.dll" in body
                if case == "no-frame":
                    assert "等待界面首帧" in body
            else:
                assert window and not written and not message, (case, written, message)
            if code is not None:
                assert rc == code, (case, rc)
            print(f"PASS {case}  {expected or 'no error dialog or log'}  exit={rc:#x}", flush=True)
        finally:
            if win32event.WaitForSingleObject(process, 0) == win32event.WAIT_TIMEOUT:
                win32process.TerminateProcess(process, 1)
                win32event.WaitForSingleObject(process, 5000)
            process.Close()

    # Change only the newly extracted files. Always restore each file before
    # the next scenario, including when an assertion fails.
    def damaged(case, changes, expected):
        saved = {folder / name: (folder / name).read_bytes() for name in changes}
        try:
            for name, content in changes.items():
                target = folder / name
                if content is None:
                    target.unlink()
                else:
                    target.write_bytes(content)
            run(case, expected, code=12)
        finally:
            for target, data in saved.items():
                target.write_bytes(data)

    damaged("incomplete", {"flutter_windows.dll": None, "data/app.so": None}, "缺少文件")
    damaged("native", {"tiles.dll": b"truncated"}, "文件损坏或版本不符")
    script = "data/flutter_assets/policy/expected_moves.mjs"
    data = (folder / script).read_bytes()
    damaged("mixed-build", {script: bytes([data[0] ^ 1]) + data[1:]}, "expected_moves.mjs")
    locked = win32file.CreateFile(str(folder / "data/icudtl.dat"), win32file.GENERIC_READ,
                                  0, None, win32file.OPEN_EXISTING, 0, None)
    try:
        run("locked", "0x00000020", code=12)
    finally:
        locked.Close()
    run("view-error", "0x00000578", simulated=True, code=16)
    run("log-fallback", "S16", simulated=True, code=16)
    run("early-exit", "0xC0000409", simulated=True, code=0xC0000409)
    run("abort", "S19", simulated=True, code=3)
    run("no-frame", "S20", simulated=True, code=0)
    # Extra writable files and caches are not part of the build manifest.
    sentinel = folder / "data/tile_memory/keep.user"
    sentinel.parent.mkdir(exist_ok=True)
    sentinel.write_bytes(b"not part of the package")
    run("normal", code=0)
    assert sentinel.read_bytes() == b"not part of the package"


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("zip", type=Path)
    parser.add_argument("fixture", type=Path)
    args = parser.parse_args()
    name = f"AssistantStartupTest-{os.getpid()}"
    desktop = ui.CreateDesktopW(name, None, None, 0, 0x01FF, None)
    if not desktop:
        raise C.WinError(C.get_last_error())
    original = ui.GetThreadDesktop(C.windll.kernel32.GetCurrentThreadId())
    try:
        if not ui.SetThreadDesktop(desktop):
            raise C.WinError(C.get_last_error())
        build = Path(__file__).resolve().parents[1] / "build"
        with tempfile.TemporaryDirectory(dir=build, prefix="test-startup-") as tmp:
            test(args, Path(tmp), desktop, name)
    finally:
        ui.SetThreadDesktop(original)
        ui.CloseDesktop(desktop)
