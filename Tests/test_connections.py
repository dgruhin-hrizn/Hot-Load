from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import socket
import subprocess
import tempfile
import threading
import time
import unittest

BINARY = Path(__file__).resolve().parents[1]/"build/test-connections"
PRIVATE = "fixture-private-value"


class Endpoint(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.server.requests.append((self.path, self.headers.get("Authorization")))
        status, body = self.server.reply
        if status == -1:
            time.sleep(2)
            return
        self.send_response(status)
        if status == 302:
            self.send_header("Location", "/" + PRIVATE)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass


class Connections(unittest.TestCase):
    def setUp(self):
        self.server = ThreadingHTTPServer(("127.0.0.1",0),Endpoint)
        self.server.requests = []
        self.port = self.server.server_port
        self.server.reply = (200,b"{}")
        threading.Thread(target=self.server.serve_forever,args=(.02,),daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def check(self, kind, address, *expected):
        result = subprocess.run([BINARY,kind,str(address)],capture_output=True,text=True,timeout=5)
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertNotIn(PRIVATE,result.stdout+result.stderr)
        for fragment in expected:
            self.assertIn(fragment,result.stdout)
        return result.stdout

    def test_status_and_privacy(self):
        for status, message in [(302,"redirect blocked"),(401,"access denied"),(403,"access denied"),
                                (404,"--metrics"),(429,"rate limited"),(503,"server error")]:
            self.server.reply = status,PRIVATE.encode()
            self.check("llama",self.port,"failure",f"HTTP {status}",message,f"127.0.0.1:{self.port}/metrics")
        self.assertEqual(self.server.requests,[("/metrics",None)]*6)

    def test_formats_and_limits(self):
        for kind,body,level,message in [
            ("ollama",b"not-json","failure","Invalid JSON"),
            ("studio",b'{"wrong":[]}',"failure","Unexpected API"),
            ("openai",b'{"data":[]}',"success","Server reachable"),
            ("strata",b"llamacpp:requests_processing 1","failure","Strata"),
            ("llama",b"llamacpp:requests_processing 1","success","busy"),
            ("vllm",b"vllm:num_requests_running 0","success","idle"),
            ("ollama",b"x"*1048577,"failure","1 MiB")]:
            self.server.reply = 200,body
            self.check(kind,self.port,level,message)

    def test_transport(self):
        self.server.reply = -1,b""
        self.check("studio",self.port,"timed out")
        with socket.socket() as unused:
            unused.bind(("127.0.0.1",0))
            # Some macOS configurations time out on an unserved loopback port.
            message = self.check("ollama",unused.getsockname()[1],"failure")
            self.assertRegex(message, "Could not connect|timed out")
        self.check("openai",0,"Invalid local port")

    def test_opt_in_settings(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)/"settings.json"
            self.check("omlx",path,"Cannot read")
            settings = {"auth":{"api_key":PRIVATE}}
            path.write_text(json.dumps(settings))
            self.check("omlx",path,"No request was sent")
            settings["server"] = {"port":True}
            path.write_text(json.dumps(settings))
            self.check("omlx",path,"Invalid local port")
            self.assertFalse(self.server.requests)
            settings["server"] = {"port":self.port}
            path.write_text(json.dumps(settings))
            self.server.reply = 401,PRIVATE.encode()
            self.check("omlx",path,"HTTP 401","Verify the API key")
            self.server.reply = 200,b'{"active_models":{"models":[{"generating":true}]}}'
            self.check("omlx",path,"success","generating")
            self.assertEqual(self.server.requests,[("/admin/api/activity","Bearer "+PRIVATE)]*2)
