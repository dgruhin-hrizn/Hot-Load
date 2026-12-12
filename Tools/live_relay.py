"""Exercise an isolated Ollama or whisper.cpp server through the real relay."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
import wave

PROJECT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT / "Adapters"))
from relay import Relay

BINARY = PROJECT / "build/Hot Load.app/Contents/MacOS/GPUCoordinator"


def wait(predicate):
    until = time.monotonic()+30
    while time.monotonic() < until:
        try:
            if predicate():
                return
        except OSError:
            pass
        time.sleep(.025)
    raise TimeoutError("No matching server or scheduler state")


def test(args, root, stack):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    host = f"127.0.0.1:{port}"
    env = dict(os.environ, HOME=str(root), OLLAMA_HOST=host, OLLAMA_NO_CLOUD="1",
               OLLAMA_MODELS=str(root/"models"))
    ollama = args.engine == "ollama"

    def start(*cmd):
        proc = subprocess.Popen(cmd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        stack.callback(proc.wait, 10)
        stack.callback(proc.terminate)
        return proc

    app = dict(id=args.engine, name=args.engine, source="client", weight=100, port=port,
               adapter="ollama" if ollama else "client")
    (root/"policy.json").write_text(json.dumps(dict(mode="Auto", apps=[app])))
    options = ["serve"] if ollama else ["--host", "127.0.0.1", "--port", str(port), "-m", args.model]
    server = start(args.server, *options)
    path = "/api/version" if ollama else "/"

    def ready():
        if server.poll() is not None:
            raise RuntimeError("server exited")
        with urllib.request.urlopen("http://"+host+path, timeout=1) as response:
            return response.status == 200

    wait(ready)
    start(BINARY, "--serve", "--lab", root)

    def state():
        return json.loads((root/"state.json").read_bytes())

    wait(lambda: "ollama" in state()["detected"] if ollama else state()["timestamp"])
    relay = stack.enter_context(Relay(args.engine, port, 0, root))
    threading.Thread(target=relay.serve_forever, daemon=True).start()
    stack.callback(relay.shutdown)
    url = f"http://127.0.0.1:{relay.server_port}"
    if ollama:
        (root/"Modelfile").write_text("FROM "+str(args.model.resolve())+"\n")
        subprocess.run([args.server, "create", "localtest", "-f", root/"Modelfile"],
                       env=env, timeout=60, check=True)

    if not ollama:
        # Repeat a short PCM clip to span more than one scheduler tick on fast Macs.
        with wave.open(str(args.wav), "rb") as src, wave.open(str(root/"sample.wav"), "wb") as out:
            out.setparams(src.getparams())
            frames = src.readframes(src.getframerate()*65)
            if not frames:
                raise ValueError("Empty audio sample")
            for _ in range(min(12, 1 + 60*src.getframerate()//src.getnframes())):
                out.writeframes(frames)

    def generate():
        if ollama:
            body = dict(model="localtest", prompt="Once", stream=True, options=dict(num_predict=200), keep_alive=0)
            req = urllib.request.Request(url+"/api/generate", json.dumps(body).encode(),
                                         {"Content-Type":"application/json"})
            with urllib.request.urlopen(req, timeout=60) as response:
                rows = [json.loads(line) for line in response]
                return len(rows) > 1 and rows[-1]["done"]
        raw = subprocess.check_output(["curl", "-fsS", "--max-time", "60", "-F",
                                       "file=@"+str(root/"sample.wav"), url+"/inference"])
        return bool(json.loads(raw)["text"].strip())

    with ThreadPoolExecutor(1) as pool:
        job = pool.submit(generate)
        wait(lambda: args.engine in state()["targets"] or job.done())
        active = args.engine in state()["targets"]
        if not job.result() or not active:
            raise RuntimeError("Missing output or request shorter than the sampling interval")
        wait(lambda: not state()["targets"])
        print("PASS", args.engine, "response, active request and idle release")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("engine", choices=["ollama","whisper"])
    cli.add_argument("server", type=Path)
    cli.add_argument("model", type=Path)
    cli.add_argument("--wav", type=Path)
    args = cli.parse_args()
    if args.engine == "whisper" and not args.wav:
        cli.error("provide --wav with a spoken test sample")
    with tempfile.TemporaryDirectory() as tmp, ExitStack() as stack:
        test(args, Path(tmp), stack)
