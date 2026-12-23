#!/bin/bash
# Photographs build/Sidelong.app with made-up data into docs/images/dashboard.png. Only runs on a GitHub Actions
# runner, because it fills the home folder with that data (see demo_data.py).
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo "Only runs on a GitHub Actions runner: it overwrites files in ~." >&2; exit 1; }

tmp=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
defaults write -g AppleInterfaceStyle Dark

clang -fobjc-arc -framework Foundation -framework CoreGraphics scripts/screenshots/virtual-display.m -o "$tmp/virtual-display"
"$tmp/virtual-display" > "$tmp/display-id" &
sleep 5
[[ -s "$tmp/display-id" ]]

python3 scripts/screenshots/demo_data.py /opt/homebrew/bin/m1ddc
open build/Sidelong.app
sleep 30
system_profiler SPDisplaysDataType
screencapture -x -D 2 docs/images/dashboard.png
# Only the part with content: the rest of the screen is empty.
sips -c 2000 1080 --cropOffset 0 0 docs/images/dashboard.png
sips -g pixelWidth -g pixelHeight docs/images/dashboard.png
