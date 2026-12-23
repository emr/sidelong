#!/usr/bin/env python3
"""KVM follow, Linux half: the PC's side of "the monitor follows the keyboards, the mouse follows the monitor".

Runs on the PC's Linux as a systemd user service (see install.sh). The Mac's half is Sidelong's Displays module. The
monitor, keyboard and mouse are named in ~/.config/kvm-follow/config.json (see docs/shared-monitor.md; the template is
examples/kvm-follow.json). The rules this half covers:
  - a key on the travelling keyboard while it's wired to this PC by USB -> monitor to the PC
  - that keyboard connecting to this PC over Bluetooth                  -> monitor to the PC
  - while the mouse is connected here, the monitor going to the Mac     -> mouse to the Mac
The Mac moves the monitor back itself (a key on its own keyboard, the travelling one connecting there, its dashboard).
This side never moves the monitor to the Mac.

Speed: the Mac keeps a TCP connection to this watcher (port 24810; the Mac connects out, so it needs no
firewall rule). Each side says "monitor pc" / "monitor mac" the moment it decides to take the monitor,
and the side holding the mouse sends it at once, so the mouse moves together with the picture. Reading the monitor
(4 times a second while the mouse is here) is the fallback when the link is down. Lines: Mac -> PC "hello mac",
"monitor mac"; PC -> Mac "hello linux", "monitor pc". Nothing on the link can do more than that.

Needs: python3 (standard library only), ddcutil (only to find the monitor's I2C bus once, and as a fallback), read
access to the wired keyboard's /dev/input/event* and the mouse's /dev/hidraw* (install.sh adds udev rules giving the
logged-in user access to just those), access to the monitor's /dev/i2c-*, and TCP port 24810 open to the LAN.

Manual checks (results also go to the log):
  kvm-follow.py --probe          read-only: devices found, monitor input, mouse HID++ info
  kvm-follow.py --monitor pc|mac switch the monitor
  kvm-follow.py --mouse-to-mac   send the mouse to the Mac
"""
import fcntl
import glob
import json
import os
import select
import socket
import struct
import subprocess
import sys
import time

CONFIG = os.path.expanduser("~/.config/kvm-follow/config.json")


def load_config():
    try:
        with open(CONFIG) as f:
            c = json.load(f)
        reads = c.get("pcInputReads", c["pcInput"])
        return {
            "monitor": c["monitor"],
            "mac": int(c["macInput"]), "mac_reads": int(c.get("macInputReads", c["macInput"])),
            "pc": int(c["pcInput"]), "pc_reads": (int(reads), int(c["pcInput"])),
            "keyboard_usb": tuple(c["keyboardUSB"].lower().split(":")) if c.get("keyboardUSB") else None,
            "keyboard_name": c.get("keyboardName"),
            "mouse": "0005:{:0>8}:{:0>8}".format(*c["mouse"].upper().split(":")) if c.get("mouse") else None,
            "mac_channel": int(c.get("mouseMacChannel", 1)),
        }
    except FileNotFoundError:
        sys.exit(f"{CONFIG} is missing: copy examples/kvm-follow.json there and edit it")
    except (KeyError, ValueError, IndexError, AttributeError) as e:
        sys.exit(f"{CONFIG} can't be used: {e!r}")


_config = load_config()
# Monitor: its model as ddcutil shows it, and its input select (VCP 0x60) codes. Some monitors report another code
# than the one written.
MONITOR_MODEL = _config["monitor"]
INPUT_MAC = _config["mac"]
INPUT_MAC_READS = _config["mac_reads"]
INPUT_PC_WRITE = _config["pc"]
INPUT_PC_READS = _config["pc_reads"]
# The travelling keyboard: vendor and product id on USB, and its name over Bluetooth.
KEYBOARD_USB = _config["keyboard_usb"]
KEYBOARD_NAME = _config["keyboard_name"]
# The Logitech mouse over Bluetooth LE; HID++ hosts count from 0, the channels printed on the mouse from 1.
MOUSE_HID_ID = _config["mouse"]
MAC_MOUSE_HOST = _config["mac_channel"] - 1

LINK_PORT = 24810
TICK = 0.25          # main loop: monitor read while the mouse is here, device rescans
LOG = os.path.expanduser("~/.local/state/kvm-follow/kvm-follow.log")
EV_KEY = 1
EVENT = struct.Struct("llHHi")   # struct input_event on 64-bit Linux


def log(msg):
    t = time.time()
    line = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(t)) + f".{int(t % 1 * 1000):03d} {msg}"
    print(line, flush=True)
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        if os.path.exists(LOG) and os.path.getsize(LOG) > 512 * 1024:
            os.replace(LOG, LOG + ".old")
        with open(LOG, "a") as f:
            f.write(line + "\n")
    except OSError:
        pass


