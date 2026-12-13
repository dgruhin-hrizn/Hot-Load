"""Optional real CPU overlap test using only generated video and a private coordinator."""
import contextlib
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

PROJECT = Path(__file__).resolve().parents[1]
APP = PROJECT / "build/Hot Load.app/Contents"
FFMPEG = shutil.which("ffmpeg")


@unittest.skipUnless(sys.platform == "darwin" and os.geteuid() != 0 and FFMPEG,
                     "requires macOS user and FFmpeg")
class EncodeSharing(unittest.TestCase):
    def test_concurrent_encodes_recover_independently_of_gpu(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.ExitStack() as stack:
            root = Path(tmp) / "Library/Application Support/GPU Coordinator"
            root.mkdir(parents=True)
            env = dict(os.environ, HOME=tmp)
            env.pop("FFREPORT", None)
            encoders = subprocess.check_output([FFMPEG, "-hide_banner", "-encoders"],
                                               env=env, cwd=tmp, timeout=10)
            if b" libx264 " not in encoders:
                self.skipTest("FFmpeg lacks libx264")
            apps = [dict(id=name, name=name, source="client", cpuWeight=weight, weight=100-weight)
                    for name, weight in [("background", 25), ("foreground", 75)]]
            (root / "policy.json").write_text(json.dumps(dict(mode="Auto", apps=apps)))

            def stop(proc):
                if proc.poll() is None:
                    proc.terminate()
                    proc.wait(timeout=10)

            def launch(*args):
                proc = subprocess.Popen(args, env=env, cwd=tmp, stdin=subprocess.DEVNULL)
                stack.callback(stop, proc)
                return proc

            server = launch(APP / "MacOS/GPUCoordinator", "--serve", "--test-directory", root)
            adapter = APP / "Resources/Adapters/gpucoord.py"

            def encode(name):
                return launch(sys.executable, "-I", "-B", "-S", adapter, "--cpu", name, "--",
                              FFMPEG, "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i",
                              "testsrc2=size=1280x720:rate=30", "-frames:v", "480",
                              "-c:v", "libx264", "-preset", "fast", "-threads", "2", name+".mp4")

            def wait(cpu, gpu, *, paused=False):
                deadline = time.monotonic() + 10
                last = None
                while time.monotonic() < deadline:
                    self.assertIsNone(server.poll())
                    try:
                        state = json.loads((root / "state.json").read_bytes())
                    except FileNotFoundError:
                        time.sleep(.02)
                        continue
                    waits = state.get("cpuPauseMS", {})
                    last = state["cpuTargets"], state["targets"], waits
                    if (last[:2] == (cpu, gpu) and not state.get("gpuPauseMS")
                            and 0 <= time.time()-state["timestamp"] <= 2
                            and (all(waits.get(k, 0) > 0 for k in cpu) if paused else not waits)):
                        return
                    time.sleep(.02)
                self.fail(f"expected CPU {cpu}, GPU {gpu}, pauses {paused}, saw {last}")

            # Opposite GPU priorities use synthetic leases. Neither encoder submits GPU work.
            import fcntl
            gpu_locks = []
            for app in apps:
                handle = stack.enter_context((root / ("client-" + app["id"] + ".lock")).open("w"))
                fcntl.flock(handle, fcntl.LOCK_SH | fcntl.LOCK_NB)
                gpu_locks.append(handle)
            gpu = {"background":75, "foreground":25}
            wait({}, gpu)
            background = encode("background")
            wait({"background":100}, gpu)
            foreground = encode("foreground")
            wait({"background":25, "foreground":75}, gpu, paused=True)
            self.assertEqual(foreground.wait(timeout=60), 0)
            wait({"background":100}, gpu)
            self.assertEqual(background.wait(timeout=60), 0)
            wait({}, gpu)
            for handle in gpu_locks:
                handle.close()
            wait({}, {})
            clips = [Path(tmp) / (app["id"]+".mp4") for app in apps]
            self.assertGreater(clips[0].stat().st_size, 0)
            self.assertEqual(len({hashlib.sha256(p.read_bytes()).digest() for p in clips}), 1)
