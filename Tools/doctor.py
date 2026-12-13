"""Sample Hot Load's local heartbeat and explain pacing evidence without exporting identifiers."""
import argparse
import html
import json
import os
from pathlib import Path
import stat
import time

ROOT = Path.home() / "Library/Application Support/GPU Coordinator"
MODES = ("Auto", "Adaptive", "Off")
LIMIT = 1024 * 1024


def read(root):
    try:
        fd = os.open(root/"state.json", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as f:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                return None
            raw = f.read(LIMIT+1)
        if len(raw) > LIMIT:
            return None
        s = json.loads(raw)
        if (type(s["version"]) is not int or s["version"] != 1 or
                type(s["timestamp"]) not in (int, float) or
                not 0 <= time.time()-s["timestamp"] <= 2 or s["mode"] not in MODES):
            return None
        if not isinstance(s["clients"], list) or not all(isinstance(x, str) for x in s["clients"]):
            return None
        for key in ("targets", "cpuTargets"):
            if not isinstance(s[key], dict) or len(s[key]) > 128 or not all(
                    type(p) is int and 1 <= p <= 100 for p in s[key].values()):
                return None
        return s
    except (OSError, ValueError, TypeError, OverflowError, KeyError, RecursionError):
        return None


def mapping(obj):
    return obj if isinstance(obj, dict) else {}


def values(obj):
    return obj if isinstance(obj, list) else []


def explain(s, resource, key, target, count):
    gpu = resource == "GPU"
    if gpu and key not in s["clients"]:
        return "observe", "Demand only", "Other workers can yield. This app has no active pacing connection."
    if s["mode"] == "Off":
        return "free", "Scheduling off", "Enable sharing in Hot Load to apply priorities."
    if target == 100:
        return "free", "Unrestricted", "The coordinator requests no pause."
    reasons = []
    if gpu:
        if key in values(mapping(s.get("cooling")).get("reduced")):
            reasons.append("thermal pacing")
        if key in values(s.get("memoryLimited")):
            reasons.append("memory pressure")
    if key in mapping(s.get("pilot"+resource)):
        reasons.append("Autopilot")
    elif count > 1:
        reasons.append("other active workloads")
    if not reasons:
        reasons.append("solo limit — check the app maximum")
    context = " · ".join(reasons)
    pause = mapping(s.get(resource.lower()+"PauseMS")).get(key)
    if type(pause) in (int, float) and 0 < pause <= 1e6:
        return "seen", "Pause reported", f"{pause:.2f} ms recent wait · {context}"
    return "pending", "No pause reported", f"Check the adapter during sustained work · {context}"


def sample(root, seconds, show_ids=False):
    aliases, rows = {}, {}
    start = time.monotonic()
    frames = []
    while True:
        s = read(root)
        frame = {}
        if s is not None:
            for resource, field in (("CPU", "cpuTargets"), ("GPU", "targets")):
                for key, target in sorted(s[field].items()):
                    if show_ids and key not in aliases:
                        print(f"Worker {len(aliases)+1} = {ascii(key)}", flush=True)
                    label = aliases.setdefault(key, len(aliases)+1)
                    row = (label, resource)
                    frame[row] = (target, *explain(s, resource, key, target, len(s[field])))
                    rows[row] = frame[row]
        frames.append(frame if s is not None else None)
        remaining = seconds - (time.monotonic()-start)
        if remaining <= 0:
            break
        time.sleep(min(.25, remaining))
    return frames, rows


def render(frames, rows):
    gaps = sum(f is None for f in frames)
    if gaps == len(frames):
        headline = "No fresh heartbeat"
        advice = "Open Hot Load, then run the check again. Missing or invalid data cannot confirm idle time."
    elif not rows:
        headline = "No active targets observed"
        advice = "Repeat while work is running. Check that your app is included and its adapter is connected."
    else:
        headline = "What actually paused?"
        advice = "Targets guide cooperative workers. A recent wait confirms a pause, not the exact share of hardware used."
    cards = []
    for (label, resource), last in sorted(rows.items()):
        row = (label, resource)
        marks = []
        seen = pending = 0
        lowest = 100
        for frame in frames:
            if frame is None:
                kind, tip = "gap", "Heartbeat unavailable"
            elif row not in frame:
                kind, tip = "idle", "No target"
            else:
                target, kind, title, detail = frame[row]
                seen += kind == "seen"
                pending += kind == "pending"
                if kind in ("seen","pending"):
                    lowest = min(lowest, target)
                tip = f"{title} · {target}% · {detail}"
            marks.append(f'<i class="{kind}" title="{html.escape(tip)}"></i>')
        target, kind, title, detail = last
        if frames[-1] is None:
            title, detail = "Signal lost", "Check the coordinator heartbeat."
        elif row not in frames[-1]:
            title, detail = "Idle", f"No current target. Last active target {target}%"
        if seen or pending:
            evidence = f"Lowest target {lowest}% · {seen} of {seen+pending} limited samples showed a recent pause"
        else:
            evidence = "No pacing limit observed during capture"
        amount = f"{target}%" if title not in ("Signal lost", "Idle") else "—"
        cards.append(f"""<section><h2>Worker {label} · {resource}</h2>
        <strong>{amount}</strong> {title}<p>{html.escape(detail)}</p>
        <div class="strip">{''.join(marks)}</div><small>{evidence}</small></section>""")
    legend = "".join(f'<span><i class="{kind}"></i>{text}</span>' for kind, text in [
        ("seen","Pause reported"), ("pending","Limit unconfirmed"), ("observe","Demand only"),
        ("free","Unrestricted"), ("idle","Idle"), ("gap","Unknown")])
    return """<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none';style-src 'unsafe-inline'">
<title>Hot Load · Pacing check</title>
<style>
body{font:16px/1.5 system-ui;background:#10151d;color:#f6f7fc;margin:5vh auto;padding:0 5%;max-width:760px}
b,strong{color:#ffb675}h1{font-size:clamp(26px,5vw,42px);letter-spacing:-.04em;margin:10px 0}
h2{font-size:16px;margin:0 0 8px}strong{font-size:24px;margin-right:8px;font-variant-numeric:tabular-nums}
section{background:#1b2330;padding:20px;margin:15px 0;border-radius:16px}
p,small,span{color:#c3cddc}p{margin:4px 0 16px}.strip{display:flex;margin:10px 0}
i{display:inline-block;flex:1;height:16px;background:#414f60}
span{display:inline-block;font-size:13px;margin-right:14px}span i{width:10px;height:10px;margin-right:5px;border-radius:50%}
.seen{background:#57d7b4}.free{background:#87abfa}.pending{background:#ffbb66}
.observe{background:#b999fa}.gap{background:#fb7f91}
</style><body><b>HOT LOAD / PACING CHECK</b>""" + f"""
<h1>{headline}</h1><p>{advice}</p>{legend}
<p><small>{len(frames)} samples · {gaps} unavailable · Oldest to newest, about 4 samples per second</small></p>
{''.join(cards)}
<p>Hover over a strip for sample details. A reported wait can remain visible for two seconds.
Repeated samples can reflect the same wait. Missing telemetry does not prove a worker ignored its limit.</p>
<small>Worker numbers apply to this capture only. No names, paths or model identifiers are included.</small></body></html>"""


def save(path, report):
    with os.fdopen(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w", encoding="utf-8") as f:
        f.write(report)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--show-ids", action="store_true", help="Print worker IDs in the terminal only")
    parser.add_argument("--seconds", type=int, default=10)
    parser.add_argument("--output", type=Path, default=Path("Hot-Load-Check.html"))
    options = parser.parse_args()
    if not 1 <= options.seconds <= 120:
        parser.error("Choose a duration between 1 and 120 seconds.")
    print("Reading local coordinator state only…", flush=True)
    try:
        save(options.output, render(*sample(ROOT, options.seconds, options.show_ids)))
    except FileExistsError:
        parser.error("Report already exists. Choose a new filename with --output.")
    print("Saved", options.output)
