#!/bin/sh
# Installs kvm-follow (the Linux half of "monitor follows the keyboards, mouse follows the monitor") on the PC's
# Linux, for the user running this. First copy examples/kvm-follow.json to ~/.config/kvm-follow/config.json and put
# in your own monitor, keyboard and mouse (see docs/shared-monitor.md). Then run from this folder: ./install.sh
# Asks for sudo once, for: ddcutil, the i2c-dev module, and udev rules giving the logged-in user access to
# just that keyboard's key events and that mouse's HID++ channel (not every input device).
set -eu
cd "$(dirname "$0")"

CONFIG="$HOME/.config/kvm-follow/config.json"
if [ ! -f "$CONFIG" ]; then
  echo "Copy ../../examples/kvm-follow.json to $CONFIG and edit it for your devices, then run this again." >&2
  exit 1
fi
# The udev rules for the devices in the config; ids are checked to be plain hex before they go into a root-owned file.
RULES=$(python3 - "$CONFIG" <<'PY'
import json, re, sys
config = json.load(open(sys.argv[1]))
def ids(key):
    value = config.get(key)
    if not value: return None
    if not re.fullmatch(r"[0-9a-fA-F]{4}:[0-9a-fA-F]{4}", value): sys.exit(f'"{key}" must look like "046d:b034"')
    return value.split(":")
print("# kvm-follow (Sidelong's companions/linux): the travelling keyboard on USB and the mouse over Bluetooth.")
if k := ids("keyboardUSB"):
    print(f'SUBSYSTEM=="input", KERNEL=="event*", ATTRS{{idVendor}}=="{k[0].lower()}", ATTRS{{idProduct}}=="{k[1].lower()}", TAG+="uaccess"')
if m := ids("mouse"):
    print(f'SUBSYSTEM=="hidraw", KERNELS=="0005:{m[0].upper()}:{m[1].upper()}.*", TAG+="uaccess"')
PY
)

# 1. ddcutil (reads and switches the monitor's input over DDC/CI).
if ! command -v ddcutil >/dev/null; then
  if command -v apt-get >/dev/null; then sudo apt-get install -y ddcutil
  elif command -v dnf >/dev/null; then sudo dnf install -y ddcutil
  elif command -v pacman >/dev/null; then sudo pacman -S --needed --noconfirm ddcutil
  elif command -v zypper >/dev/null; then sudo zypper install -y ddcutil
  else echo "Install ddcutil with your package manager, then run this again." >&2; exit 1
  fi
fi

# 2. I2C access for ddcutil: load i2c-dev now and at boot; newer ddcutil packages also ship a udev rule that
#    gives the logged-in user access to monitors. Older ones need the i2c group (takes effect at next login).
sudo modprobe i2c-dev
echo i2c-dev | sudo tee /etc/modules-load.d/i2c-dev.conf >/dev/null
if getent group i2c >/dev/null && ! id -nG | grep -qw i2c; then sudo usermod -aG i2c "$USER"; fi

# 3. udev: the logged-in user may read the keyboard's events and talk to the mouse's hidraw.
printf '%s\n' "$RULES" | sudo tee /etc/udev/rules.d/70-kvm-follow.rules >/dev/null
sudo udevadm control --reload-rules
# Re-triggering i2c-dev gives /dev/i2c-* the user's ACL now (Ubuntu: root 0600 until then), so no re-login is needed.
sudo udevadm trigger --subsystem-match=input --subsystem-match=hidraw --subsystem-match=i2c-dev
sudo udevadm settle

# 4. The Mac connects to the watcher on TCP 24810 for instant hand-offs: open it if a firewall is on.
if command -v ufw >/dev/null && sudo ufw status | grep -q "Status: active"; then sudo ufw allow 24810/tcp
elif command -v firewall-cmd >/dev/null && sudo firewall-cmd --state >/dev/null 2>&1; then
  sudo firewall-cmd --permanent --add-port=24810/tcp && sudo firewall-cmd --reload
fi

# 5. The watcher, as a systemd user service that starts at login.
mkdir -p ~/.local/share/kvm-follow ~/.config/systemd/user
install -m 755 kvm-follow.py ~/.local/share/kvm-follow/kvm-follow.py
cat > ~/.config/systemd/user/kvm-follow.service <<'UNIT'
[Unit]
Description=KVM follow: monitor follows the keyboards, mouse follows the monitor

[Service]
ExecStart=/usr/bin/env python3 %h/.local/share/kvm-follow/kvm-follow.py
Restart=always
RestartSec=3

[Install]
WantedBy=default.target
UNIT
systemctl --user daemon-reload
systemctl --user enable --now kvm-follow.service
systemctl --user restart kvm-follow.service

echo
echo "Installed. Log: ~/.local/state/kvm-follow/kvm-follow.log"
echo "Check it: ~/.local/share/kvm-follow/kvm-follow.py --probe"
