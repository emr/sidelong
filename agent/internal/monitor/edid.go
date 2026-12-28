package monitor

import (
	"bytes"
	"encoding/binary"
	"strings"
)

// parseEDID reads the 128-byte base block.
func parseEDID(b []byte) (m Monitor, ok bool) {
	if len(b) < 128 || !bytes.Equal(b[:8], []byte{0, 255, 255, 255, 255, 255, 255, 0}) {
		return m, false
	}
	id := binary.BigEndian.Uint16(b[8:])
	for _, shift := range []int{10, 5, 0} {
		m.Maker += string(rune('A' - 1 + id>>shift&31))
	}
	m.Product = int(binary.LittleEndian.Uint16(b[10:]))
	m.Serial = binary.LittleEndian.Uint32(b[12:])
	for _, at := range []int{54, 72, 90, 108} {
		d := b[at : at+18]
		if d[0] != 0 || d[1] != 0 {
			continue // a video mode
		}
		text := strings.TrimSpace(strings.ToValidUTF8(string(bytes.SplitN(d[5:], []byte{0x0A}, 2)[0]), ""))
		switch d[3] {
		case 0xFC:
			m.Name = text
		case 0xFF:
			m.SerialText = text
		}
	}
	if m.Name == "" {
		m.Name = m.Maker + " monitor"
	}
	return m, true
}
