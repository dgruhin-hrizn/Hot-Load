import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

PROJECT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT / 'Adapters'))
from gpucoord import Client
from hotload import status
import omlx_adapter

BINARY = PROJECT / "build/Hot Load.app/Contents/MacOS/GPUCoordinator"


class Tests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.root = self.home / "Library/Application Support/GPU Coordinator"
        self.root.mkdir(parents=True)

    def state(self, **targets):
        return {"targets": targets, "timestamp":time.time(), "version":1}

    def write(self, filename, data):
        temp = self.root / "tmp"
        temp.write_text(json.dumps(data, sort_keys=True, separators=(',',':')))
        temp.replace(self.root / filename)

    def test_observed_pause_and_completed_step(self):
        with Client("demo", self.root) as c:
            self.write("state.json", self.state(demo=100))
            c.rest(0.01)
            pause = self.root / "pause-gpu-demo"
            self.assertFalse(pause.exists())
            self.write("state.json", self.state(demo=50))
            c.next_check = 0
            c.rest(0.01)
            self.assertGreater(float(pause.read_text().split()[1]), 0)
            c.report_step(4.25)
            self.assertEqual(float((self.root / "step-demo").read_text().split()[1]), 4.25)

    def test_stale_and_invalid(self):
        for state in [dict(self.state(omlx=30), timestamp=time.time()-3),
                      self.state(omlx=0), self.state(omlx=-1), {}, self.state(omlx=True)]:
            self.write("state.json", state)
            with Client("omlx", self.root) as c:
                self.assertIsNone(c.budget())
        with self.assertRaises(ValueError):
            Client("../escape",self.root)

    def test_snapshot_failure_and_recovery(self):
        path = self.root / "state.json"
        valid = json.dumps(dict(self.state(demo=30),cpuTargets={"demo":40})).encode()
        target = self.root / "other.json"
        target.write_bytes(valid)
        with Client("demo", self.root) as gpu, Client("demo", self.root, "cpu") as cpu:
            for bad in ("link", "large", "nested", "boolean"):
                if bad == "link":
                    path.symlink_to(target)
                elif bad == "large":
                    path.write_bytes(valid + b" " * (1 << 20))
                elif bad == "nested":
                    path.write_bytes(b"[" * 10000 + b"]" * 10000)
                else:
                    self.write("state.json",dict(self.state(demo=30),version=True))
                gpu.next_check = cpu.next_check = 0
                self.assertIsNone(gpu.budget())
                self.assertIsNone(cpu.budget())
                self.assertEqual(status(self.root), {"offline":True})
                path.unlink()
            os.mkfifo(path)
            subprocess.run([sys.executable,"-B","-c",
                "from pathlib import Path;import sys;from hotload import status;"
                "assert status(Path(sys.argv[1])) == {'offline':True}",self.root],
                cwd=PROJECT/"Adapters",check=True,timeout=3)
            self.write("state.json",dict(self.state(demo=30),cpuTargets={"demo":40}))
            gpu.next_check = cpu.next_check = 0
            self.assertEqual((gpu.budget(),cpu.budget()),(30,40))
        self.assertIsNone(gpu.budget())
        self.assertIsNone(cpu.budget())

    def test_pause_evidence_must_restart_after_off(self):
        row = dict(id="worker", name="Test", source="client", weight=100, cpuMax=50, gpuMax=40)

        def set_mode(mode):
            self.write("policy.json", dict(mode=mode, apps=[row]))

        def wait(mode, reported=False):
            for _ in range(100):
                try:
                    state = json.loads((self.root / "state.json").read_bytes())
                except FileNotFoundError:
                    state = {}
                if state.get("mode") == mode and "worker" in state["targets"] and "worker" in state["cpuTargets"]:
                    evidence = tuple(state.get(key, {}).get("worker") for key in ("gpuPauseMS", "cpuPauseMS"))
                    if not reported:
                        self.assertEqual(evidence, (None, None))
                        return
                    if all(evidence):
                        return
                time.sleep(.03)
            self.fail(f"Missing {mode} state with reported={reported}")

        set_mode("Auto")
        with Client("worker", self.root) as gpu, Client("worker", self.root, role="cpu") as cpu:
            with subprocess.Popen([BINARY, "--serve", "--test-directory", self.root]) as proc:
                try:
                    wait("Auto")
                    gpu.rest(.01)
                    cpu.rest(.01)
                    wait("Auto", reported=True)
                    set_mode("Off")
                    wait("Off")
                    set_mode("Auto")
                    wait("Auto")
                    # Let the clients' half-second telemetry cooldown expire.
                    time.sleep(.55)
                    gpu.rest(.01)
                    cpu.rest(.01)
                    wait("Auto", reported=True)
                finally:
                    proc.terminate()

    def test_separate_resources(self):
        proc = subprocess.Popen([BINARY, "--serve", "--test-directory", self.root])
        def wait_for(cpu, gpu):
            for _ in range(80):
                if (self.root / "state.json").exists():
                    state = json.loads((self.root / "state.json").read_text())
                    if state["cpuTargets"] == cpu and state["targets"] == gpu:
                        return
                time.sleep(.04)
            self.fail(f"expected CPU {cpu}, GPU {gpu}")
        try:
            wait_for({}, {})
            policy = json.loads((self.root / "policy.json").read_text())
            a,b = policy["apps"]
            a.update(cpuWeight=70, weight=25, cpuMax=60)
            b.update(cpuWeight=30, weight=75, gpuMax=65, protect=True)
            self.write("policy.json", policy)
            with Client("comfyui", self.root, role="cpu") as cpu, Client("omlx", self.root) as gpu:
                wait_for({"comfyui":60}, {"omlx":65})
                self.assertEqual(cpu.budget(), 60)
                self.assertEqual(gpu.budget(), 65)
                with Client("omlx", self.root, role="cpu"), Client("comfyui", self.root):
                    wait_for({"comfyui":60,"omlx":40}, {"comfyui":35,"omlx":65})
                    policy["mode"] = "Off"
                    self.write("policy.json",policy)
                    full = {"comfyui":100,"omlx":100}
                    wait_for(full, full)
                wait_for({"comfyui":100}, {"omlx":100})
        finally:
            proc.terminate()
            proc.wait(timeout=5)

    @unittest.skipUnless(sys.platform == "darwin" and os.geteuid() != 0, "macOS user required")
    def test_cpu_launcher_rescue(self):
        import signal
        import gpucoord
        gpucoord._load_proc()
        marker = self.home / "pid"
        done = self.home / "done"
        cmd = ("import os,time,sys,pathlib; pathlib.Path(sys.argv[1]).write_text(str(os.getpid()));"
               "end=time.monotonic()+4\nwhile time.monotonic()<end and not os.path.exists(sys.argv[2]): pass")
        proc = subprocess.Popen([sys.executable, "-B", PROJECT/"Adapters/gpucoord.py", "--cpu", "batch",
                                 "--", sys.executable, "-c", cmd, marker, done],
                                env=dict(os.environ, HOME=str(self.home)))
        pid = None
        try:
            for _ in range(200):
                self.write("state.json",dict(self.state(),cpuTargets={"batch":10}))
                if marker.exists() and marker.stat().st_size:
                    pid = int(marker.read_text())
                    info = gpucoord._process_info(pid,3,136)
                    if info and int.from_bytes(info[4:8],"little") == 4:
                        break
                time.sleep(.01)
            else:
                self.fail("worker never paused")
            proc.kill()
            proc.wait(timeout=3)
            before = gpucoord._cpu_time(pid)
            time.sleep(.25)
            self.assertGreater(gpucoord._cpu_time(pid),before)
        finally:
            done.touch()
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=3)
            if pid and gpucoord._cpu_time(pid) is not None:
                os.kill(pid,signal.SIGCONT)

    def test_native_bursts(self):
        self.write("state.json",self.state(omlx=50))
        class Engine:
            active = True
            def __init__(self):
                self.scheduler = SimpleNamespace(has_requests=lambda: self.active)
            def _step_burst(self):
                time.sleep(0.01)
                return [SimpleNamespace(has_work=True)]
            async def _engine_loop(self):
                pass
        with patch.object(omlx_adapter, "Client", lambda name: Client(name,self.root)):
            calls = []
            omlx_adapter.install(Engine,lambda:calls.append(True))
            omlx_adapter.install(Engine,lambda:calls.append(True))
            worker = Engine()
            start = time.monotonic()
            self.assertTrue(worker._step_burst()[0].has_work)
            self.assertGreaterEqual(time.monotonic() - start,0.019)
            worker.active = False
            worker._step_burst()
            self.assertIsNone(worker._gpu_coord_client.handle)
            self.assertEqual(calls,[True])

    def test_splash(self):
        self.write("state.json",self.state(omlx=25))
        subprocess.run([PROJECT/'build/test-gate',"cancel"],check=True,
                       env=dict(os.environ,HOME=str(self.home),GPU_COORDINATOR_SPLASH="1"))
        self.assertFalse((self.root/"pause-gpu-omlx").exists())
        subprocess.run([PROJECT / 'build/test-gate'], check=True,
                       env=dict(os.environ, HOME=str(self.home), GPU_COORDINATOR_SPLASH="1"))
        pause = self.root / "pause-gpu-omlx"
        self.assertEqual(float(pause.read_text().split()[1]),30)
        self.assertEqual(pause.stat().st_mode & 0o077,0)

    def test_splash_invalid_heartbeat(self):
        # A freshly copied file can carry an old heartbeat.
        for stamp in (time.time()-10,time.time()+30,None,"invalid",True,float("nan")):
            self.write("state.json",dict(self.state(omlx=25),timestamp=stamp))
            subprocess.run([PROJECT/'build/test-gate',"unrestricted"],check=True,
                           env=dict(os.environ,HOME=str(self.home),GPU_COORDINATOR_SPLASH="1"))
            self.assertFalse((self.root/"pause-gpu-omlx").exists())

    def test_live_coordinator(self):
        proc = subprocess.Popen([BINARY, "--serve", "--test-directory", self.root])
        def check(**expected):
            for _ in range(60):
                if (self.root / "state.json").exists():
                    state = json.loads((self.root / "state.json").read_text())
                    if state["targets"] == expected:
                        return
                time.sleep(.05)
            self.fail(f"expected {expected}, got {state}")
        try:
            with Client("comfyui",self.root) as c:
                check(comfyui=100)
                with Client("omlx",self.root):
                    check(comfyui=50,omlx=50)
                    policy = json.loads((self.root / "policy.json").read_text())
                    policy["apps"][0]["weight"] = 75
                    policy["apps"][1]["weight"] = 25
                    self.write("policy.json",policy)
                    check(comfyui=75,omlx=25)
                    self.assertEqual(c.budget(),75)
                    subprocess.run([PROJECT/'build/test-gate'],check=True,
                        env=dict(os.environ,HOME=str(self.home),GPU_COORDINATOR_SPLASH="1"))
                    for _ in range(40):
                        snap = json.loads((self.root/"state.json").read_bytes())
                        if snap.get("gpuPauseMS",{}).get("omlx") == 30:
                            break
                        time.sleep(.025)
                    else:
                        self.fail("Splash pause did not reach the coordinator")
                    with Client("omlx",self.root,role="request"):
                        check(comfyui=75,omlx=25)
                check(comfyui=100)
                policy["mode"] = "Fixed"  # Old mode migrates to Auto.
                policy["apps"][0]["gpuMax"] = 75
                self.write("policy.json",policy)
                check(comfyui=75)
                policy["mode"] = "Off"
                self.write("policy.json",policy)
                check(comfyui=100)
            check()
        finally:
            proc.terminate()
            proc.wait(timeout=5)
