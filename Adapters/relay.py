"""Optional streaming demand signal for trusted local clients. No body logs."""
import argparse
import contextlib
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from gpucoord import Client, ROOT

POST = {
    "/v1/chat/completions", "/v1/completions", "/v1/responses", "/v1/messages",
    "/v1/embeddings", "/v1/audio/transcriptions", "/v1/audio/speech",
    "/api/chat", "/api/generate", "/api/embed", "/api/embeddings",
    "/completion", "/inference", "/sdapi/v1/txt2img", "/sdapi/v1/img2img",
    "/api/v1/chat", "/api/v0/chat/completions", "/api/v0/completions",
}
GET = {"/api/version", "/api/tags", "/v1/models", "/api/v0/models", "/api/v1/models", "/health"}
LIMIT = 64 * 1024 * 1024


class Relay(ThreadingHTTPServer):
    def __init__(self, name, upstream, listen, root=ROOT):
        if not 0 < upstream <= 65535 or upstream == listen:
            raise ValueError("Use distinct ports in 1…65535")
        Client(name, root)
        self.name, self.upstream, self.root = name, upstream, root
        super().__init__(("127.0.0.1", listen), Handler)

    def handle_error(self, request, client_address):
        pass  # Never emit tracebacks containing request data.


class Handler(BaseHTTPRequestHandler):
    timeout = 15
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_GET(self):
        self.forward(False)

    def do_POST(self):
        self.forward(True)

    def forward(self, busy):
        self.close_connection = True
        port = self.server.server_port
        if (len(self.headers.get_all("Host", [])) != 1 or
                self.headers.get("Host") not in (f"127.0.0.1:{port}", f"localhost:{port}") or
                "Origin" in self.headers or "Sec-Fetch-Site" in self.headers or
                "X-GPU-Coordinator-Relay" in self.headers):
            return self.send_error(403)
        for name in ("Content-Type", "Authorization", "X-Api-Key", "Accept", "Anthropic-Version"):
            values = self.headers.get_all(name, [])
            if len(values) > 1 or any("\r" in v or "\n" in v for v in values):
                return self.send_error(400)
        if self.path not in (POST if busy else GET):
            return self.send_error(404)
        lengths = self.headers.get_all("Content-Length", [])
        if "Transfer-Encoding" in self.headers or len(lengths) != int(busy):
            return self.send_error(411)
        if busy and (not lengths[0].isascii() or not lengths[0].isdigit() or len(lengths[0]) > 9):
            return self.send_error(400)
        size = int(lengths[0]) if busy else 0
        if size > LIMIT:
            return self.send_error(413)
        body = self.rfile.read(size) if busy else None
        if busy and len(body) != size:
            return self.send_error(400)
        headers = {k:self.headers[k] for k in ("Content-Type","Authorization","Accept","X-Api-Key",
                                                "Anthropic-Version") if k in self.headers}
        headers["X-GPU-Coordinator-Relay"] = "1"
        server = self.server
        upstream = http.client.HTTPConnection("127.0.0.1", server.upstream, timeout=300)
        lease = Client(server.name, server.root, "request") if busy else contextlib.nullcontext()
        started = False
        try:
            with lease, contextlib.closing(upstream):
                upstream.request(self.command, self.path, body=body, headers=headers)
                response = upstream.getresponse()
                if 300 <= response.status < 400:
                    return self.send_error(502)
                self.send_response(response.status)
                for key in ("Content-Type","Cache-Control","Content-Encoding","Retry-After","Content-Length"):
                    if key in response.headers and not (key == "Content-Length" and response.chunked):
                        self.send_header(key, response.headers[key])
                self.send_header("Connection", "close")
                self.end_headers()
                started = True
                while True:
                    data = response.read1(65536)
                    if not data:
                        break
                    self.wfile.write(data)
        except (OSError, http.client.HTTPException):
            if not started:
                with contextlib.suppress(OSError):
                    self.send_error(502)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app_id")
    parser.add_argument("--upstream", type=int, required=True)
    parser.add_argument("--listen", type=int, default=19770)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--managed", action="store_true", help="Stop accepting new requests when stdin closes")
    args = parser.parse_args()
    with Relay(args.app_id, args.upstream, args.listen, args.root) as relay:
        if args.managed:
            import sys
            import threading
            relay.daemon_threads = False
            def supervise():
                try:
                    sys.stdin.buffer.read(1)
                finally:
                    relay.shutdown()
            threading.Thread(target=supervise,daemon=True).start()
        print(f"Listening on http://127.0.0.1:{relay.server_port} for {args.app_id}", flush=True)
        try:
            relay.serve_forever()
        except KeyboardInterrupt:
            pass
