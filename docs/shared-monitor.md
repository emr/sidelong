# Sharing a monitor with a PC (optional)

Sidelong can switch another monitor, one connected to both your Mac and a PC, from the XENEON EDGE. The monitor can also follow your keyboard, and a Logitech Easy-Switch mouse can follow the monitor. Without this setup, the Displays section only shows brightness and contrast.

## On the Mac

1. `brew install m1ddc`, or install [`betterdisplaycli`](https://github.com/waydabber/betterdisplaycli) if you already use BetterDisplay
2. Copy [`examples/displays.json`](../examples/displays.json) to `~/.config/sidelong/displays.json` and change it to your devices.
3. Restart Sidelong.

| Field | Needed | Meaning |
|---|---|---|
| `monitor` | yes | Name from `m1ddc display list`, or as BetterDisplay shows it |
| `macInput`, `pcInput` | yes | Input codes to select each computer. Commonly 15 and 16 for DisplayPort, 17 and 18 for HDMI, 27 for USB-C |
| `macInputReads`, `pcInputReads` | no | What the monitor reports (`m1ddc display 1 get input`), if it differs from the code you set |
| `pcHost` | no | The PC's IP address. Needed for the mouse to follow |
| `travellingKeyboard` | no | Part of the Bluetooth name of the keyboard you move between the computers |
| `macKeyboard` | no | Part of the Bluetooth name of a keyboard that stays with the Mac. Needs the Input Monitoring permission |
| `mouse` | no | Part of the name of a Logitech Easy-Switch mouse, such as `MX Master` |
| `mouseWindowsChannel`, `mouseLinuxChannel` | no | The mouse's channel (1 to 3) for each system on the PC |

Scripts can switch too: `open -g sidelong://displays/switch/pc` or `…/mac`.

## On a Linux PC

Copy [`examples/kvm-follow.json`](../examples/kvm-follow.json) to `~/.config/kvm-follow/config.json`, change it to your devices (`lsusb` and `ddcutil detect` show the ids and names), then run `companions/linux/install.sh`. The service listens on TCP port 24810, without a password, for the Mac. Only use it on a network you trust.

## On a Windows PC

There is no watcher for Windows here yet. `companions/windows/switch-to-mac.ps1` switches the monitor back to the Mac.
