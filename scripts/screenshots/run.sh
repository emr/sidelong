#!/bin/bash
# Builds Sidelong and photographs it with made-up data into docs/images: dashboard.png in dark and dashboard-light.png in light.
# Only runs on a GitHub Actions runner, because it fills the home folder with that data (see demo_data.py).
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo "Only runs on a GitHub Actions runner: it overwrites files in ~." >&2; exit 1; }

app=io.github.emr.sidelong
tmp=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT

# It's the afternoon in the pictures, whenever they're made: early in a day there's little to see of it.
hour=$((10#$(date -u +%H))); ahead=$((hour < 1 ? 14 : 15 - hour))
sudo ln -sf "/var/db/timezone/zoneinfo/Etc/GMT$(printf %+d $((-ahead)))" /etc/localtime
date

# Claude Projects come from the network, so this app reads made-up ones from files instead.
source=Sources/Sidelong/Modules/Runtimes/ClaudeProjectsClient.swift
sed -i '' 's|{ try await PrivateRequest.get(\$0, headers: \$1) }|{ url, _ in .init(status: 200, json: JSONFile.object(URL(fileURLWithPath: NSHomeDirectory() + "/claude-projects" + url.path.replacingOccurrences(of: "/threads", with: "").replacingOccurrences(of: "channels/", with: "channels-"))), retryAfter: nil) }|' "$source"
grep -q claude-projects "$source"
# No monitor there answers, so a made-up one does.
ddc=Sources/Sidelong/Modules/Displays/DDC.swift
sed -i '' 's|^    private static func link(to monitor: String) throws -> DDCLink {$|& if true { return MadeUpMonitor() }|' "$ddc"
grep -q "return MadeUpMonitor" "$ddc"
cat >> "$ddc" <<'SWIFT'
struct MadeUpMonitor: DDCLink {
    func ask(_ control: DDCControl, isCancelled: () -> Bool) -> DDCMessage.Answer? {
        .value(control == .input ? 17 : control == .brightness ? 70 : 60, maximum: 100)
    }
    func change(_ control: DDCControl, to value: Int) {}
}
SWIFT
./build.sh
git checkout -q -- "$source" "$ddc"
python3 scripts/screenshots/demo_data.py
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

# photograph <dark: true or false> <file>. Each time as at the first launch, when the window opens on the XENEON EDGE.
photograph() {
  osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $1"
  defaults delete "$app"
  defaults import "$app" "$tmp/settings.plist"
  open build/Sidelong.app
  sleep 30
  screencapture -x -D 2 "$2"
  pkill -x Sidelong
  sips -g pixelWidth -g pixelHeight "$2"
}
photograph false docs/images/dashboard-light.png
photograph true docs/images/dashboard.png
