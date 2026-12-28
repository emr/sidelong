package input

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// Capabilities as real devices report them.
const (
	keyboardKeys = "1000000000007 ff9f207ac14057ff febeffdfffefffff fffffffffffffffe"
	mouseKeys    = "ff0000 0 0 0 0"
	mouseMoves   = "1943"
)

func put(t *testing.T, root, event string, files map[string]string) {
	t.Helper()
	for name, text := range files {
		path := filepath.Join(root, "input", event, "device", name)
		os.MkdirAll(filepath.Dir(path), 0o755)
		if err := os.WriteFile(path, []byte(text+"\n"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

func device(bus, vendor, product, name, phys, uniq, keys, moves string) map[string]string {
	return map[string]string{"id/bustype": bus, "id/vendor": vendor, "id/product": product, "name": name, "phys": phys,
		"uniq": uniq, "capabilities/key": keys, "capabilities/rel": moves}
}

func TestList(t *testing.T) {
	root := t.TempDir()
	sysClass = root
	defer func() { sysClass = "/sys/class" }()
	put(t, root, "event0", device("0011", "0001", "0001", "AT Translated Set 2 keyboard", "isa0060/serio0/input0", "", keyboardKeys, "0"))
	put(t, root, "event3", device("0003", "05ac", "024f", "Keychron K2", "usb-1/input0", "", keyboardKeys, "0"))
	put(t, root, "event4", device("0003", "05ac", "024f", "Keychron K2 Mouse", "usb-1/input1", "", mouseKeys, mouseMoves))
	put(t, root, "event5", device("0005", "046d", "b034", "MX Master 3S Keyboard", "aa", "c0:ff", keyboardKeys, "0"))
	put(t, root, "event6", device("0005", "046d", "b034", "MX Master 3S Mouse", "aa", "c0:ff", mouseKeys, mouseMoves))
	put(t, root, "event7", device("0003", "046d", "c548", "Logitech USB Receiver", "usb-2/input0", "", keyboardKeys, "0"))
	put(t, root, "event10", device("0003", "046d", "c548", "Logitech USB Receiver Mouse", "usb-2/input1", "", mouseKeys, mouseMoves))
	put(t, root, "event11", device("0003", "1234", "5678", "Webcam button", "usb-3/input0", "", "1", "0"))
	put(t, root, "event12", device("0003", "046d", "c332", "Logitech G502 LIGHTSPEED Wireless Gaming Mouse", "usb-4/input0", "", mouseKeys, mouseMoves))
	put(t, root, "event13", device("0003", "1050", "0407", "Yubico YubiKey OTP+FIDO+CCID", "usb-5/input0", "", keyboardKeys, "0"))
	// Linux's driver makes these for what's paired with the receiver, also while it's on another computer.
	put(t, root, "event14", device("0003", "046d", "408a", "Logitech MX Keys S", "usb-2/input2:1", "11-22", keyboardKeys, "0"))
	put(t, root, "event15", device("0003", "046d", "b034", "Logitech MX Master 3S", "usb-2/input2:2", "33-44", mouseKeys, mouseMoves))
	plug := func(name, uevent string) {
		os.MkdirAll(filepath.Join(root, "hidraw", name, "device"), 0o755)
		os.WriteFile(filepath.Join(root, "hidraw", name, "device", "uevent"), []byte(uevent), 0o644)
	}
	plug("hidraw0", "HID_ID=0003:0000046D:0000C548\nHID_NAME=Logitech USB Receiver\nHID_PHYS=usb-2/input0\nHID_UNIQ=\n")
	plug("hidraw1", "HID_ID=0003:0000046D:0000C548\nHID_NAME=Logitech USB Receiver\nHID_PHYS=usb-2/input1\nHID_UNIQ=\n")
	plug("hidraw2", "HID_ID=0003:00003434:0000D030\nHID_NAME=Keychron  Keychron Link \nHID_PHYS=usb-6/input0\nHID_UNIQ=Ab12\n")
	plug("hidraw3", "HID_ID=0005:0000046D:0000B034\nHID_NAME=MX Master 3S\nHID_PHYS=aa\nHID_UNIQ=c0:ff\n")
	plug("hidraw4", "HID_ID=0003:0000046D:0000C548\nHID_NAME=Logitech USB Receiver\nHID_PHYS=usb-2/input2\nHID_UNIQ=\n")
	os.MkdirAll(filepath.Join(root, "hidraw", "hidraw4", "device", "hidraw", "hidraw4"), 0o755)
	os.WriteFile(filepath.Join(root, "hidraw", "hidraw4", "device", "report_descriptor"), longReports, 0o644)
	plug("hidraw5", "HID_ID=0003:0000046D:0000408A\nHID_NAME=Logitech MX Keys S\nHID_PHYS=usb-2/input2:1\nHID_UNIQ=11-22\n")
	got := list()
	if len(got) != 5 {
		t.Fatalf("%+v", got)
	}
	if m := got[2]; m.Kind != "mouse" || m.IsReceiver {
		t.Errorf("%+v", m)
	}
	if r := got[3]; !r.IsReceiver || r.Unit != "" || r.Product != 0xC548 || r.hidpp != "/dev/hidraw4" ||
		strings.Join(r.keys, " ") != "/dev/input/event7 /dev/input/event14" || r.Kind != "keyboard" || len(r.keysBehind) != 2 || strings.Join(r.keysBehind[1], " ") != "/dev/input/event14" {
		t.Errorf("%+v", r)
	}
	link := got[4]
	if !link.IsReceiver || link.Unit != "3434:d030:"+hash("AB12") {
		t.Errorf("%+v", link)
	}
	// Another one like it comes first, and this one keeps its ID.
	plug("hidraw1", "HID_ID=0003:00003434:0000D030\nHID_NAME=Keychron  Keychron Link \nHID_PHYS=usb-7/input0\nHID_UNIQ=Ab13\n")
	if two := list(); len(two) != 6 || !slices.ContainsFunc(two, func(d Device) bool { return d.ID == link.ID && d.Unit == link.Unit }) {
		t.Errorf("%+v", two)
	}
	for unit, want := range map[string]bool{link.Unit: true, "3434:d030": true, "3434:d030:0": false, "3434:d031": false, "": false} {
		if link.Is(unit) != want {
			t.Error(unit)
		}
	}
	if k := got[0]; k.Kind != "keyboard" || k.Name != "Keychron K2" || k.Bus != "usb" || len(k.keys) != 1 {
		t.Errorf("%+v", k)
	}
	if m := got[1]; m.Kind != "mouse" || m.Name != "MX Master 3S" || m.Bus != "bluetooth" || m.Vendor != logitech {
		t.Errorf("%+v", m)
	}
}
