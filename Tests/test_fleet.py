import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
import threading
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Adapters"))
import fleet


class Service(BaseHTTPRequestHandler):
    def log_message(self,*args):
        pass

    def respond(self, data):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(data).encode())

    def do_GET(self):
        self.respond({"data":[{"id":getattr(self.server,"model","sample")}]})

    def do_POST(self):
        self.server.calls += 1
        self.rfile.read(int(self.headers["Content-Length"]))
        self.respond({"choices":[{"message":{"content":"ok"}}]})


class FleetTest(unittest.TestCase):
    def test_pool(self):
        for name in ["-oProxyCommand=x","test port","bad:65536","bad:0","test:33:2",""]:
            with self.assertRaises(ValueError):
                fleet.endpoint(name)
        self.assertEqual(fleet.endpoint("studio:8080"),("studio",8080))
        self.assertIsNone(fleet.rank({"offline":True}))
        self.assertIsNone(fleet.rank(dict(gpu=0,jobs=0,limited=True)))
        self.assertEqual(fleet.rank(dict(gpu=10,jobs=2,limited=False)),50)

    def test_route(self):
        with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(("127.0.0.1",0),Service) as server:
            server.calls=0
            threading.Thread(target=server.serve_forever,daemon=True).start()
            root=Path(home)/"Library/Application Support/GPU Coordinator"
            root.mkdir(parents=True)
            def request(age,model,*others):
                s=dict(version=1, timestamp=time.time()-age, load=4, targets={},cpuTargets={})
                (root/"state.json").write_text(json.dumps(s))
                return subprocess.run([sys.executable,"-I","-B",fleet.__file__,"chat",*others,"local:"+str(server.server_port)],
                    input=json.dumps(dict(model=model,messages=[])).encode(),capture_output=True,
                    env=dict(os.environ,HOME=home),timeout=12)
            try:
                self.assertEqual(request(0,"sample").returncode,0)
                self.assertNotEqual(request(0,"wrong").returncode,0)
                self.assertNotEqual(request(20,"sample").returncode,0)
                self.assertEqual(server.calls,1)
                with ThreadingHTTPServer(("127.0.0.1",0),Service) as other:
                    other.model="different"
                    other.calls=0
                    threading.Thread(target=other.serve_forever,daemon=True).start()
                    try:
                        first="local:"+str(other.server_port)
                        self.assertEqual(request(0,"sample",first).returncode,0)
                        self.assertEqual(other.calls,0)
                        self.assertEqual(server.calls,2)
                        self.assertEqual(request(0,"different",first).returncode,0)
                        self.assertEqual(other.calls,1)
                        self.assertNotEqual(request(0,"unknown",first).returncode,0)
                        self.assertEqual(other.calls+server.calls,3)
                    finally:
                        other.shutdown()
            finally:
                server.shutdown()
