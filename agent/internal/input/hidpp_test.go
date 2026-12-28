package input

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

var longReports = []byte{0x06, 0x00, 0xFF, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x11, 0x75, 0x08, 0x95, 0x13, 0x15, 0x00, 0x26, 0xFF, 0x00,
	0x09, 0x02, 0x81, 0x00, 0x09, 0x02, 0x91, 0x00, 0xC0}

func TestTakesHIDPP(t *testing.T) {
	// A mouse's own report, then short and long HID++ reports.
	mouse := []byte{0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x02, 0x75, 0x08, 0x95, 0x06, 0x81, 0x06, 0xC0}
	if !takesHIDPP(append(mouse, longReports...)) || takesHIDPP(mouse) || takesHIDPP(nil) || takesHIDPP(longReports[:7]) {
		t.Error()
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
