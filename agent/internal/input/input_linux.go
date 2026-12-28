package input

import (
	"encoding/binary"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

var sysClass = "/sys/class"

const (
	busUSB       = 0x03
	busBluetooth = 0x05
)

func names(folder string) string {
	d, err := os.Open(folder)
	if err != nil {
		return ""
	}
	defer d.Close()
	all, _ := d.Readdirnames(-1)
	sort.Strings(all)
	return strings.Join(all, " ")
}

func fingerprint() string { return names(sysClass+"/input") + "|" + names(sysClass+"/hidraw") }

func text(path string) string { b, _ := os.ReadFile(path); return strings.TrimSpace(string(b)) }
func number(path string) int  { n, _ := strconv.ParseInt(text(path), 16, 32); return int(n) }

// has tells whether bit `n` is set in one of the kernel's capability lists: hexadecimal words, the last one lowest.
func has(list string, n int) bool {
	words := strings.Fields(list)
	i := len(words) - 1 - n/64
	if i < 0 {
		return false
	}
	w, _ := strconv.ParseUint(words[i], 16, 64)
	return w>>(n%64)&1 == 1
}

func list() []Device {
	type node struct {
		number int
		folder string
	}
	var nodes []node
	hits, _ := filepath.Glob(sysClass + "/input/event*")
	for _, h := range hits {
		n, _ := strconv.Atoi(strings.TrimPrefix(filepath.Base(h), "event"))
		nodes = append(nodes, node{n, h})
	}
	sort.Slice(nodes, func(a, b int) bool { return nodes[a].number < nodes[b].number })
	var found []Device
	index := map[string]int{}
	// The key presses that come through receivers, by the receiver's place and the device's number there (0: from any of them).
	onReceivers := map[string]map[byte][]string{}
	press := func(place string, device int, n node) {
		if onReceivers[place] == nil {
			onReceivers[place] = map[byte][]string{}
		}
		onReceivers[place][byte(device)] = append(onReceivers[place][byte(device)], "/dev/input/"+filepath.Base(n.folder))
	}
	for _, n := range nodes {
		in := n.folder + "/device"
		bus := number(in + "/id/bustype")
		if bus != busUSB && bus != busBluetooth {
			continue // the computer's own (PS/2, I²C), or made by a program
		}
		// Bluetooth LE devices are "virtual" too, but under uhid.
		if real, _ := filepath.EvalSymlinks(in); strings.Contains(real, "/devices/virtual/input/") {
			continue
		}
		keys, moves := text(in+"/capabilities/key"), text(in+"/capabilities/rel")
		const keyQ, keyM, keySpace, buttonLeft = 16, 50, 57, 0x110
		kind := ""
		if has(keys, keyQ) && has(keys, keyM) && has(keys, keySpace) {
			kind = "keyboard"
		} else if has(keys, buttonLeft) && has(moves, 0) && has(moves, 1) {
			kind = "mouse"
		} else {
			continue
		}
		d := Device{Vendor: number(in + "/id/vendor"), Product: number(in + "/id/product"), Bus: "usb"}
		if bus == busBluetooth {
			d.Bus = "bluetooth"
		}
		// A device's parts share its address, or its place on the USB.
		place := text(in + "/uniq")
		if place == "" || d.Bus == "usb" {
			place, _, _ = strings.Cut(text(in+"/phys"), "/")
		}
		// Linux's driver makes one for each device on a Logitech receiver, which stays when the device goes to another
		// computer. The receiver itself tells more.
		if m := onReceiver.FindStringSubmatch(text(in + "/phys")); m != nil && d.Bus == "usb" && d.Vendor == logitech {
			if kind == "keyboard" {
				i, _ := strconv.Atoi(m[1])
				press(place, i, n)
			}
			continue
		}
		group := fmt.Sprint(bus, d.Vendor, d.Product, place)
		i, ok := index[group]
		if !ok {
			d.Name = cleanName(text(in + "/name"))
			if d.Bus == "bluetooth" {
				d.address = text(in + "/uniq")
			}
			d.finish(kind)
			if d.looksLikeReceiver() && kind == "keyboard" {
				press(place, 0, n)
			}
			if d.looksLikeReceiver() || notInput.MatchString(d.Name) {
				continue
			}
			i = len(found)
			index[group] = i
			found = append(found, d)
		}
		if kind == "keyboard" {
			found[i].keys = append(found[i].keys, "/dev/input/"+filepath.Base(n.folder))
		}
		if found[i].hidpp == "" && d.Vendor == logitech {
			found[i].hidpp = hidraw(in + "/device")
		}
	}
	return unique(append(found, pluggedReceivers(onReceivers)...))
}

// pluggedReceivers looks at the raw devices: Linux makes no keyboard or mouse for a Logitech receiver, only for what's paired
// with it, whose key presses these are.
func pluggedReceivers(keys map[string]map[byte][]string) []Device {
	var found []Device
	index := map[string]int{}
	hits, _ := filepath.Glob(sysClass + "/hidraw/hidraw*")
	for _, h := range hits {
		about := map[string]string{}
		for _, line := range strings.Split(text(h+"/device/uevent"), "\n") {
			key, value, _ := strings.Cut(line, "=")
			about[key] = value
		}
		var bus, vendor, product int
		if n, _ := fmt.Sscanf(about["HID_ID"], "%x:%x:%x", &bus, &vendor, &product); n != 3 || bus != busUSB {
			continue
		}
		d := Device{Vendor: vendor, Product: product, Bus: "usb", Name: about["HID_NAME"]}
		place, _, _ := strings.Cut(about["HID_PHYS"], "/")
		if !d.looksLikeReceiver() || onReceiver.MatchString(about["HID_PHYS"]) {
			continue
		}
		i, ok := index[d.model()+place]
		if !ok {
			d.keysBehind = keys[place]
			for _, n := range slices.Sorted(maps.Keys(d.keysBehind)) {
				d.keys = append(d.keys, d.keysBehind[n]...)
			}
			d.finish("mouse")
			d.asReceiver(about["HID_UNIQ"])
			i = len(found)
			index[d.model()+place] = i
			found = append(found, d)
		}
		if d.Vendor == logitech && found[i].hidpp == "" {
			found[i].hidpp = hidraw(h + "/device")
		}
	}
	return found
}

// A device on a Logitech receiver ends with its number there: "usb-0000:00:14.0-2/input2:1".
var onReceiver = regexp.MustCompile(`/input\d+:(\d+)$`)

// openReceiver opens what carries a receiver's messages.
func openReceiver(d Device) ([]channel, error) {
	c, err := open(d.hidpp)
	return []channel{c}, err
}

// cleanName drops what Linux adds for a device's parts: "MX Master 3S Mouse" is "MX Master 3S" elsewhere.
func cleanName(name string) string {
	for _, part := range []string{" Mouse", " Keyboard", " Consumer Control", " System Control"} {
		if short, ok := strings.CutSuffix(name, part); ok && len(strings.Fields(short)) > 1 {
			return short
		}
	}
	return name
}

// Two of the same model get different IDs.
func unique(all []Device) []Device {
	count := map[string]int{}
	for i := range all {
		id := all[i].ID
		if count[id]++; count[id] > 1 {
			all[i].ID = fmt.Sprintf("%s#%d", id, count[id])
		}
	}
	return all
}

// hidraw returns the node of a HID device that takes HID++.
func hidraw(device string) string {
	hits, _ := filepath.Glob(device + "/hidraw/hidraw*")
	descriptor, _ := os.ReadFile(device + "/report_descriptor")
	if len(hits) == 0 || !takesHIDPP(descriptor) {
		return ""
	}
	return "/dev/" + filepath.Base(hits[0])
}

type rawChannel int

func open(path string) (channel, error) {
	fd, err := unix.Open(path, unix.O_RDWR|unix.O_NONBLOCK|unix.O_CLOEXEC, 0)
	return rawChannel(fd), err
}

func (c rawChannel) close()               { unix.Close(int(c)) }
func (c rawChannel) write(r []byte) error { _, err := unix.Write(int(c), r); return err }

func (c rawChannel) read(timeout time.Duration) ([]byte, error) {
	fds := []unix.PollFd{{Fd: int32(c), Events: unix.POLLIN}}
	n, err := unix.Poll(fds, int(timeout.Milliseconds())+1)
	if n == 0 || errors.Is(err, unix.EINTR) {
		return nil, nil
	}
	buf := make([]byte, 64)
	if n, err = unix.Read(int(c), buf); err != nil {
		return nil, err
	}
	return buf[:n], nil
}

func watchKeys(w *Watcher, wanted map[string]bool, pressed func(string), stop <-chan struct{}) {
	open := map[string]*os.File{}
	gone := make(chan string, 16)
	defer func() {
		for _, f := range open {
			f.Close()
		}
	}()
	for {
		w.mu.Lock()
		list := w.list
		w.mu.Unlock()
		for _, d := range list {
			for _, path := range d.keys {
				if !wanted[d.ID] || open[path] != nil {
					continue
				}
				f, err := os.OpenFile(path, os.O_RDONLY|unix.O_NONBLOCK, 0)
				if err != nil {
					continue
				}
				open[path] = f
				go func(id string) {
					buf := make([]byte, 24*64) // struct input_event, on 64-bit systems
					for {
						n, err := f.Read(buf)
						if err != nil {
							select {
							case gone <- path:
							case <-stop:
							}
							return
						}
						for e := buf[:n]; len(e) >= 24; e = e[24:] {
							const evKey, down = 1, 1
							if binary.NativeEndian.Uint16(e[16:]) == evKey && binary.NativeEndian.Uint32(e[20:]) == down {
								pressed(id)
								break
							}
						}
					}
				}(d.ID)
			}
		}
		select {
		case <-stop:
			return
		case path := <-gone:
			open[path].Close()
			delete(open, path)
		case <-time.After(time.Second):
		}
	}
}
