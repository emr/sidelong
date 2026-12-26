#!/bin/bash
# Photographs build/Sidelong.app with made-up data into docs/images: dashboard.png in dark, dashboard-light.png in light,
# and the other two views.
# Only runs on a GitHub Actions runner, because it fills the home folder with that data (see demo_data.py).
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo "Only runs on a GitHub Actions runner: it overwrites files in ~." >&2; exit 1; }

app=io.github.emr.sidelong
tmp=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT

python3 scripts/screenshots/demo_data.py /opt/homebrew/bin/m1ddc
defaults export "$app" "$tmp/settings.plist"

# At its first launch macOS asks for a permission. That happens before there's a second display, so it isn't in the pictures.
open build/Sidelong.app
sleep 10
pkill -x Sidelong

clang -fobjc-arc -framework Foundation -framework CoreGraphics scripts/screenshots/virtual-display.m -o "$tmp/virtual-display"
"$tmp/virtual-display" > "$tmp/display-id" &
sleep 5
[[ -s "$tmp/display-id" ]]
system_profiler SPDisplaysDataType

# photograph <dark: true or false> <view> <file>. Each time as at the first launch, when the window opens on the XENEON EDGE.
photograph() {
  osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $1"
  defaults delete "$app"
  defaults import "$app" "$tmp/settings.plist"
  defaults write "$app" app.view "$2"
  open build/Sidelong.app
  sleep 30
  screencapture -x -D 2 "$3"
  pkill -x Sidelong
  sips -g pixelWidth -g pixelHeight "$3"
}
photograph false line docs/images/dashboard-light.png
photograph true line docs/images/dashboard.png
photograph true day docs/images/day.png
photograph true stack docs/images/stack.png
