import contextlib
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import socket
import stat
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import unittest

PROJECT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT / "Adapters"))
from gpucoord import Client
from relay import Relay
from lms_watch import busy

BINARY = PROJECT / "build/Hot Load.app/Contents/MacOS/GPUCoordinator"


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.server.paths.append(self.path)
        if self.server.redirect:
            self.send_response(302)
            self.send_header("Location", f"http://127.0.0.1:{self.server.server_port}/unexpected")
            self.end_headers()
            return
        if self.path == "/metrics":
            body = f'vllm:num_requests_running{{rank="0"}} {int(self.server.active)}\n'
            body += f'vllm:generation_tokens_total{{rank="0"}} {int(time.monotonic()*100)}\n'
        elif self.path == "/api/version":
            body = '{"version":"mock"}'
        elif self.path == "/api/v0/models":
            body = '{"data":[{"state":"loaded"}]}'
        else:
            return self.send_error(404)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(body.encode())

    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson")
        self.end_headers()
        self.wfile.write(b'{"done":false}\n')
        self.server.release.wait(4)
        self.wfile.write(b'{"done":true}\n')


class Integration(unittest.TestCase):
    def setUp(self):
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        self.root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.stack = stack
        self.fixture = ThreadingHTTPServer(("127.0.0.1",0),Fixture)
        self.fixture.active = False
        self.fixture.paths = []
        self.fixture.redirect = False
        self.fixture.release = threading.Event()
        self.serve(self.fixture)
        self.port = self.fixture.server_port

    def serve(self, service):
        self.stack.enter_context(service)
        threading.Thread(target=service.serve_forever, args=(.025,), daemon=True).start()
        self.stack.callback(service.shutdown)

    def start(self, mode="Auto"):
        entries = [dict(name=k,id=k,adapter=k,port=self.port,source="client",weight=25)
                   for k in ("vllm","ollama","studio","client")]
        entries[-1]["goal"] = 100
        (self.root/"policy.json").write_text(json.dumps(dict(mode=mode, apps=entries)))
        proc = subprocess.Popen([BINARY,"--serve","--lab",self.root])
        self.stack.callback(proc.wait,5)
        self.stack.callback(proc.terminate)
        self.wait(lambda s: set(s["detected"])=={"vllm","ollama","studio"})

    def wait(self, test):
        state = None
        for _ in range(120):
            try:
                state = json.loads((self.root/"state.json").read_bytes())
                if test(state):
                    return state
            except FileNotFoundError:
                pass
            time.sleep(.04)
        self.fail(str(state))

    def test_default_privacy(self):
        registry = [dict(id="fixture", name="Fixture", kind="openai", port=self.port, hint="Local")]
        (self.root/"adapters.json").write_text(json.dumps(registry))
        with subprocess.Popen([BINARY, "--serve", "--lab", self.root]) as proc:
            try:
                s = self.wait(lambda s: s["timestamp"] > 0)
                self.wait(lambda newer: newer["timestamp"] > s["timestamp"])
                self.assertEqual(self.fixture.paths, [])
                self.assertEqual(s["cooling"]["scale"], 100)
                config = json.loads((self.root/"policy.json").read_text())
                self.assertTrue(all(row["source"] == row["adapter"] == "client" for row in config["apps"]))
                for name in ("state.json", "policy.json", "engine.lock"):
                    self.assertEqual(stat.S_IMODE((self.root/name).stat().st_mode) & 0o077, 0)
            finally:
                proc.terminate()

    def test_probe_rejects_redirect(self):
        self.fixture.redirect = True
        row = dict(id="fixture", name="Fixture", adapter="openai", port=self.port, weight=100, source="client")
        (self.root/"policy.json").write_text(json.dumps(dict(mode="Auto", apps=[row])))
        with subprocess.Popen([BINARY, "--serve", "--lab", self.root]) as proc:
            try:
                first = self.wait(lambda s: bool(self.fixture.paths))
                self.wait(lambda s: s["timestamp"] > first["timestamp"])
                self.assertEqual(self.fixture.paths, ["/v1/models"])
            finally:
                proc.terminate()

    def test_relay_ambiguous_headers(self):
        service = Relay("ollama", self.port, 0, self.root)
        self.serve(service)
        for header, code in [("Host: other", 403), ("Authorization: a\r\nAuthorization: b", 400),
                             ("Content-Length: 2", 411), ("Sec-Fetch-Site: same-site", 403)]:
            with socket.create_connection(service.server_address, timeout=3) as conn:
                request = (f"POST /api/chat HTTP/1.1\r\nHost: 127.0.0.1:{service.server_port}\r\n"
                           f"Content-Length: 2\r\n{header}\r\n\r\n{{}}")
                conn.sendall(request.encode())
                self.assertEqual(int(conn.makefile("rb").readline().split()[1]), code)

    def test_protected(self):
        self.start()
        policy = json.loads((self.root/"policy.json").read_text())
        policy["apps"][-1]["protect"] = True
        temp = self.root/"tmp"
        temp.write_text(json.dumps(policy))
        temp.replace(self.root/"policy.json")
        with Client("client",self.root), Client("other",self.root), Client("ollama",self.root):
            s = self.wait(lambda s:s["targets"]=={"client":100,"ollama":50})
            self.assertEqual(s["allocations"],{"client":50,"ollama":50})
        self.wait(lambda s:s["targets"]=={})

    def test_server_change_drops_old_detection_and_rechecks(self):
        self.start()
        path = self.root/"policy.json"
        policy = json.loads(path.read_text())
        app = next(a for a in policy["apps"] if a["id"] == "ollama")
        def save():
            temp = self.root/"edited"
            temp.write_text(json.dumps(policy))
            temp.replace(path)

        # Keep the new response pending until we verify that the coordinator
        # dropped the old detection. Polling can miss a single 125 ms frame.
        requested = threading.Event()
        release = threading.Event()
        class Replacement(Fixture):
            def do_GET(self):
                requested.set()
                if release.wait(2):
                    super().do_GET()

        other = ThreadingHTTPServer(("127.0.0.1",0),Replacement)
        other.paths, other.redirect = [], False
        self.serve(other)
        self.stack.callback(release.set)
        app["port"] = other.server_port
        save()
        self.assertTrue(requested.wait(3))
        self.wait(lambda s:"ollama" not in s["detected"])
        release.set()
        self.wait(lambda s:"ollama" in s["detected"])
        self.assertEqual(other.paths, ["/api/version"])
        app["adapter"] = "client"
        save()
        self.wait(lambda s:"ollama" not in s["detected"])
        other.redirect = True
        app["adapter"] = "ollama"
        save()
        # Re-enabling the same endpoint must wait for a fresh successful probe.
        observed = self.wait(lambda s:len(other.paths) >= 2 or "ollama" in s["detected"])
        self.assertNotIn("ollama",observed["detected"])
        self.assertEqual(other.paths, ["/api/version"] * 2)

    def test_retired_meter_cannot_reclaim_gpu_share(self):
        pending = threading.Event()
        release = threading.Event()
        class SlowMeter(Fixture):
            def do_GET(self):
                pending.set()
                release.wait(2)
                try:
                    super().do_GET()
                except (BrokenPipeError, ConnectionResetError):
                    pass  # The coordinator cancelled this obsolete request.

        meter = ThreadingHTTPServer(("127.0.0.1",0),SlowMeter)
        meter.paths, meter.redirect, meter.active = [], False, True
        self.serve(meter)
        self.stack.callback(release.set)
        self.start()
        path = self.root/"policy.json"
        policy = json.loads(path.read_text())
        def switch(port):
            policy["apps"][0]["port"] = port
            temp = self.root/"edited"
            temp.write_text(json.dumps(policy))
            temp.replace(path)

        with Client("client",self.root):
            self.fixture.active = True
            self.wait(lambda s:s["targets"] == {"client":50,"vllm":50})
            switch(meter.server_port)
            self.assertTrue(pending.wait(2))
            self.wait(lambda s:s["targets"] == {"client":100})
            self.fixture.active = False
            switch(self.port)
            fresh = self.wait(lambda s:"vllm" in s["detected"] and s["targets"] == {"client":100})
            release.set()
            later = self.wait(lambda s:s["timestamp"] > fresh["timestamp"])
            self.assertIn("vllm",later["detected"])
            self.assertEqual(later["targets"],{"client":100})

    def test_metrics(self):
        self.start()
        self.wait(lambda s:not s["targets"])
        with Client("client",self.root):
            self.wait(lambda s:s["targets"] == {"client":100})
            self.fixture.active = True
            self.wait(lambda s:s["targets"] == {"client":50,"vllm":50} and 80 < s["rates"].get("vllm",0) < 120)
            self.fixture.active = False
            self.wait(lambda s:s["targets"] == {"client":100} and not s["rates"])

    def test_adaptive_cap_does_not_amplify_another_goal(self):
        self.start()
        path = self.root/"policy.json"
        policy = json.loads(path.read_text())
        policy["apps"][-1]["gpuMax"] = 25
        policy["apps"][-2]["goal"] = 100
        policy["mode"] = "Adaptive"
        with contextlib.ExitStack() as stack:
            workers = {a["id"]:stack.enter_context(Client(a["id"],self.root)) for a in policy["apps"]}
            workers["client"].report(40)
            workers["studio"].report(40)
            self.wait(lambda s:len(s["targets"]) == 4 and len(s["rates"]) == 2)
            path.write_text(json.dumps(policy))
            first = self.wait(lambda s:s["targets"].get("studio",0) > 25)
            self.assertEqual(first["targets"]["client"],25)
            self.assertEqual(first["targets"]["studio"],30)
            self.assertEqual(sum(first["targets"].values()),100)
            self.wait(lambda s:not s["rates"] and set(s["targets"].values()) == {25})

    def test_adaptive_requires_new_feedback_after_peer_changes(self):
        self.start("Adaptive")
        with Client("client",self.root) as worker:
            worker.report(40)
            solo = self.wait(lambda s:s["rates"].get("client") == 40)
            self.assertEqual(solo["targets"], {"client":100})
            with Client("ollama",self.root,"request"):
                shared = self.wait(lambda s:"ollama" in s["targets"])
                self.assertEqual(shared["targets"], {"client":50,"ollama":50})
                worker.report(45)
                raised = self.wait(lambda s:s["rates"].get("client") == 45)
                self.assertEqual(raised["targets"], {"client":55,"ollama":45})
            self.wait(lambda s:s["targets"] == {"client":100})
            with Client("studio",self.root,"request"):
                replaced = self.wait(lambda s:"studio" in s["targets"])
                self.assertEqual(replaced["targets"], {"client":50,"studio":50})

    def test_expiring_feedback_and_pulse(self):
        self.start("Adaptive")
        with Client("client",self.root) as worker, Client("ollama",self.root,"request"):
            self.wait(lambda s:s["targets"] == {"client":50,"ollama":50})
            worker.report(55)
            first = self.wait(lambda s:s["targets"]["client"] > 50)
            self.assertEqual(first["targets"]["client"],55)
            # Observe the whole lifetime of a single sample. A cached reading
            # must never trigger another boost, even after the cooldown.
            def expired(state):
                if not state["rates"]:
                    self.assertEqual(state["targets"]["client"],50)
                    return True
                self.assertEqual(state["rates"].get("client"),55)
                self.assertEqual(state["targets"]["client"],55)
                return False
            self.wait(expired)

            # Start fresh and keep reporting through the cooldown. A delayed
            # heartbeat on a busy runner cannot expire the first boost.
            def boosted(state):
                if state["targets"]["client"] >= 60:
                    return True
                worker.report(55)
                return False
            self.assertEqual(self.wait(boosted)["targets"]["client"],60)
            self.wait(lambda s:s["targets"]["client"] == 50 and not s["rates"])
        (self.root/"pulse-client").write_text(f"{time.time()} 1")
        self.wait(lambda s:s["clients"] == ["client"])
        self.wait(lambda s:s["targets"] == {})
        for status in ("processingPrompt","generating","computingEmbedding","computingDecision"):
            self.assertTrue(busy([{"status":status}]))
        self.assertFalse(busy([{"status":"idle","queued":0}]))

    def test_streaming_and_security(self):
        self.start()
        service = Relay("ollama", self.port, 0, self.root)
        self.serve(service)
        def request(path, headers=None):
            c = http.client.HTTPConnection("127.0.0.1", service.server_port,timeout=4)
            self.stack.callback(c.close)
            c.request("POST",path,b'{"test":"discard-me"}',headers or {})
            return self.stack.enter_context(c.getresponse())
        self.assertEqual(request("/api/pull").status,404)
        self.assertEqual(request("/api/chat",{"Origin":"https://example.org"}).status,403)
        self.assertEqual(request("/api/chat",{"Host":"example.org"}).status,403)
        self.assertEqual(request("/api/chat",{"X-GPU-Coordinator-Relay":"1"}).status,403)
        self.assertEqual(request("/api/chat",{"Transfer-Encoding":"chunked"}).status,411)
        response = request("/api/chat")
        self.assertEqual(response.readline(),b'{"done":false}\n')
        self.wait(lambda s:s["targets"]=={"ollama":100} and not s["clients"])
        self.fixture.release.set()
        self.assertEqual(response.read(),b'{"done":true}\n')
        self.wait(lambda s:not s["targets"])
        for f in self.root.iterdir():
            self.assertNotIn(b"discard-me",f.read_bytes())

    def test_crash_releases_demand(self):
        self.start()
        with Client("client", self.root):
            worker = subprocess.Popen([sys.executable, "-c",
                "import sys,time;from gpucoord import Client;c=Client('ollama',sys.argv[1]).__enter__();time.sleep(20)",
                self.root],cwd=PROJECT/"Adapters")
            try:
                self.wait(lambda s:s["targets"]=={"client":50,"ollama":50})
            finally:
                worker.kill()
                worker.wait(timeout=3)
            self.wait(lambda s:s["targets"]=={"client":100})

    def test_adaptive_context_switch_resets_only_the_old_boost(self):
        self.start("Adaptive")
        with Client("client",self.root) as worker, Client("ollama",self.root,"request"):
            self.wait(lambda s:s["targets"] == {"client":50,"ollama":50})
            worker.report(40,context="private-old-model")
            self.wait(lambda s:s["targets"]["client"] == 55)
            # The worker and manual goal stay connected across the phase switch.
            worker.report(100,context="private-new-model")
            current = self.wait(lambda s:s["rates"].get("client") == 100)
            self.assertEqual(current["targets"], {"client":50,"ollama":50})
            self.assertNotIn("private-new-model",json.dumps(current))
            self.assertNotIn((self.root/"rate-client").read_text().split()[-1],json.dumps(current))
            worker.report(35,context="private-third-model")
            resumed = self.wait(lambda s:s["rates"].get("client") == 35)
            self.assertEqual(resumed["targets"], {"client":55,"ollama":45})

    def test_relative(self):
        self.start("Adaptive")
        path = self.root/"policy.json"
        p = json.loads(path.read_text())
        del p["apps"][-1]["goal"]
        p["relativeGoal"] = 80
        path.write_text(json.dumps(p))
        with Client("client", self.root) as client:
            self.wait(lambda s:bool(s["clients"]))
            for _ in range(12):
                client.report(80,context="private-fixture")
                time.sleep(.2)
            self.wait(lambda s:s.get("references",{}).get("client")==80)
            self.assertNotIn("private-fixture",(self.root/"rate-client").read_text())
            client.report(80)
            self.wait(lambda s:not s.get("references") and s["rates"].get("client")==80)
            client.report(80,context="different")
            time.sleep(.3)
            self.wait(lambda s:not s.get("references"))

    def test_learning_overlap_and_recovery(self):
        self.start("Adaptive")
        path = self.root/"policy.json"
        p = json.loads(path.read_text())
        del p["apps"][-1]["goal"]
        p["relativeGoal"] = 80
        path.write_text(json.dumps(p))

        def progress(state):
            return state.get("learning",{}).get("client",{})

        with Client("client",self.root) as client:
            self.wait(lambda s:"waiting" in progress(s))
            for _ in range(12):
                client.report(100,context="same-model-and-phase")
                time.sleep(.19)
            self.wait(lambda s:"ready" in progress(s))
            with Client("studio",self.root,role="request"):
                self.wait(lambda s:len(s["targets"]) == 2)
                client.report(45,context="same-model-and-phase")
                time.sleep(.65)
                self.assertIn("ready",progress(json.loads((self.root/"state.json").read_bytes())))
                for _ in range(4):
                    client.report(45,context="same-model-and-phase")
                    time.sleep(.2)
                low = self.wait(lambda s:"below" in progress(s))
                self.assertEqual(low["references"]["client"],100)
                self.assertNotIn("same-model-and-phase",json.dumps(low))
                self.assertNotIn((self.root/"rate-client").read_text().split()[-1],json.dumps(low))
                client.report(82,context="same-model-and-phase")
                self.wait(lambda s:"ready" in progress(s))
                client.report(25,context="other-context")
                self.wait(lambda s:"needsSolo" in progress(s))
            self.wait(lambda s:progress(s).get("learning",{}).get("_0")==0)
            client.report(73,context="other-context")
            self.wait(lambda s:progress(s).get("learning",{}).get("_0")==1)

    def test_other_routes(self):
        self.start()
        service = Relay("client",self.port,0,self.root)
        self.serve(service)
        for path in ["/inference","/sdapi/v1/txt2img","/sdapi/v1/img2img","/v1/chat/completions","/completion"]:
            with self.subTest(path=path):
                self.fixture.release.clear()
                c = http.client.HTTPConnection("127.0.0.1", service.server_port,timeout=5)
                self.stack.callback(c.close)
                c.request("POST",path,b"{}")
                with c.getresponse() as response:
                    self.assertEqual(response.status,200)
                    self.wait(lambda s:s["targets"]=={"client":100})
                    self.fixture.release.set()
                    response.read()
                self.wait(lambda s:not s["targets"])

    def test_agent(self):
        self.start()
        for allow in (False, True):
            code = "from pathlib import Path; import hotload,sys; hotload.serve(bool(int(sys.argv[1])),Path(sys.argv[2]))"
            with subprocess.Popen([sys.executable,"-B","-c",code,str(int(allow)),self.root],
                                  cwd=PROJECT/"Adapters",stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True) as proc:
                try:
                    def call(method,**params):
                        proc.stdin.write(json.dumps(dict(jsonrpc="2.0",id=1,method=method,params=params))+"\n")
                        proc.stdin.flush()
                        return json.loads(proc.stdout.readline())
                    call("initialize", protocolVersion="2025-06-18")
                    self.assertEqual(len(call("tools/list")["result"]["tools"]),1+int(allow))
                    result=call("tools/call",name="status")["result"]["content"][0]["text"]
                    self.assertIn("targets",result)
                    self.assertNotIn("includedApps",result)
                    for name,seconds in (("client",61),("../invalid",2),("unknown",1),("client",True)):
                        self.assertIn("error",call("tools/call",name="request",arguments=dict(workload=name,seconds=seconds)))
                    reply=call("tools/call",name="request",arguments=dict(workload="client",seconds=1))
                    if allow:
                        self.assertIn("result",reply)
                        self.wait(lambda s:s["targets"]=={"client":100})
                        self.wait(lambda s:not s["targets"])
                        call("tools/call",name="request",arguments=dict(workload="client",seconds=60))
                        self.wait(lambda s:bool(s["targets"]))
                    else:
                        self.assertIn("error",reply)
                finally:
                    proc.stdin.close()
                    proc.wait(timeout=4)
            self.wait(lambda s:not s["targets"])

    def test_managed(self):
        self.start()
        folder = PROJECT/"build/Hot Load.app/Contents/Resources/Adapters"
        with subprocess.Popen([sys.executable,"-I","-S","-B","-c",
            "import sys,runpy;sys.path.insert(0,sys.argv.pop(1));runpy.run_module('relay',run_name='__main__')",
            folder,"client","--upstream",str(self.port),"--listen","0","--managed","--root",self.root],
            stdout=subprocess.PIPE,stdin=subprocess.PIPE,text=True) as proc:
            try:
                url = proc.stdout.readline().split()[2]
                c = http.client.HTTPConnection(url.split("//")[1], timeout=5)
                self.stack.callback(c.close)
                c.request("POST","/v1/responses",b"{}")
                with c.getresponse() as response:
                    self.assertEqual(response.status,200)
                    self.wait(lambda s:bool(s["targets"]))
                    proc.stdin.close()
                    self.fixture.release.set()
                    self.assertIn(b'"done":true',response.read())
                self.assertEqual(proc.wait(5),0)
                self.wait(lambda s:not s["targets"])
            finally:
                if proc.poll() is None:
                    proc.terminate()
