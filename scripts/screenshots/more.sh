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
for f in $out/$1-*.png; do sips -Z 2000 "$f" >/dev/null; done
exit 0
