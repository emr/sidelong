#!/bin/bash
# Photographs build/Sidelong.app with made-up data into docs/images: dashboard.png in dark, dashboard-light.png in light.
# Only runs on a GitHub Actions runner, because it fills the home folder with that data (see demo_data.py).
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo "Only runs on a GitHub Actions runner: it overwrites files in ~." >&2; exit 1; }

tmp=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT

clang -fobjc-arc -framework Foundation -framework CoreGraphics scripts/screenshots/virtual-display.m -o "$tmp/virtual-display"
"$tmp/virtual-display" > "$tmp/display-id" &
sleep 5
[[ -s "$tmp/display-id" ]]

python3 scripts/screenshots/demo_data.py /opt/homebrew/bin/m1ddc
system_profiler SPDisplaysDataType

photograph() {
  open build/Sidelong.app
  sleep 30
  screencapture -x -D 2 "$1"
  pkill -x Sidelong
  sips -g pixelWidth -g pixelHeight "$1"
}
defaults delete -g AppleInterfaceStyle 2>/dev/null || true
photograph docs/images/dashboard-light.png
defaults write -g AppleInterfaceStyle Dark
photograph docs/images/dashboard.png
