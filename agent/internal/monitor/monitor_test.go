package monitor

import (
	"errors"
	"testing"
)

func edid(serial byte, texts map[byte]string) []byte {
	b := make([]byte, 128)
	copy(b, []byte{0, 255, 255, 255, 255, 255, 255, 0, 0x10, 0xAC, 0xA8, 0x41, serial, 0, 0, 0})
	b[54] = 1 // a video mode
	at := 72
	for kind, text := range texts {
		b[at+3] = kind
		copy(b[at+5:at+18], text+"\n            ")
		at += 18
	}
	return b
}

func TestEDID(t *testing.T) {
	m, ok := parseEDID(edid(7, map[byte]string{0xFC: "DELL U2723QE", 0xFF: "ABC1234"}))
	if !ok || m.Maker != "DEL" || m.Product != 0x41A8 || m.Serial != 7 || m.Name != "DELL U2723QE" || m.SerialText != "ABC1234" {
		t.Fatalf("%+v", m)
	}
	if _, ok := parseEDID(nil); ok {
		t.Fatal("an unplugged connector is a monitor")
	}
	if m, _ := parseEDID(edid(0, nil)); m.Name != "DEL monitor" || m.SerialText != "" {
		t.Fatalf("%+v", m)
	}
}

func TestRepeat(t *testing.T) {
	refused := errors.New("refused")
	for _, c := range []struct {
		refuses, calls int
		err            error
	}{{0, 3, nil}, {3, 6, nil}, {5, 6, nil}, {9, 6, refused}} {
		calls := 0
		err := repeat(func() error {
			if calls++; calls <= c.refuses {
				return refused
			}
			return nil
		})
		if calls != c.calls || err != c.err {
			t.Fatal(c, calls, err)
		}
	}
}

func TestPackets(t *testing.T) {
	// "Get input select", as in the DDC/CI standard's examples.
	if got := string(packet(0x01, 0x60)); got != string([]byte{0x51, 0x82, 0x01, 0x60, 0xDC}) {
		t.Fatalf("% x", got)
	}
	// "DisplayPort", as `ddcutil --i2c-source-addr=0x50 setvcp 0xF4 0xD0` sends it.
	if got := string(lgPacket(0xD0)); got != string([]byte{0x50, 0x84, 0x03, 0xF4, 0x00, 0xD0, 0x9D}) {
		t.Fatalf("% x", got)
	}
	reply := []byte{0x6E, 0x88, 0x02, 0, 0x60, 0, 0, 0x12, 0, 0x11, 0}
	sum := byte(0x50)
	for _, b := range reply[:10] {
		sum ^= b
	}
	reply[10] = sum
	if v, err := parseReply(reply, 0x60); err != nil || v != 0x11 {
		t.Fatal(v, err)
	}
	reply[1] = 0x51 // as some LG monitors do, with the checksum of the usual one
	if v, err := parseReply(reply, 0x60); err != nil || v != 0x11 {
		t.Fatal(v, err)
	}
	reply[9]++
	if _, err := parseReply(reply, 0x60); err == nil {
		t.Fatal("accepted a damaged reply")
	}
}
