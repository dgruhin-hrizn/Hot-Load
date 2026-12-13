"""GPU Coordinator client. Standard library only. One lease per busy workload."""
import contextlib
import fcntl
import hashlib
import json
import math
import tempfile
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import time

ROOT = Path.home() / "Library/Application Support/GPU Coordinator"


def read_snapshot(root):
    """Return a fresh v1 snapshot or None. Never wait for a FIFO writer."""
    try:
        fd = os.open(root / "state.json", os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        try:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= 1 << 20:
                return None
            data = os.read(fd, info.st_size + 1)
            if len(data) != info.st_size:
                return None
        finally:
            os.close(fd)
        state = json.loads(data)
        if (type(state["version"]) is int and state["version"] == 1
                and type(state["timestamp"]) in (int, float)
                and 0 <= time.time() - state["timestamp"] <= 2):
            return state
    except (OSError, ValueError, TypeError, KeyError, OverflowError, RecursionError):
        pass
    return None


class Client:
    def __init__(self, app_id, root=ROOT, role="client"):
        if not re.fullmatch(r"[a-z][a-z0-9-]{0,47}", app_id) or role not in {"request", "client", "ready", "cpu"}:
            raise ValueError("Invalid workload identifier or role")
        self.app_id, self.root, self.role = app_id, Path(root), role
        self.handle = None
        self.next_pause_report = 0.0
        self.next_check = 0.0
        self.cached = None

    def __enter__(self):
        if self.handle is None:
            try:
                self.root.mkdir(mode=0o700, parents=True, exist_ok=True)
                path = self.root / f"{self.role}-{self.app_id}.lock"
                fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
                self.handle = os.fdopen(fd, "r+b")
                fcntl.flock(self.handle, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except OSError:
                self.close()
        return self

    def close(self):
        if self.handle is not None:
            self.handle.close()
            self.handle = None
        self.cached = None
        self.next_pause_report = 0.0
        self.next_check = 0.0

    def __exit__(self, *args):
        self.close()

    def report(self, tokens_per_second, *, context=None):
        """Publish a current aggregate rate. Prefer samples ~0.5 s apart."""
        if self.role == "cpu" or self.handle is None or not math.isfinite(tokens_per_second) or not 0 < tokens_per_second <= 1e6:
            return
        # Identify comparable samples without putting model names on disk.
        if context and self.role == "client":
            key = hashlib.sha256(context.encode("utf-8")).hexdigest()[:32]
            self._sample("rate", tokens_per_second, suffix=" " + key)
        else:
            self._sample("rate", tokens_per_second)

    def report_step(self, seconds):
        """Report elapsed wall time for a completed render step, including pacing."""
        if self.handle and self.role == "client" and 0 < seconds <= 1e6:
            self._sample("step", seconds)

    def _pause(self, seconds):
        now = time.monotonic()
        if self.handle and seconds > 0 and now >= self.next_pause_report:
            self.next_pause_report = now + 0.5
            self._sample("pause-cpu" if self.role == "cpu" else "pause-gpu", seconds * 1000)

    def _sample(self, prefix, value, suffix=""):
        temp = None
        try:
            with tempfile.NamedTemporaryFile(dir=self.root, mode="w", delete=False) as f:
                temp = Path(f.name)
                f.write(f"{time.time():.6f} {value:.6f}{suffix}\n")
            temp.replace(self.root / f"{prefix}-{self.app_id}")
        except OSError:
            if temp:
                with contextlib.suppress(OSError):
                    temp.unlink()

    def budget(self):
        """Return None if no live coordinator, or 100 if this client is unrestricted."""
        if self.handle is None:
            return None
        now = time.monotonic()
        if now >= self.next_check:
            self.next_check = now + 0.05
            self.cached = None
            state = read_snapshot(self.root)
            targets = state.get("cpuTargets" if self.role == "cpu" else "targets") if state else None
            if isinstance(targets, dict):
                value = targets.get(self.app_id, 100)
                if type(value) is int and 1 <= value <= 100:
                    self.cached = value
        return self.cached

    def rest(self, seconds, cancel=lambda: False):
        start = time.monotonic()
        while not cancel():
            share = self.budget() or 100
            left = seconds * (100 - share) / share - (time.monotonic() - start)
            if left <= 0:
                break
            before = time.monotonic()
            time.sleep(min(0.025, left))
            self._pause(time.monotonic() - before)

    @contextlib.contextmanager
    def batch(self, synchronize=None, cancel=lambda: False):
        """Enclose bounded work. Async backends need a GPU completion barrier."""
        start = time.monotonic()
        yield
        if (self.budget() or 100) < 100:
            if synchronize:
                synchronize()
            self.rest(time.monotonic() - start, cancel)



def _process_info(pid, flavor, length):
    import ctypes
    buf = ctypes.create_string_buffer(length)
    if _pidinfo(pid, flavor, 0, buf, length) != length:
        return None
    return buf.raw


def _identity(pid):
    # Darwin PROC_PIDTBSDINFO. Check start time before recovering an orphan.
    data = _process_info(pid, 3, 136)
    return data[120:] if data else None


def _cpu_time(pid):
    import struct
    data = _process_info(pid, 4, 96)  # PROC_PIDTASKINFO, user + system Mach ticks
    return sum(struct.unpack_from("=QQ", data, 16)) if data else None


def _load_proc():
    import ctypes
    global _pidinfo
    lib = ctypes.CDLL("/usr/lib/libproc.dylib")
    _pidinfo = lib.proc_pidinfo
    _pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64, ctypes.c_void_p, ctypes.c_int]


def _rescue(pid, identity):
    """Separate session. An unexpected pipe close during a pause must release the child."""
    import signal
    _load_proc()
    import struct
    import select
    info = _process_info(pid, 3, 136)
    if not info or info[120:] != identity or struct.unpack_from("=I", info, 16)[0] != os.getppid():
        return
    print("ready", flush=True)
    armed = False
    while True:
        # If the launcher itself stalls, release the child and retire the guard.
        msg = os.read(0, 256) if not armed or select.select([0], [], [], 0.5)[0] else b""
        if not msg:
            if armed and _identity(pid) == identity:
                with contextlib.suppress(ProcessLookupError):
                    os.kill(pid, signal.SIGCONT)
            return
        armed = msg[-1:] == b"S"


def launch_cpu(app_id, command):
    """Only pace our direct child. Never attach to an existing PID or process group."""
    import signal
    if sys.platform != "darwin" or os.geteuid() == 0:
        raise SystemExit("CPU launch requires a regular macOS user")
    _load_proc()
    client = Client(app_id, role="cpu")
    guard = None
    paused = False
    child = subprocess.Popen(command)

    def forward(sig, frame):
        if child.poll() is None:
            child.send_signal(sig)

    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, forward)
    try:
        identity = _identity(child.pid)
        if identity is None:
            return child.wait()
        guard = subprocess.Popen([sys.executable, "-I", "-B", "-c",
            "import runpy,sys; runpy.run_path(sys.argv[1])['_rescue'](int(sys.argv[2]),bytes.fromhex(sys.argv[3]))",
            str(Path(__file__).resolve()), str(child.pid), identity.hex()],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, start_new_session=True, bufsize=0)
        if guard.stdout.readline() != b"ready\n":
            return child.wait()
        previous = _cpu_time(child.pid)
        busy_until = 0.0
        debt = 0.0
        while child.poll() is None:
            now = time.monotonic()
            current = _cpu_time(child.pid)
            if current is not None and previous is not None and current > previous:
                busy_until = now + 0.35
            previous = current
            if now < busy_until:
                if client.handle is None:
                    client.__enter__()
            else:
                client.close()
            share = (client.budget() or 100) if client.handle else 100
            if share == 100:
                debt = 0.0
                time.sleep(0.05)
                continue
            # Compensate for timer overshoot, especially at very low shares.
            window = 0.04
            run = min(window, max(0.0, window * share / 100 - debt))
            time.sleep(run)
            if child.poll() is not None or guard.poll() is not None:
                break
            info = _process_info(child.pid, 3, 136)
            # SSTOP may come from a debugger or job control. Leave it alone.
            if not info or info[120:] != identity or int.from_bytes(info[4:8], "little") == 4:
                client.close()
                time.sleep(0.05)
                continue
            guard.stdin.write(b"S")
            paused = True
            child.send_signal(signal.SIGSTOP)
            elapsed = time.monotonic() - now
            pause_start = time.monotonic()
            time.sleep(max(0, window - elapsed))
            child.send_signal(signal.SIGCONT)
            paused = False
            guard.stdin.write(b"R")
            client._pause(time.monotonic() - pause_start)
            debt = min(window, max(-window, debt + elapsed - (time.monotonic()-now)*share/100))
    except (BrokenPipeError, ProcessLookupError):
        pass
    finally:
        if paused:
            child.send_signal(signal.SIGCONT)
        client.close()
        if guard:
            guard.stdin.close()
            guard.stdout.close()
            guard.wait()
    return child.wait()


def main(args):
    if len(args) >= 4 and args[0] == "--cpu" and args[2] == "--":
        code = launch_cpu(args[1], args[3:])
        return code if code >= 0 else 128 - code
    if len(args) < 3 or args[1] != "--":
        print("Usage: python3 gpucoord.py [--cpu] APP-ID -- COMMAND [ARG ...]", file=sys.stderr)
        return 2
    with Client(args[0], role="request") as client:
        if client.handle is None:
            print("Could not register demand", file=sys.stderr)
            return 1
        result = subprocess.run(args[2:], check=False)
        return result.returncode if result.returncode >= 0 else 128 - result.returncode


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
