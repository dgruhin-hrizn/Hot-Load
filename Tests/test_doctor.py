import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

project = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(project/"Tools"))
sys.path.insert(0, str(project/"Adapters"))
import doctor
from gpucoord import Client


class DoctorTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.file = self.root/"state.json"
        self.state = dict(version=1, timestamp=time.time(), mode="Auto", clients=["private-id"],
                          targets={"private-id":40, "chat":60}, cpuTargets={"private-id":50})

    def capture(self):
        self.file.write_text(json.dumps(self.state))
        return doctor.sample(self.root, 0)

    def test_privacy_and_evidence(self):
        self.state.update(status={"private-id":"</p><img src='secret'>"}, rates={"private-id":123456},
                          cooling={"reduced":["private-id"]}, memoryLimited=["private-id"],
                          gpuPauseMS={"private-id":2.75,"chat":10}, cpuPauseMS={"private-id":True})
        frames, rows = self.capture()
        report = doctor.render(frames, rows)
        for value in ("private-id", "secret", "chat", "123456", str(self.root)):
            self.assertNotIn(value, report)
        self.assertEqual(rows[(1, "CPU")][1], "pending")
        self.assertEqual(rows[(1, "GPU")][1], "seen")
        self.assertEqual(rows[(2, "GPU")][1], "observe")
        for value in ("2.75 ms", "thermal pacing", "memory pressure"):
            self.assertIn(value, report)
        self.assertIn("Signal lost", doctor.render(frames+[None], rows))
        self.assertIn("No current target", doctor.render(frames+[{}], rows))

    def test_unavailable(self):
        for bad in [dict(timestamp=time.time()-4), dict(timestamp=time.time()+20),
                    dict(targets={"job":True}), dict(version=True), dict(cpuTargets={"job":101})]:
            with self.subTest(bad=bad):
                original = self.state
                self.state = dict(original, **bad)
                self.assertEqual(self.capture(), ([None], {}))
                self.state = original
        self.file.unlink()
        self.file.symlink_to("/dev/null")
        self.assertIsNone(doctor.read(self.root))
        self.assertIn("No fresh heartbeat", doctor.render([None], {}))

    def test_save(self):
        file = self.root/"report"
        doctor.save(file, "first")
        self.assertEqual(file.stat().st_mode & 0o077, 0)
        with self.assertRaises(FileExistsError):
            doctor.save(file, "second")
        self.assertEqual(file.read_text(), "first")

    def test_live(self):
        apps = [dict(id=k, source="client", name=k, adapter="client", weight=50, cpuWeight=50)
                for k in ["render","chat"]]
        (self.root/"policy.json").write_text(json.dumps(dict(mode="Auto",apps=apps)))
        binary = project/"build/Hot Load.app/Contents/MacOS/GPUCoordinator"
        with subprocess.Popen([binary,"--serve","--test-directory",self.root]) as proc:
            try:
                with Client("render", self.root) as worker, Client("chat", self.root, role="request"):
                    deadline = time.monotonic()+5
                    while worker.budget()!=50:
                        if time.monotonic()>deadline:
                            self.fail("Target unavailable")
                        time.sleep(.04)
                    worker.rest(.03)
                    frames, rows = doctor.sample(self.root, .6)
                    self.assertEqual({r[1] for r in rows.values()}, {"observe","seen"})
                time.sleep(.4)
                self.assertEqual(doctor.sample(self.root,0), ([{}],{}))
            finally:
                proc.terminate()