def read(path):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return ""


# ---------------------------------------------------------------- devices

def keyboard_usb_events():
    """The wired keyboard's /dev/input/event* nodes (it has several: keys, media keys...)."""
    found = []
    for d in glob.glob("/sys/class/input/event*"):
        if read(f"{d}/device/id/bustype") == "0003" and \
                (read(f"{d}/device/id/vendor"), read(f"{d}/device/id/product")) == KEYBOARD_USB:
            found.append("/dev/input/" + os.path.basename(d))
    return sorted(found)


def keyboard_bluetooth_connected():
    return KEYBOARD_NAME is not None and any(
               read(f"{d}/id/bustype") == "0005" and KEYBOARD_NAME in read(f"{d}/name")
               for d in glob.glob("/sys/class/input/input*"))


def mouse_hidraw():
    """The mouse's hidraw node that carries HID++ (vendor usage page 0xFF43), or None if it isn't here."""
    if MOUSE_HID_ID is None:
        return None
    for d in glob.glob("/sys/class/hidraw/hidraw*"):
        if f"HID_ID={MOUSE_HID_ID}" not in read(f"{d}/device/uevent"):
            continue
        try:
            with open(f"{d}/device/report_descriptor", "rb") as f:
                if b"\x06\x43\xff" in f.read():
                    return "/dev/" + os.path.basename(d)
        except OSError:
            pass
    return None


# ---------------------------------------------------------------- monitor (DDC/CI)

class Monitor:
    """DDC/CI straight over /dev/i2c-N (tens of ms a read), with ddcutil to find the bus once and as a fallback.
    Replies are checksummed, so a read that comes back valid can be trusted without reading twice."""
    I2C_SLAVE = 0x0703
    DDC_ADDR = 0x37

    def __init__(self):
        self.bus = None
        self.raw = True

    def find_bus(self):
        if self.bus is None:
            out = subprocess.run(["ddcutil", "detect", "--brief"], capture_output=True, text=True,
                                 timeout=15).stdout
            for block in out.split("\n\n"):
                if MONITOR_MODEL in block:
                    for line in block.splitlines():
                        if "/dev/i2c-" in line:
                            self.bus = line.split("/dev/i2c-")[1].split()[0]
            if self.bus is None:
                raise RuntimeError(f"{MONITOR_MODEL} not found by ddcutil detect")
            log(f"monitor {MONITOR_MODEL} on /dev/i2c-{self.bus}")
        return self.bus

    def _i2c(self):
        fd = os.open(f"/dev/i2c-{self.find_bus()}", os.O_RDWR)
        fcntl.ioctl(fd, self.I2C_SLAVE, self.DDC_ADDR)
        return fd

    @staticmethod
    def _packet(payload):
        body = bytes([0x51, 0x80 | len(payload)]) + bytes(payload)
        chk = 0x6E
        for b in body:
            chk ^= b
        return body + bytes([chk])

    def input(self):
        """VCP 0x60 as the monitor reports it, or None if it didn't answer (validly)."""
        if self.raw:
            try:
                fd = self._i2c()
                try:
                    os.write(fd, self._packet([0x01, 0x60]))
                    time.sleep(0.04)
                    r = os.read(fd, 11)
                finally:
                    os.close(fd)
                # 6E 88 02 <result> 60 <type> <max hi> <max lo> <cur hi> <cur lo> <chk>, chk over 0x50 ^ bytes.
                chk = 0x50
                for b in r[:10]:
                    chk ^= b
                if len(r) == 11 and r[1] == 0x88 and r[2] == 0x02 and r[3] == 0 and r[4] == 0x60 and chk == r[10]:
                    return r[8] << 8 | r[9]
                return None
            except OSError as e:
                log(f"monitor: raw I2C read failed ({e}); using ddcutil from now on")
                self.raw = False
        try:
            out = subprocess.run(["ddcutil", "--bus", self.find_bus(), "getvcp", "60", "--brief"],
                                 capture_output=True, text=True, timeout=5).stdout.split()   # "VCP 60 SNC x0f"
            return int(out[-1].lstrip("x"), 16) if len(out) >= 4 and out[-1].startswith("x") else None
        except (OSError, RuntimeError, subprocess.SubprocessError, ValueError):
            return None

    def set(self, code, why):
        log(f"{why} -> monitor input {code}")
        for attempt in range(3):   # this monitor drops some DDC writes; repeating a set is harmless
            try:
                if self.raw:
                    fd = self._i2c()
                    try:
                        os.write(fd, self._packet([0x03, 0x60, code >> 8, code & 0xFF]))
                    finally:
                        os.close(fd)
                else:
                    subprocess.run(["ddcutil", "--bus", self.find_bus(), "--noverify", "setvcp", "60", str(code)],
                                   capture_output=True, timeout=5)
            except OSError as e:
                if self.raw:
                    log(f"monitor: raw I2C write failed ({e}); using ddcutil from now on")
                    self.raw = False
            except (RuntimeError, subprocess.SubprocessError) as e:
                log(f"monitor: {e}")
            if attempt < 2:
                time.sleep(0.05)


