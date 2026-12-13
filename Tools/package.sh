#!/bin/bash
# Run only on a clean checkout of the release tag. Signing credentials stay off CI.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$1" == "v$version" ]]
test -z "$(git status --porcelain)"
prefix="Hot-Load-$version"
out="$PWD/build/release"
mkdir -p build
mkdir "$out"
python3 - "$prefix" <<'PY'
from pathlib import Path
import re
import sys
prefix = sys.argv[1]
rows = Path("Docs/SignedDownloads.sha256").read_text().splitlines()
expected = {prefix + "-macOS-arm64.zip"}
if len(rows) != 1 or not all(re.fullmatch(r"[0-9a-f]{64}  [a-zA-Z0-9.-]+", line) for line in rows):
    sys.exit("Expected one signed archive digest")
if {line[66:] for line in rows} != expected:
    sys.exit("Signed archive names or version mismatch")
PY
git archive --format=zip --prefix="$prefix/" -o "$out/$prefix-source.zip" HEAD
cp Docs/SignedDownloads.sha256 "$out/$prefix-SHA256SUMS.txt"
(cd "$out" && shasum -a 256 "$prefix-source.zip" >> "$prefix-SHA256SUMS.txt")
