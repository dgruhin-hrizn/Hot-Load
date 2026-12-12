"""Validate the selected variant against source and, optionally, a pinned signing identity."""
import argparse
import hashlib
import plistlib
import subprocess
import sys
import tempfile
import re
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("app", type=Path, nargs="?", default=Path("build/Hot Load.app"))
parser.add_argument("--with-fan-boost", action="store_true")
parser.add_argument("--developer-id", help="Expected Developer ID Application leaf SHA-1 fingerprint")
parser.add_argument("--notarized", action="store_true", help="Require stapled ticket and Gatekeeper approval")
args = parser.parse_args()
if args.notarized and not args.developer_id:
    parser.error("--notarized requires --developer-id")
if args.developer_id is not None and not re.fullmatch("[0-9a-fA-F]{40}", args.developer_id):
    parser.error("Expected a 40-digit certificate fingerprint")
app = args.app
if app.is_symlink() or any(p.is_symlink() for p in app.rglob("*")):
    sys.exit("Unexpected link inside app")
contents = app / "Contents"
expected = {"Info.plist", "_CodeSignature/CodeResources", "MacOS/GPUCoordinator",
            "Resources/AppIcon.icns"}
resources = ["Docs/Adapters.md", "LICENSE", "Guide.txt", "PRIVACY.md", "SECURITY.md", "Registry/engines.json",
             "Adapters/fleet.py", "Adapters/hotload.py", "Adapters/gpucoord.py", "Adapters/lms_watch.py", "Adapters/mlx_stream.py", "Adapters/relay.py"]
for path in resources:
    source = Path(path)
    name = "Resources/" + (path if path.startswith("Adapters/") else source.name)
    expected.add(name)
    if (contents/name).read_bytes() != source.read_bytes():
        sys.exit(f"Resource differs from source: {path}")
helper = contents / "MacOS/GPUFanBoost"
if args.with_fan_boost:
    expected.add("MacOS/GPUFanBoost")
if args.notarized and (contents / "CodeResources").is_file():
    expected.add("CodeResources")  # Ticket validated by stapler below.
actual = {str(p.relative_to(contents)) for p in contents.rglob("*") if p.is_file()}
if actual != expected or set(app.iterdir()) != {contents}:
    sys.exit(f"Unexpected bundle layout: {actual ^ expected}")
binary = contents / "MacOS/GPUCoordinator"
data = binary.read_bytes()
if b"/Users/" in data:
    sys.exit("Unexpected local home path")
if args.with_fan_boost:
    helper_data = helper.read_bytes()
    if b"/Users/" in helper_data or hashlib.sha256(helper_data).hexdigest().encode() not in data:
        sys.exit("Fan helper path or pinned digest check failed")
    if b"/usr/bin/osascript" not in data:
        sys.exit("Missing fan authorization path")
elif any(m in data for m in (b"/usr/bin/osascript", b"with administrator privileges", b"GPUFanBoost")):
    sys.exit("Unexpected elevation code in standard executable")
if plistlib.loads((contents/"Info.plist").read_bytes()) != plistlib.loads(Path("Info.plist").read_bytes()):
    sys.exit("Unexpected bundle metadata")
def check_code(target, executable, identifier):
    if subprocess.check_output(["lipo", "-archs", executable]).strip() != b"arm64":
        sys.exit("Unexpected architecture")
    subprocess.run(["codesign", "--verify", "--strict", "--deep", target], check=True)
    info = subprocess.check_output(["codesign", "-dvvv", target], stderr=subprocess.STDOUT, text=True)
    if "Identifier=" + identifier not in info.splitlines():
        sys.exit("Unexpected signing identifier")
    if args.developer_id:
        requirement = 'anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
        subprocess.run(["codesign", "--verify", "-R=" + requirement, target], check=True)
        if not all(k in info for k in ("Authority=Developer ID Application:", "Timestamp=", "runtime")):
            sys.exit("Expected timestamped Developer ID signature with hardened runtime")
        with tempfile.TemporaryDirectory() as d:
            prefix = str(Path(d) / "cert")
            subprocess.run(["codesign", "-d", "--extract-certificates=" + prefix, target],
                           check=True, stderr=subprocess.DEVNULL)
            cert = Path(prefix + "0").read_bytes()
            if hashlib.sha1(cert).hexdigest() != args.developer_id.lower():
                sys.exit("Code signer differs from expected identity")

check_code(app, binary, "local.gpucoordinator.app")
if args.with_fan_boost:
    check_code(helper, helper, "local.gpucoordinator.boost")
if args.notarized:
    subprocess.run(["xcrun", "stapler", "validate", app], check=True)
    subprocess.run(["spctl", "--assess", "--type", "execute", "--verbose=2", app], check=True)
print("PASS", "fan-enabled" if args.with_fan_boost else "standard",
      "bundle inventory, resources, metadata, architecture and signature")
print("Executable SHA-256", hashlib.sha256(data).hexdigest())
