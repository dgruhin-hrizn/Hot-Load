#!/bin/bash
# Inspect downloads against the matching checkout without running the apps.
set -euo pipefail
downloads=$(cd "$1" && pwd)
cd "$(dirname "$0")/.."
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)
prefix="Hot-Load-$version"
# Public fingerprint of the Developer ID Application leaf, not a secret.
identity=2FFD5095676CB42C7F3F703FF0FF5999B2857486
stage=$(mktemp -d)
trap 'rm -r -- "$stage"' EXIT
(cd "$downloads" && shasum -a 256 -c -) <Docs/SignedDownloads.sha256
name="$prefix-macOS-arm64.zip"
ditto -x -k "$downloads/$name" "$stage"
python3 Tools/check_bundle.py --developer-id "$identity" --notarized "$stage/Hot Load.app"