# ---------------------------------------------------------------- mouse (HID++ 2.0 over hidraw)

class HidPP:
    """20-byte long reports (ID 0x11, device index 0xFF). CHANGE_HOST is feature 0x1814. After
    setCurrentHost the handle stays open and is read for a moment: closing it straight after the write can drop the
    report."""

    def __init__(self, path):
        self.fd = os.open(path, os.O_RDWR | os.O_NONBLOCK)

    def close(self):
        os.close(self.fd)

    def send(self, body):
        report = bytes([0x11, 0xFF] + body)
        os.write(self.fd, report + bytes(20 - len(report)))

    def request(self, body, timeout=0.5):
        self.send(body)
        end = time.monotonic() + timeout
        while (left := end - time.monotonic()) > 0:
            if not select.select([self.fd], [], [], left)[0]:
                break
            r = os.read(self.fd, 64)
            if len(r) >= 6 and r[0] == 0x11 and r[1] == 0xFF:
                if r[2] == body[0] and r[3] == body[1]:
                    return r
                if r[2] == 0xFF and r[3] == body[0]:
                    return None   # HID++ error
        return None

    def drain(self, seconds):
        end = time.monotonic() + seconds
        while (left := end - time.monotonic()) > 0:
            if select.select([self.fd], [], [], left)[0]:
                os.read(self.fd, 64)


_change_host_index = None


def mouse_to(host, why):
    """Sends the mouse to `host` at once (one write once the feature index is known), then checks it left."""
    global _change_host_index
    path = mouse_hidraw()
    if not path:
        return False
    try:
        dev = HidPP(path)
    except OSError as e:
        log(f"{why}: can't open {path}: {e}")
        return False
    try:
        if _change_host_index is None:
            root = dev.request([0x00, 0x0A, 0x18, 0x14])
            if not root or root[4] == 0:
                log(f"{why}: mouse didn't answer HID++")
                return False
            _change_host_index = root[4]
        for attempt in range(1, 4):
            dev.send([_change_host_index, 0x1A, host])
            log(f"{why} -> mouse to host {host}" + (f" (attempt {attempt})" if attempt > 1 else ""))
            try:
                dev.drain(0.3)
                if not dev.request([_change_host_index, 0x0A], timeout=0.3):
                    return True   # stopped answering: it left
            except OSError:
                return True   # device gone: it left
        log("mouse did NOT move")
        return False
    finally:
        try:
            dev.close()
        except OSError:
            pass


# ---------------------------------------------------------------- link to the Mac

class Link:
    def __init__(self):
        self.server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.server.bind(("0.0.0.0", LINK_PORT))
        self.server.listen(4)
        self.server.setblocking(False)
        self.clients = {}   # socket -> pending bytes

    def fds(self):
        return [self.server, *self.clients]

    def handle(self, sock):
        """A readable socket: returns the complete lines received."""
        if sock is self.server:
            try:
                c, addr = self.server.accept()
            except OSError:
                return []
            c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            c.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
            self.clients[c] = b""
            log(f"link: {addr[0]} connected")
            self._send(c, "hello linux")
            return []
        try:
            data = sock.recv(4096)
        except OSError:
            data = b""
        if not data:
            self._drop(sock)
            return []
        buf = self.clients[sock] + data
        *lines, rest = buf.split(b"\n")
        self.clients[sock] = rest[-4096:]
        return [line.decode(errors="replace").strip() for line in lines]

    def broadcast(self, line):
        for c in list(self.clients):
            self._send(c, line)

    def _send(self, c, line):
        try:
            c.sendall((line + "\n").encode())
        except OSError:
            self._drop(c)

    def _drop(self, c):
        if self.clients.pop(c, None) is not None:
            log("link: Mac disconnected")
        try:
            c.close()
        except OSError:
            pass


# ---------------------------------------------------------------- watcher

