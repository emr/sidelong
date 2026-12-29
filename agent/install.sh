#!/bin/sh
# Makes this Linux computer part of a Sidelong workspace:
#   curl -fL https://github.com/emr/sidelong/raw/main/agent/install.sh | sh -s -- 192.168.1.20
# with your Mac's address, as Sidelong shows it. Without one it looks for the Mac. To remove it again, put --uninstall there.
#
# It installs one program and a service that runs it as you. It asks for sudo, because switching a monitor and a mouse needs
# access to their devices: only the service gets it, not every program you run.
set -eu

BIN=/usr/local/bin/sidelong-agent
UNIT=/etc/systemd/system/sidelong-agent.service
RULES=/etc/udev/rules.d/70-sidelong-agent.rules

main() {
  [ "$(uname -s)" = Linux ] || { echo "This is for Linux. On Windows, use install.ps1." >&2; exit 1; }
  [ "$(id -u)" != 0 ] || { echo "Run this as yourself, not as root: it asks for sudo when it needs it." >&2; exit 1; }
  command -v systemctl >/dev/null || { echo "This needs systemd." >&2; exit 1; }

  if [ "${1:-}" = --uninstall ]; then
    sudo systemctl disable --now sidelong-agent.service 2>/dev/null || true
    firewall delete remove >/dev/null 2>&1
    sudo rm -f "$UNIT" "$RULES" "$BIN"
    sudo systemctl daemon-reload
    rm -rf "${XDG_CONFIG_HOME:-$HOME/.config}/sidelong-agent"
    echo "Removed."
    exit 0
  fi

  case "$(uname -m)" in
    x86_64) arch=amd64 ;;
    aarch64|arm64) arch=arm64 ;;
    *) echo "There's no agent for $(uname -m) yet." >&2; exit 1 ;;
  esac
  dir=$(mktemp -d)
  trap 'rm -rf "$dir"' EXIT
  if [ -n "${SIDELONG_AGENT:-}" ]; then
    cp "$SIDELONG_AGENT" "$dir/agent"     # one you built yourself
  else
    curl -fL --proto '=https' -o "$dir/agent" \
      "https://github.com/emr/sidelong/releases/latest/download/sidelong-agent-linux-$arch"
  fi
  sudo install -m 755 "$dir/agent" "$BIN"

  # Devices: monitors (I2C), Logitech devices over Bluetooth, Logitech's receivers, and key presses, which are only read for a
  # keyboard that you choose in Sidelong.
  sudo groupadd -rf i2c
  sudo groupadd -rf sidelong-agent
  sudo modprobe i2c-dev || true
  echo i2c-dev | sudo tee /etc/modules-load.d/i2c-dev.conf >/dev/null
  sudo tee "$RULES" >/dev/null <<'RULE'
# Sidelong's agent (https://github.com/emr/sidelong): access for its service only.
SUBSYSTEM=="i2c-dev", GROUP="i2c", MODE="0660"
SUBSYSTEM=="hidraw", KERNELS=="0005:046D:*", GROUP="sidelong-agent", MODE="0660"
SUBSYSTEM=="hidraw", KERNELS=="0003:046D:C5*", GROUP="sidelong-agent", MODE="0660"
RULE
  sudo udevadm control --reload-rules
  sudo udevadm trigger --subsystem-match=hidraw --subsystem-match=i2c-dev
  sudo udevadm settle || true

  environment=
  if [ -n "${XDG_CONFIG_HOME:-}" ]; then environment="Environment=\"XDG_CONFIG_HOME=$XDG_CONFIG_HOME\""; fi
  sudo tee "$UNIT" >/dev/null <<SERVICE
[Unit]
Description=Sidelong agent: makes this computer part of a Sidelong workspace
After=network-online.target
Wants=network-online.target

[Service]
User=$(id -un)
SupplementaryGroups=i2c input sidelong-agent
$environment
ExecStart=$BIN run
Restart=always
RestartSec=5
NoNewPrivileges=yes
ProtectSystem=full

[Install]
WantedBy=multi-user.target
SERVICE
  sudo systemctl daemon-reload
  sudo systemctl enable sidelong-agent.service

  code=0
  "$BIN" join "$@" || code=$?
  if [ $code = 3 ]; then
    # The Mac's firewall lets nothing in, so the Mac connects to this computer. Its own firewall has to let it.
    firewall "" add
    sudo systemctl stop sidelong-agent.service      # one from before has the port
    code=0
    "$BIN" join --wait || code=$?
  fi
  sudo systemctl restart sidelong-agent.service
  if [ $code != 0 ]; then
    echo "Open the workspace setup in Sidelong, then run this command again as it shows it." >&2
    exit 1
  fi
  # The service that Sidelong's older companion used does the same job.
  systemctl --user disable --now kvm-follow.service 2>/dev/null || true
  echo "It runs in the background from now on. See what it does: journalctl -u sidelong-agent"
  echo "To remove it again: curl -fL https://github.com/emr/sidelong/raw/main/agent/install.sh | sh -s -- --uninstall"
}

# Opens the agent's port in this computer's firewall ("" add), or closes it again (delete remove).
firewall() {
  if command -v ufw >/dev/null && sudo env LC_ALL=C LANGUAGE=C ufw status | grep -q '^Status: active'; then
    sudo ufw $1 allow 24812/tcp || true
  fi
  if command -v firewall-cmd >/dev/null && sudo firewall-cmd --state >/dev/null 2>&1; then
    sudo firewall-cmd --permanent "--$2-port=24812/tcp" && sudo firewall-cmd --reload || true
  fi
}

# The whole script has arrived before anything runs.
main "$@"
