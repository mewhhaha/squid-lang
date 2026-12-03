"""A fail-fast filesystem lease shared with the existing tooling."""

from contextlib import contextmanager
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path


class CompilerBusyError(RuntimeError):
    pass


def _owner_exited(pid):
    if os.name == "nt":
        # os.kill(pid, 0) may terminate a process on Windows.
        import ctypes
        from ctypes import wintypes

        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.OpenProcess.argtypes = (wintypes.DWORD, wintypes.BOOL, wintypes.DWORD)
        kernel.OpenProcess.restype = wintypes.HANDLE
        kernel.WaitForSingleObject.argtypes = (wintypes.HANDLE, wintypes.DWORD)
        kernel.WaitForSingleObject.restype = wintypes.DWORD
        kernel.CloseHandle.argtypes = (wintypes.HANDLE,)
        if pid > 0xffffffff:
            return False
        handle = kernel.OpenProcess(0x00100000, False, pid)  # SYNCHRONIZE
        if not handle:
            return ctypes.get_last_error() == 87  # ERROR_INVALID_PARAMETER
        try:
            return kernel.WaitForSingleObject(handle, 0) == 0  # WAIT_OBJECT_0
        finally:
            kernel.CloseHandle(handle)
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    except (PermissionError, OverflowError):
        pass
    return False


@contextmanager
def compiler_lease(root):
    parent = Path(root) / "build"
    parent.mkdir(parents=True, exist_ok=True)
    directory = parent / "compiler-check.lock"
    owner_path = directory / "owner.json"
    for attempt in range(2):
        try:
            directory.mkdir()
            break
        except FileExistsError:
            pid = None
            try:
                owner_bytes = owner_path.read_bytes()
                owner = json.loads(owner_bytes)
                if isinstance(owner, dict) and type(owner.get("pid")) is int and owner["pid"] > 0:
                    pid = owner["pid"]
            except (OSError, ValueError):
                pass
            if pid is not None and attempt == 0 and _owner_exited(pid):
                # An existing nonempty tombstone blocks delayed contenders.
                digest = hashlib.sha256(owner_bytes).hexdigest()
                try:
                    directory.rename(parent / f"compiler-check.stale-{digest}")
                except OSError:
                    pass
                else:
                    continue
            owner_label = f" (PID {pid})" if pid is not None else ""
            raise CompilerBusyError(
                f"Compiler artifacts are busy{owner_label}; no build was queued. "
                "Retry after the active check finishes."
            ) from None
    try:
        owner_path.write_text(json.dumps({
            "pid": os.getpid(),
            "started": datetime.now(timezone.utc).isoformat(),
        }), encoding="utf-8")
        yield
    finally:
        owner_path.unlink(missing_ok=True)
        directory.rmdir()
