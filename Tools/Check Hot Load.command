#!/bin/bash
set -eu
cd "$(dirname "$0")"
report="$HOME/Hot-Load-Check-$(date +%Y%m%d-%H%M%S).html"
echo "Keep your workloads running for the next 15 seconds."
python3 -I -B doctor.py --seconds 15 --output "$report"
open "$report"
