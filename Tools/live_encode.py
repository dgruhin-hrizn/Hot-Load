"""Exercise the CPU launcher with identical, deterministic FFmpeg jobs in a private lab."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

project = Path(__file__).resolve().parents[1]
app = Path(sys.argv[1]) if len(sys.argv)>1 else project/'build/Hot Load.app'
binary = app/'Contents/MacOS/GPUCoordinator'
adapter = app/'Contents/Resources/Adapters/gpucoord.py'

with tempfile.TemporaryDirectory() as tmp:
    env = dict(os.environ,HOME=tmp)
    root = Path(tmp)/'Library/Application Support/GPU Coordinator'
    root.mkdir(parents=True)
    def policy(limit):
        row = dict(id="encode",weight=100,source="client",name="Encode",cpuMax=limit)
        f = root/'tmp'
        f.write_text(json.dumps(dict(mode="Auto",apps=[row])))
        f.replace(root/'policy.json')
    policy(100)
    coordinator = subprocess.Popen([binary,"--serve","--test-directory",root],env=env)
    checks = []
    try:
        for limit in [100,50,100]:
            policy(limit)
            time.sleep(.4)
            target = root/f"clip{len(checks)}.mp4"
            start = time.monotonic()
            cmd = [sys.executable,"-B",adapter,"--cpu","encode","--","ffmpeg","-loglevel","error",
                   "-f","lavfi","-i","testsrc2=size=1280x720:rate=30","-frames:v","180",
                   "-c:v","libx264","-preset","fast","-threads","3",target]
            seen = False
            with subprocess.Popen(cmd,env=env) as child:
                while child.poll() is None:
                    if time.monotonic()-start > 60:
                        child.terminate()
                        raise TimeoutError()
                    state = json.loads((root/'state.json').read_text())
                    if state["cpuTargets"].get("encode")==limit and (limit==100 or state.get("cpuPauseMS",{}).get("encode",0)>0):
                        seen = True
                    time.sleep(.05)
                assert child.returncode==0 and seen
            checks.append(hashlib.sha256(target.read_bytes()).hexdigest())
            print(limit,round(time.monotonic()-start,2),checks[-1][:12],flush=True)
            time.sleep(.5)
            assert not json.loads((root/'state.json').read_text())["cpuTargets"]
        assert len(set(checks))==1
    finally:
        coordinator.terminate()
        coordinator.wait(5)
