#!/bin/bash
# Temporary: more pictures to look at while the design changes. $1 is the prefix.
set -uo pipefail
D=io.github.emr.sidelong; out=docs/images/temp; mkdir -p $out
shot() { open build/Sidelong.app; sleep "${3:-20}"; screencapture -x -D "$2" "$out/$1.png"; pkill -x Sidelong; sleep 2; }
cp docs/images/dashboard-light.png "$out/$1-edge-light.png"; cp docs/images/dashboard.png "$out/$1-edge-dark.png"
defaults write $D app.sidePanel -bool true; defaults write $D app.sidePanelPinned -bool true
defaults write $D app.uiScale -float 1.0; defaults write $D displays.showLevels -bool true
defaults write -g AppleInterfaceStyle Dark; shot "$1-panel-dark" 1; cp /dev/null /tmp/x
defaults delete -g AppleInterfaceStyle; defaults write $D app.uiScale -float 1.3; shot "$1-panel-light" 1; 
defaults write $D app.uiScale -float 1.8; shot "$1-edge-zoomed" 2
for f in $out/$1-*.png; do sips -Z 2000 "$f" >/dev/null; done
exit 0
