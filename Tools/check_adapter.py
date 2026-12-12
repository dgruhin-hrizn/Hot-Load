"""Exercise a trusted test worker against an isolated v1 budget. See Docs/Developers.md."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time


def locked(path):
    if not path.exists():
        return False
    with path.open("rb") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
    return False


def check(command, cpu=False):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        lease = root/("cpu-probe.lock" if cpu else "client-probe.lock")
        key = "cpuTargets" if cpu else "targets"
        env = dict(os.environ, GPU_COORDINATOR_ROOT=tmp, GPU_COORDINATOR_ID="probe",
                   HOT_LOAD_TEST_RESOURCE="cpu" if cpu else "gpu")
        with subprocess.Popen(command, env=env) as proc:
            try:
                for target, age, expected in [(None,0,100),(40,0,40),(40,5,100),(100,0,100)]:
                    if target:
                        state = {"version":1,"timestamp":time.time()-age,"targets":{},"cpuTargets":{}}
                        state[key]["probe"] = target
                        (root/"new").write_text(json.dumps(state))
                        (root/"new").replace(root/"state.json")
                    deadline = time.monotonic()+1.8
                    while time.monotonic() < deadline:
                        if proc.poll() is not None:
                            raise RuntimeError("worker exited early")
                        if locked(lease) and (root/"observed").exists() and (root/"observed").read_text().strip() == str(expected):
                            break
                        time.sleep(.02)
                    else:
                        raise RuntimeError(f"worker did not report {expected}% with a live lease")
                    if target == 40 and age == 0:
                        time.sleep(.2)
                        report = root/("pause-cpu-probe" if cpu else "pause-gpu-probe")
                        stamp, pause = map(float, report.read_text().split())
                        if not (0 <= time.time()-stamp < 1 and 0 < pause < 1000):
                            raise RuntimeError("no fresh measured wait")
                (root/"stop").touch()
                if proc.wait(timeout=3) or locked(lease):
                    raise RuntimeError("worker did not release")
            finally:
                if proc.poll() is None:
                    proc.terminate()
                    try:
                        proc.wait(3)
                    except subprocess.TimeoutExpired:
                        proc.kill()
    print("PASS lease, unrestricted startup, pause telemetry, stale release, recovery and stop")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cpu", action="store_true")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if len(args.command)<2 or args.command[0] != "--":
        parser.error("use -- followed by a trusted test worker command")
    check(args.command[1:], args.cpu)
