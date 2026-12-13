"""Local status and optional bounded requests over stdin/stdout. Python 3.9+."""
import argparse
import json
import sys
import threading
import time
from gpucoord import Client, ROOT


def status(root=ROOT):
    try:
        s = json.loads((root/"state.json").read_bytes())
        if s["version"] == 1 and 0 <= time.time()-s["timestamp"] <= 2:
            return {k: s.get(k) for k in ("version", "mode", "targets", "cpuTargets", "clients",
                                           "rates", "stepSeconds", "gpuPauseMS", "memoryLimited")}
    except (OSError, ValueError, KeyError, TypeError):
        pass
    return {"offline": True}


def serve(allow=False, root=ROOT):
    tools = [dict(name="status", description="Local budgets and measured rates by workload ID",
                  inputSchema=dict(type="object", properties={}, additionalProperties=False))]
    if allow:
        tools.append(dict(name="request", description="Signal temporary GPU demand for a configured ID",
                          inputSchema=dict(type="object", properties=dict(
                              workload=dict(type="string"), seconds=dict(type="integer", minimum=1, maximum=60)),
                              required=["workload", "seconds"], additionalProperties=False)))
    lease = timer = None
    ready = False
    try:
        for line in sys.stdin:
            rid = None
            try:
                req = json.loads(line)
                if not isinstance(req, dict) or req.get("jsonrpc") != "2.0":
                    raise ValueError()
                rid = req.get("id")
                method = req.get("method")
                if rid is None:
                    continue
                params = req.get("params", {})
                if method == "initialize":
                    version = params.get("protocolVersion")
                    if version not in ("2024-11-05","2025-03-26","2025-06-18","2025-11-25"):
                        version = "2025-06-18"
                    result = dict(protocolVersion=version, capabilities={"tools":{}},
                                  serverInfo=dict(name="hot-load", version="1.1.3"))
                    ready = True
                elif method == "ping":
                    result = {}
                elif ready and method == "tools/list":
                    result = dict(tools=tools)
                elif ready and method == "tools/call":
                    args = params.get("arguments", {})
                    data = status(root)
                    if allow and params["name"] == "request":
                        seconds, name = args["seconds"], args["workload"]
                        if (data.get("offline") or type(seconds) is not int or not 1 <= seconds <= 60
                                or set(args) != {"workload", "seconds"} or
                                name not in [a["id"] for a in json.loads((root/"policy.json").read_bytes())["apps"]]):
                            raise ValueError()
                        if timer:
                            timer.cancel()
                            timer.join()
                            lease.close()
                        lease = Client(name, root, role="request").__enter__()
                        if not lease.handle:
                            raise ValueError()
                        timer = threading.Timer(seconds, lease.close)
                        timer.daemon = True
                        timer.start()
                        data = dict(requested=name, seconds=seconds)
                    elif params["name"] != "status" or args:
                        raise ValueError()
                    result = dict(content=[dict(type="text", text=json.dumps(data))])
                else:
                    print(json.dumps(dict(jsonrpc="2.0", id=rid, error=dict(code=-32601,message="Unknown method"))),flush=True)
                    continue
                reply = dict(result=result)
            except (ValueError, TypeError, KeyError, AttributeError, OSError):
                reply = dict(error=dict(code=-32602, message="Invalid or unavailable request"))
            print(json.dumps(dict(jsonrpc="2.0", id=rid, **reply)),flush=True)
    finally:
        if timer:
            timer.cancel()
            timer.join()
        if lease:
            lease.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("status", "mcp"))
    parser.add_argument("--allow-requests", action="store_true")
    options = parser.parse_args()
    if options.command == "status":
        print(json.dumps(status(),indent=2))
    else:
        serve(options.allow_requests)
