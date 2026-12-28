// Package monitor finds this computer's monitors, and reads and switches their input over DDC/CI.
package monitor

import (
	"errors"
	"fmt"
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
