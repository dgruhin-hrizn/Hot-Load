"""Exercise a built app in private state through repeatable CPU/GPU handoffs."""
import argparse
import json
from pathlib import Path
import random
import subprocess
import sys
import tempfile
import time

project = Path(__file__).resolve().parents[1]


def exercise(app, cycles, root):
    sys.path.insert(0, str(app/"Contents/Resources/Adapters"))
    from gpucoord import Client

    rng = random.Random(842)
    ids = [f"worker-{n}" for n in range(12)]
    workers = [Client(name, root) for name in ids]
    cpu = [Client(name, root, role="cpu") for name in ids]
    latencies = []

    def save(mode):
        rows = [dict(name=name,id=name,source="client",adapter="client",
                     weight=9 if n<4 else 8,cpuWeight=9 if n>=8 else 8,
                     kind="Interactive" if n%4==0 else "Background",
                     gpuMax=25 if n==0 else 100,cpuMax=35 if n==1 else 100)
                for n,name in enumerate(ids)]
        tmp = root/"tmp"
        tmp.write_text(json.dumps(dict(mode=mode,apps=rows,autopilot=True)))
        tmp.replace(root/"policy.json")

    def await_policy(gpu_set,cpu_set,mode):
        started = time.monotonic()
        while time.monotonic()-started < 3:
            time.sleep(.015)
            if process.poll() is not None:
                raise RuntimeError("Coordinator exited")
            try:
                state = json.loads((root/"state.json").read_bytes())
            except FileNotFoundError:
                continue
            if not 0 <= time.time()-state["timestamp"] < 2:
                raise AssertionError("Expired heartbeat")
            if state["mode"] != mode or set(state["targets"]) != gpu_set or set(state["cpuTargets"]) != cpu_set:
                continue
            for key in ("targets","cpuTargets","allocations"):
                values = state[key].values()
                assert all(type(v) is int and 1 <= v <= 100 for v in values)
                if mode == "Off":
                    assert all(v == 100 for v in values)
                elif key != "targets":
                    assert sum(values) <= 100
            if mode != "Off":
                assert state["targets"].get(ids[0],0) <= 25
                assert state["cpuTargets"].get(ids[1],0) <= 35
            return time.monotonic()-started
        raise TimeoutError("Workload activity did not converge")

    save("Auto")
    process = subprocess.Popen([app/"Contents/MacOS/GPUCoordinator","--serve","--test-directory",root])
    try:
        await_policy(set(),set(),"Auto")
        for i in range(cycles):
            mode = ("Auto","Off","Adaptive","Auto")[i%4]
            save(mode)
            active=[]
            for group in (workers,cpu):
                selected=set(ids) if i%10==0 else set(rng.sample(ids,rng.randint(0,len(ids))))
                active.append(selected)
                for c in group:
                    if c.app_id in selected:
                        c.__enter__()
                    else:
                        c.close()
            latencies.append(await_policy(*active,mode))
        for c in workers + cpu:
            c.close()
        await_policy(set(),set(),mode)
        print(f"PASS {cycles} transitions · p95 {sorted(latencies)[int(.95*cycles)]*1000:.0f} ms · "
              f"max {max(latencies)*1000:.0f} ms · idle release")
    finally:
        for c in workers + cpu:
            c.close()
        process.terminate()
        process.wait(timeout=5)


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--app",type=Path,default=project/"build/Hot Load.app")
    cli.add_argument("--cycles",type=int,default=100)
    args=cli.parse_args()
    if not 1 <= args.cycles <= 10000:
        cli.error("Use 1–10000 cycles")
    with tempfile.TemporaryDirectory() as tmp:
        exercise(args.app,args.cycles,Path(tmp))
