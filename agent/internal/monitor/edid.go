// Package monitor finds this computer's monitors, and reads and switches their input over DDC/CI.
package monitor

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"strings"
	"time"
)

// Monitor is a connected monitor, as its EDID describes it. The same monitor has the same maker and serial number on
// every computer it's plugged into; the product number can differ between its HDMI and DisplayPort inputs.
type Monitor struct {
	Maker      string `json:"maker"` // three letters, e.g. "DEL"
	Product    int    `json:"product"`
	Serial     uint32 `json:"serial"`     // 0 when it has none
	SerialText string `json:"serialText"` // "" when it has none
	Name       string `json:"name"`
	// Handle is where this computer talks to it. It never leaves the agent.
	Handle string `json:"-"`
}

// Key is this agent's name for it. Sidelong decides which monitors of two computers are the same.
func (m Monitor) Key() string {
	return fmt.Sprintf("%s-%04x-%08x-%s", m.Maker, m.Product, m.Serial, m.SerialText)
}

// ParseEDID reads the 128-byte base block.
func ParseEDID(b []byte) (m Monitor, ok bool) {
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

const inputSelect = 0x60

// Input is what the monitor reports as its current input. Monitors drop some requests, so this can fail now and then.
// The code is one byte: what some monitors send in the other one means nothing.
func (m Monitor) Input() (int, error) {
	code, err := getVCP(m.Handle, inputSelect)
	return code & 0xFF, err
}

// Switch selects an input: with LG's own command if `lg` isn't 0, else with the standard one. Writes get lost too, and
// repeating one is harmless.
func (m Monitor) Switch(code, lg int) (err error) {
	if lg == 0 {
		return repeat(func() error { return setVCP(m.Handle, inputSelect, code) })
	}
	if err = repeat(func() error { return sendPacket(m.Handle, lgPacket(lg)) }); err != nil {
		// Not every graphics card can send that, and maybe the monitor takes the standard command after all.
		return errors.Join(err, repeat(func() error { return setVCP(m.Handle, inputSelect, code) }))
	}
	return nil
}

// repeat sends a command until it went out three times. AMD's driver refuses some, a few in a row at times.
func repeat(send func() error) (err error) {
	sent := 0
	for try := 0; try < 6 && sent < 3; try++ {
		if try > 0 {
			time.Sleep(60 * time.Millisecond)
		}
		if e := send(); e == nil {
			sent++
		} else {
			err = e
		}
	}
	if sent > 0 {
		return nil
	}
	return err
}