def run():
    log("started")
    monitor = Monitor()
    link = Link()
    keyboards = {}            # path -> fd of the wired keyboard's event nodes (-1: not readable)
    keyboard_bt = keyboard_bluetooth_connected()
    last_key_switch = 0.0
    last_mouse_send = 0.0
    last_tick = time.monotonic()
    wall = time.time()
    quiet_until = 0.0
    log(f"keyboard: {'wired' if keyboard_usb_events() else 'Bluetooth' if keyboard_bt else 'not here'}; "
        f"mouse: {'here' if mouse_hidraw() else 'not here'}; link on port {LINK_PORT}")

    def take_monitor(why):
        link.broadcast("monitor pc")   # the Mac sends the mouse now, while the picture switches
        monitor.set(INPUT_PC_WRITE, why)

    def mouse_to_mac(why):
        nonlocal last_mouse_send
        last_mouse_send = time.monotonic()
        mouse_to(MAC_MOUSE_HOST, why)

    while True:
        try:
            # Resumed from suspend (the wall clock jumped): let devices settle before reacting.
            now_wall = time.time()
            if now_wall - wall > 5 + (time.monotonic() - last_tick):
                quiet_until = time.monotonic() + 30
                log("resumed: ignoring device changes for 30 s")
            wall, last_tick = now_wall, time.monotonic()

            # Wired keyboard nodes come and go with the cable.
            paths = set(keyboard_usb_events())
            for p in set(keyboards) - paths:
                fd = keyboards.pop(p)
                if fd >= 0:
                    os.close(fd)
            for p in paths - set(keyboards):
                try:
                    keyboards[p] = os.open(p, os.O_RDONLY | os.O_NONBLOCK)
                    log(f"keyboard is on its cable: watching {p}")
                except OSError as e:
                    log(f"keyboard is on its cable, but {p} can't be read: {e}")
                    keyboards[p] = -1

            # The keyboard over Bluetooth: only connecting counts (a disconnect may just be it sleeping).
            bt = keyboard_bluetooth_connected()
            if bt != keyboard_bt:
                keyboard_bt = bt
                log(f"keyboard {'connected' if bt else 'disconnected'} over Bluetooth")
                if bt and time.monotonic() > quiet_until:
                    take_monitor("keyboard connected here")

            # Fallback for when the link is down: while the mouse is here, a monitor on the Mac sends it there.
            if mouse_hidraw() and time.monotonic() - last_mouse_send > 3 and monitor.input() == INPUT_MAC_READS:
                mouse_to_mac("monitor is on the Mac")

            # Wait for keys on the wired keyboard and lines from the Mac, up to one tick.
            key_fds = [fd for fd in keyboards.values() if fd >= 0]
            ready = select.select(key_fds + link.fds(), [], [], TICK)[0]
            pressed = False
            for r in ready:
                if isinstance(r, socket.socket):
                    for line in link.handle(r):
                        if line == "monitor mac" and mouse_hidraw():
                            mouse_to_mac("Mac took the monitor")
                    continue
                try:
                    data = os.read(r, EVENT.size * 64)
                except OSError:
                    continue
                for i in range(0, len(data) - EVENT.size + 1, EVENT.size):
                    _, _, etype, _, value = EVENT.unpack_from(data, i)
                    pressed |= etype == EV_KEY and value == 1
            if pressed and time.monotonic() - last_key_switch > 0.5:
                current = monitor.input()
                if current not in INPUT_PC_READS:
                    last_key_switch = time.monotonic()
                    take_monitor(f"key on the wired keyboard (monitor read {current})")
        except Exception as e:   # a device vanishing mid-read and the like: log it and carry on
            log(f"error: {e!r}")
            time.sleep(1)


def probe():
    monitor = Monitor()
    log(f"probe: keyboard wired nodes {keyboard_usb_events()}, keyboard Bluetooth {keyboard_bluetooth_connected()}, "
        f"mouse {mouse_hidraw()}")
    t = time.monotonic()
    value = monitor.input()
    log(f"probe: monitor input {value} ({'raw I2C' if monitor.raw else 'ddcutil'}, "
        f"{(time.monotonic() - t) * 1000:.0f} ms)")
    path = mouse_hidraw()
    if path:
        dev = HidPP(path)
        try:
            root = dev.request([0x00, 0x0A, 0x18, 0x14])
            info = dev.request([root[4], 0x0A]) if root and root[4] else None
            log(f"probe: mouse CHANGE_HOST index {root[4] if root else None}, "
                f"hosts/current {(info[4], info[5]) if info else None}")
        finally:
            dev.close()


if __name__ == "__main__":
    args = sys.argv[1:]
    if args == ["--probe"]:
        probe()
    elif args[:1] == ["--monitor"] and len(args) == 2 and args[1] in ("pc", "mac"):
        Monitor().set(INPUT_PC_WRITE if args[1] == "pc" else INPUT_MAC, "manual")
    elif args == ["--mouse-to-mac"]:
        mouse_to(MAC_MOUSE_HOST, "manual")
    elif not args:
        run()
    else:
        sys.exit(__doc__)
