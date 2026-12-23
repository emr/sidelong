#!/bin/sh
# Switches the shared monitor back to the Mac over DDC/CI. Run on the Linux PC:
#   ./switch-to-mac.sh "<monitor model>" <input code>     e.g. ./switch-to-mac.sh "DELL U2723QE" 17
# `ddcutil detect` shows the model and `ddcutil capabilities` the input codes (feature 60).
# Needs ddcutil (e.g. `sudo apt install ddcutil`) and access to /dev/i2c-* (the i2c group, or sudo).
[ $# -eq 2 ] || { sed -n '2,5s/^# //p' "$0" >&2; exit 1; }
# Some monitors drop DDC commands, so it's sent a few times.
for _ in 1 2 3 4 5 6; do
  ddcutil --model "$1" --noverify setvcp 60 "$2"; sleep 0.15
done
