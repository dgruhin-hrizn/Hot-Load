"""Choose among explicitly trusted, equivalent OpenAI servers. No listener or retries."""
import argparse
import hashlib
from concurrent.futures import ThreadPoolExecutor
import json
import re
import shlex
import subprocess
import sys

# Keep the remote program constant. Only numeric ports and fixed actions cross the shell.
WORKER = r'''
import hashlib, fcntl, http.client, json, os, pathlib, sys, time
root = pathlib.Path.home()/"Library/Application Support/GPU Coordinator"
action, port = sys.argv[1], int(sys.argv[2])
def capacity():
    try:
        state = json.loads((root/"state.json").read_bytes())
        if state["version"] != 1 or not 0 <= time.time()-state["timestamp"] <= 2:
            raise ValueError()
        return dict(gpu=state.get("load"), jobs=len(state["targets"]), cpuJobs=len(state["cpuTargets"]),
                    limited=bool(state.get("memoryLimited")) or (state.get("cooling") or {}).get("scale",100)<100)
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return {"offline":True}

def supports(digest):
    conn=http.client.HTTPConnection("127.0.0.1",port,timeout=4)
    try:
        conn.request("GET","/v1/models")
        resp=conn.getresponse()
        body=resp.read(1048577)
        if resp.status!=200 or len(body)>1048576:
            return False
        for model in json.loads(body)["data"]:
            name=model.get("id") if isinstance(model,dict) else None
            if isinstance(name,str) and hashlib.sha256(name.encode()).digest()==digest:
                return True
        return False
    finally:
        conn.close()

data=capacity()
if action=="status":
    print(json.dumps(data))
    sys.exit(0)
if data.get("limited",True) or type(data.get("gpu")) is not int:
    sys.exit(2)
if action=="probe":
    if not supports(sys.stdin.buffer.read(33)):
        sys.exit(2)
    print(json.dumps(capacity()))
    sys.exit(0)
body=sys.stdin.buffer.read(2097153)
if len(body)>2097152:
    sys.exit(2)
req=json.loads(body)
if not isinstance(req.get("model"),str) or not req["model"] or req.get("stream"):
    sys.exit(2)
if not supports(hashlib.sha256(req["model"].encode()).digest()) or capacity().get("limited",True):
    sys.exit(2)
fd=os.open(root/"request-fleet.lock",os.O_RDWR|os.O_CREAT|os.O_NOFOLLOW|os.O_NONBLOCK,0o600)
fcntl.flock(fd,fcntl.LOCK_SH|fcntl.LOCK_NB)
conn=http.client.HTTPConnection("127.0.0.1",port,timeout=180)
conn.request("POST","/v1/chat/completions",body,{"Content-Type":"application/json"})
resp=conn.getresponse()
if resp.status!=200:
    sys.exit(2)
reply=resp.read(16777217)
if len(reply)>16777216 or "choices" not in json.loads(reply):
    sys.exit(2)
sys.stdout.buffer.write(reply)
'''


def endpoint(value):
    host, sep, port = value.partition(":")
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9.-]{0,62}",host):
        raise ValueError("Use an existing SSH alias or local")
    if sep and (not re.fullmatch("[0-9]{1,5}",port) or not 1 <= int(port) <= 65535):
        raise ValueError("Invalid server port")
    return host, int(port or 0)


def invoke(host, port=0, body=None, *, probe=None):
    action = "probe" if probe is not None else ("status" if body is None else "chat")
    cmd = ["/usr/bin/python3","-I","-B","-S","-c",WORKER,action,str(port)]
    if host != "local":
        cmd = ["/usr/bin/ssh","-T","-a","-x","-oBatchMode=yes","-oStrictHostKeyChecking=yes",
               "-oConnectTimeout=4","-oClearAllForwardings=yes","-oPermitLocalCommand=no",
               "-oControlMaster=no","-oControlPath=none",host,shlex.join(cmd)]
    try:
        raw = subprocess.run(cmd,input=probe or body or b"",capture_output=True,check=True,
                             timeout=8 if body is None else 200).stdout
        return json.loads(raw)
    except (OSError, ValueError, subprocess.SubprocessError):
        return {"offline":True}


def rank(data):
    if not isinstance(data,dict) or data.get("offline") or data.get("limited") is not False:
        return None
    gpu = data.get("gpu")
    jobs = data.get("jobs")
    if type(gpu) is not int or not 0<=gpu<=100 or type(jobs) is not int or not 0<=jobs<=12:
        return None
    return gpu + 20*jobs


def main():
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("action",choices=["status","choose","chat"])
    cli.add_argument("hosts",nargs="+")
    args=cli.parse_args()
    if len(args.hosts)>8:
        cli.error("Choose up to eight trusted hosts")
    try:
        pool=[endpoint(h) for h in args.hosts]
    except ValueError as e:
        cli.error(str(e))
    body = digest = None
    if args.action=="chat":
        if not all(port for host,port in pool):
            cli.error("Use host:port for every trusted endpoint")
        body=sys.stdin.buffer.read(2097153)
        if len(body)>2097152:
            cli.error("Input too large")
        try:
            request=json.loads(body)
            if (not isinstance(request,dict) or request.get("stream") or
                    not isinstance(request.get("model"),str) or not request["model"]):
                raise ValueError()
            digest=hashlib.sha256(request["model"].encode()).digest()
        except ValueError:
            cli.error("Supply non-streaming chat JSON with an exact model name")
    with ThreadPoolExecutor(8) as executor:
        rows=list(executor.map(lambda pair:invoke(*pair,probe=digest),pool))
    if args.action=="status":
        print(json.dumps(dict(zip(args.hosts,rows))))
        return
    eligible=[(rank(row),i) for i,row in enumerate(rows) if rank(row) is not None]
    if not eligible:
        cli.error("No compatible server with fresh capacity. Nothing submitted.")
    _,i=min(eligible)
    if args.action=="choose":
        print(args.hosts[i])
        return
    result=invoke(*pool[i],body=body)
    if not isinstance(result,dict) or "choices" not in result:
        cli.error("Selected server unavailable, incompatible or request failed. No retry.")
    print(json.dumps(result))


if __name__=="__main__":
    main()
