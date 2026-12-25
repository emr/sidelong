#!/bin/bash
# Temporary: more pictures to look at while the design changes. $1 is the prefix.
set -uo pipefail
D=io.github.emr.sidelong; out=docs/images/temp; mkdir -p $out; rm -f $out/$1-*
defaults export $D /tmp/before.plist
dark() { osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $1"; }
shot() { open build/Sidelong.app; sleep 20; screencapture -x -D "$2" "$out/$1.png"; pkill -x Sidelong; sleep 2; }
first() { defaults delete $D; defaults import $D /tmp/before.plist; defaults delete $D app.windowFrame; defaults delete $D app.fullScreen; }
cp docs/images/dashboard-light.png "$out/$1-edge-light.png"; cp docs/images/dashboard.png "$out/$1-edge-dark.png"
clang -fobjc-arc -framework Foundation -framework CoreGraphics scripts/screenshots/virtual-display.m -o /tmp/virtual-display
/tmp/virtual-display > /tmp/display-id & vd=$!; sleep 5
first; defaults write $D app.uiScale -float 1.8; dark true; shot "$1-edge-zoomed-dark" 2
first; defaults write $D app.uiScale -float 1.8; dark false; shot "$1-edge-zoomed-light" 2
kill $vd
defaults write $D app.sidePanel -bool true; defaults write $D app.sidePanelPinned -bool true
defaults write $D app.uiScale -float 1.0; defaults write $D displays.showLevels -bool true
shot "$1-panel-light" 1; dark true; shot "$1-panel-dark" 1
# A window on the main display: scrolled, then clicked beside the buttons, where rows are hidden, and on a row.
cat > /tmp/ev.swift <<'S'
import CoreGraphics
import Foundation
let a = CommandLine.arguments, p = CGPoint(x: Double(a[2])!, y: Double(a[3])!)
CGWarpMouseCursorPosition(p); usleep(300_000)
if a[1] == "scroll" {
    for _ in 0..<Int(a[4])! { CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -10, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap); usleep(20_000) }
} else {
    for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap); usleep(80_000) }
}
S
swiftc /tmp/ev.swift -o /tmp/ev
dark false; first
defaults write $D app.uiScale -float 1.0; defaults write $D app.sidePanel -bool false
defaults write $D app.windowFrame -string "{{100, 60}, {540, 660}}"; defaults write $D app.fullScreen -bool false
open build/Sidelong.app; sleep 20
pic() { sleep 2; screencapture -x -D 1 "$out/$1.png"; }
/tmp/ev scroll 400 400 10; /tmp/ev click 362 104; /tmp/ev click 362 104; sleep 1; pic "$1-window-1-scrolled"
/tmp/ev click 480 112; pic "$1-window-2-clicked-top"
/tmp/ev click 480 683; pic "$1-window-3-clicked-below-dock"
/tmp/ev click 480 300; pic "$1-window-4-clicked-row"
open -a Finder; sleep 1; pic "$1-window-5-behind-light"; dark true; sleep 3; pic "$1-window-6-behind-dark"
pkill -x Sidelong
for f in $out/$1-*.png; do sips -Z 2000 "$f" >/dev/null; done
exit 0
