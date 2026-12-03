"""Run compiler gate phases with persistent logs and bounded cancellation."""

from concurrent.futures import ThreadPoolExecutor, as_completed
from contextlib import contextmanager
from dataclasses import dataclass
import os
from pathlib import Path
import signal
import subprocess
import sys
import threading
import time


@dataclass
class Phase:
    name: str
    command: list[str]
    wall_seconds: float
    code: int
    stdout: str
    stderr: str
    stopped: str | None = None


class Cancellation:
    def __init__(self, *, deadline=None, parent=None):
        self.deadline = deadline
        self.parent = parent
        self.event = threading.Event()

    def cancel(self):
        self.event.set()

    def reason(self):
        if self.parent and (reason := self.parent.reason()):
            return reason
        if self.deadline is not None and time.monotonic() >= self.deadline:
            return "budget"
        if self.event.is_set():
            return "cancelled"
        return None


@contextmanager
def cancel_on_signal(cancellation):
    signals = (signal.SIGINT, signal.SIGTERM)
    previous = {sig: signal.getsignal(sig) for sig in signals}
    try:
        for sig in signals:
            signal.signal(sig, lambda *_: cancellation.cancel())
        yield
    finally:
        for sig, handler in previous.items():
            signal.signal(sig, handler)


def stop_process(child, *, force=False, interrupt_first=False):
    if os.name == "nt":
        subprocess.run(["taskkill", "/pid", str(child.pid), "/t", "/f"],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        if child.poll() is None:
            child.kill()
    else:
        def send(sig):
            try:
                os.killpg(child.pid, sig)
            except ProcessLookupError:
                pass

        if not force:
            send(signal.SIGINT if interrupt_first else signal.SIGTERM)
            time.sleep(1 if interrupt_first else 0.25)
        send(signal.SIGKILL)
    child.wait()


def run_phase(name, command, directory, cwd=None, env=None, *, seconds=None,
              heartbeat=15, cancellation=None, force_cancel=False, interrupt_first=False):
    directory = Path(directory).resolve()
    directory.mkdir(parents=True, exist_ok=True)
    stdout = directory / f"{name}.stdout.log"
    stderr = directory / f"{name}.stderr.log"
    started = time.monotonic()
    next_heartbeat = started + heartbeat
    stopped = None
    code = 127
    print(f"{name}: starting", flush=True)
    with stdout.open("wb") as out, stderr.open("wb") as err:
        try:
            child = subprocess.Popen(
                command, cwd=cwd, env={**os.environ, **(env or {})},
                stdin=subprocess.DEVNULL, stdout=out, stderr=err,
                start_new_session=os.name != "nt",
            )
        except OSError as error:
            err.write(f"{error}\n".encode())
        else:
            try:
                while True:
                    now = time.monotonic()
                    stopped = cancellation.reason() if cancellation else None
                    if not stopped and seconds is not None and now - started >= seconds:
                        stopped = "budget"
                    if stopped:
                        print(f"{name}: {stopped}; stopping process group",
                              file=sys.stderr, flush=True)
                        stop_process(child, force=force_cancel, interrupt_first=interrupt_first)
                        code = 124 if stopped == "budget" else 130
                        break
                    timeout = min(0.05, next_heartbeat - now)
                    if seconds is not None:
                        timeout = min(timeout, started + seconds - now)
                    try:
                        status = child.wait(timeout=max(0, timeout))
                    except subprocess.TimeoutExpired:
                        if now >= next_heartbeat:
                            print(f"{name}: {now - started:.0f}s elapsed; logs: {directory}",
                                  flush=True)
                            next_heartbeat = now + heartbeat
                    else:
                        code = status if status >= 0 else 128 - status
                        break
            except BaseException:
                stop_process(child, interrupt_first=interrupt_first)
                raise
    duration = time.monotonic() - started
    print(f"{name}: {duration:.2f}s, exit {code}", flush=True)
    return Phase(name, command, duration, code, str(stdout), str(stderr), stopped)


def together(jobs, cancellation, workers):
    """Cancel siblings on failure and wait for their cleanup before returning."""
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futures = [pool.submit(job) for job in jobs]
        try:
            for future in as_completed(futures):
                future.result()
        except BaseException:
            cancellation.cancel()
            for future in futures:
                future.cancel()
            raise


def show_log_tails(phase):
    from collections import deque

    for log in (phase.stdout, phase.stderr):
        with open(log, encoding="utf-8", errors="replace") as stream:
            tail = "".join(deque(stream, maxlen=60)).rstrip()
        if tail:
            print(f"--- last lines of {log}\n{tail}", file=sys.stderr)
