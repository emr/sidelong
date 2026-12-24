package input

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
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
	got := list()
	if len(got) != 2 {
		t.Fatalf("%+v", got)
	}
	if k := got[0]; k.Kind != "keyboard" || k.Name != "Keychron K2" || k.Bus != "usb" || len(k.keys) != 1 {
		t.Errorf("%+v", k)
	}
	if m := got[1]; m.Kind != "mouse" || m.Name != "MX Master 3S" || m.Bus != "bluetooth" || m.Vendor != logitech {
		t.Errorf("%+v", m)
	}
}

// fakeMouse answers as an MX Master 3S on the second of its three computers does.
type fakeMouse struct {
	answers [][]byte
	sentTo  int
	gone    bool
}

func (f *fakeMouse) close() {}
func (f *fakeMouse) write(r []byte) error {
	if f.gone {
		return errGone
	}
	reply := append([]byte{}, r[:4]...)
	switch {
	case r[2] == 0 && r[4] == 0x00 && r[5] == 0x03:
		reply = append(reply, 2)
	case r[2] == 0 && r[4] == 0x18 && r[5] == 0x14:
		reply = append(reply, 10)
	case r[2] == 2:
		reply = append(reply, 3, 0xDE, 0xAD, 0xBE, 0xEF, 0, 2, 0xB0, 0x34, 0, 0, 0, 0)
	case r[2] == 10 && r[3]>>4 == 0:
		reply = append(reply, 3, 1)
	case r[2] == 10 && r[3]>>4 == 1:
		f.sentTo, f.gone = int(r[4]), true
		return nil
	}
	// Movement reports come in between.
	f.answers = append(f.answers, []byte{0x02, 0, 0, 0, 0, 0, 0}, append(reply, make([]byte, 20-len(reply))...))
	return nil
}
func (f *fakeMouse) read(time.Duration) ([]byte, error) {
	if len(f.answers) == 0 {
		if f.gone {
			return nil, errGone
		}
		return nil, nil
	}
	r := f.answers[0]
	f.answers = f.answers[1:]
	return r, nil
}

func TestEasySwitch(t *testing.T) {
	f := &fakeMouse{sentTo: -1}
	openChannel = func(string) (channel, error) { return f, nil }
	defer func() { openChannel = open }()
	d := Device{ID: "test"}
	if err := d.describe(); err != nil {
		t.Fatal(err)
	}
	if d.Unit != "deadbeef-b03400000000" || d.Hosts != 3 || d.Host != 1 {
		t.Fatalf("%+v", d)
	}
	// Hosts count from 0, and the first one has to be told too.
	d.Host = 0
	if data, _ := json.Marshal(d); !strings.Contains(string(data), `"host":0`) {
		t.Fatal(string(data))
	}
	if err := d.send(2); err != nil || f.sentTo != 2 {
		t.Fatal(err, f.sentTo)
	}
}
