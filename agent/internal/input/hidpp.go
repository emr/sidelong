package input

import (
	"encoding/hex"
	"errors"
	"regexp"
	"time"
)

var (
	errGone       = errors.New("the device isn't connected here")
	errCannotMove = errors.New("the device can't be sent there")
	errSilent     = errors.New("the device didn't answer")
)

// channel is an open Logitech device or receiver, which speak HID++. Sidelong has the same in Swift
// (Sources/Sidelong/Modules/Displays/HIDPP.swift).
type channel interface {
	write(report []byte) error
	// read returns nil when nothing came in time.
	read(timeout time.Duration) ([]byte, error)
	close()
}

const (
	// Messages are 7 or 20 bytes long.
	shortReport = 0x10
	longReport  = 0x11
	shortLength = 7
	longLength  = 20
	// The device number of one that isn't behind a receiver, and of a receiver itself.
	own = 0xFF
	// softwareID goes along with each question, so an answer to another program isn't taken for ours. No other program is known
	// to use it.
	softwareID = 0x0C

	featureInfo       = 0x0003
	featureName       = 0x0005
	featureChangeHost = 0x1814
	featureHosts      = 0x1815
)

// takesHIDPP tells whether a device has the long messages, from its report descriptor. The page they're on differs: 0xFF43
// with Bluetooth LE, others with older Bluetooth and on receivers.
func takesHIDPP(descriptor []byte) bool {
	var id, size, count, bits int
	for d := descriptor; len(d) > 0; {
		n := []int{0, 1, 2, 4}[d[0]&3]
		if d[0] == 0xFE || len(d) < 1+n { // a long item, which nobody uses
			break
		}
		value := 0
		for i, b := range d[1 : 1+n] {
			value |= int(b) << (8 * i)
		}
		switch d[0] &^ 3 {
		case 0x74:
			size = value
		case 0x84:
			id = value
		case 0x94:
			count = value
		case 0x80: // an input
			if id == longReport {
				bits += size * count
			}
		}
		d = d[1+n:]
	}
	return bits == 8*(longLength-1)
}

// description is what a device says about itself.
type description struct {
	// unit is its own number: the same on every computer and however it's connected. Empty when it has none.
	unit string
	// hosts is how many computers it can be paired with, and host which of them this is (from 0). 0 hosts: it can't be sent to
	// another.
	hosts, host int
	// empty are those that it isn't paired with now. Sent there, it would be lost until the user presses its button.
	empty map[int]bool
	// Only known behind a receiver. An empty kind is something else, such as a presenter.
	name, kind string
	product    int
	// changer is the number of its feature for changing computers.
	changer byte
}

// talk is a conversation with one device.
type talk struct {
	c channel
	// device is its number behind a receiver, from 1.
	device byte
	// others gets the messages that came in between, such as what a receiver tells about its other devices.
	others func([]byte)
}

// ask calls a function of a feature, and returns the 16 bytes it answers.
func (t talk) ask(feature, function byte, body ...byte) ([]byte, error) {
	if err := t.tell(feature, function, body...); err != nil {
		return nil, err
	}
	return t.answer(feature, function, longReport)
}

func (t talk) answer(feature, function, kind byte) ([]byte, error) {
	call := function<<4 | softwareID
	for end := time.Now().Add(time.Second); time.Now().Before(end); {
		r, err := t.c.read(time.Until(end))
		if err != nil {
			return nil, err
		}
		if r == nil {
			continue
		}
		// With older Bluetooth, the device number can be 0.
		isIts := len(r) >= shortLength && (r[1] == t.device || t.device == own && r[1] == 0)
		switch {
		case isIts && r[2] == feature && r[3] == call && (kind == shortReport || r[0] == longReport && len(r) >= longLength):
			return r[4:], nil
		case isIts && r[2] == 0xFF && r[3] == feature && r[4] == call:
			if r[5] == 8 {
				return nil, errSilent // busy
			}
			return nil, errCannotMove
		case isIts && r[2] == 0x8F && r[3] == feature && r[4] == call:
			switch r[5] {
			case 1:
				return nil, errCannotMove // it only speaks the first version
			case 7:
				return nil, errSilent // busy
			}
			return nil, errGone // says the receiver
		case t.others != nil:
			t.others(r)
		}
	}
	return nil, errSilent
}

func (t talk) tell(feature, function byte, body ...byte) error {
	report := make([]byte, longLength)
	copy(report, append([]byte{longReport, t.device, feature, function<<4 | softwareID}, body...))
	return t.c.write(report)
}

// number finds a feature, which has a number of its own on every model. 0: it doesn't have it.
func (t talk) number(feature int) (byte, error) {
	r, err := t.ask(0, 0, byte(feature>>8), byte(feature))
	if errors.Is(err, errCannotMove) {
		return 0, nil
	} else if err != nil {
		return 0, err
	}
	return r[0], nil
}

var nameStart = regexp.MustCompile(`^Wireless (Mobile )?(Mouse|Keyboard) `)

func (t talk) describe() (d description, err error) {
	if t.device != own {
		// Those of the first version say so, but may not even hear the long messages. Linux asks the same.
		if err := t.c.write([]byte{shortReport, t.device, 0, 1<<4 | softwareID, 0, 0, 0x5A}); err != nil {
			return d, err
		}
		if _, err := t.answer(0, 1, shortReport); err != nil {
			return d, err
		}
	}
	i, err := t.number(featureInfo)
	if err != nil {
		return d, err
	}
	if i != 0 {
		info, err := t.ask(i, 0)
		if err != nil {
			return d, err
		}
		// The number is unique among devices of one model, so both together name it.
		if number := hex.EncodeToString(info[1:5]); number != "00000000" {
			d.unit = number + "-" + hex.EncodeToString(info[7:13])
		}
	}
	if i, err = t.number(featureChangeHost); err != nil {
		return d, err
	}
	if i != 0 {
		answer, err := t.ask(i, 0)
		if err != nil {
			return d, err
		}
		if hosts, host := int(answer[0]), int(answer[1]); hosts > 1 && hosts < 8 && host < hosts {
			d.hosts, d.host, d.changer = hosts, host, i
		}
	}
	if d.hosts > 0 {
		if i, err = t.number(featureHosts); err != nil {
			return d, err
		}
	}
	if d.hosts > 0 && i != 0 {
		empty := map[int]bool{}
		for h := range d.hosts {
			r, err := t.ask(i, 1, byte(h))
			if errors.Is(err, errCannotMove) {
				continue // it can still be sent
			} else if err != nil {
				return d, err
			}
			if r[1] != 1 {
				empty[h] = true
			}
		}
		// Some call even the one they're on not paired, which tells nothing.
		if !empty[d.host] {
			d.empty = empty
		}
	}
	if t.device == own {
		return d, nil
	}
	if i, err = t.number(featureName); err != nil || i == 0 {
		return d, err
	}
	r, err := t.ask(i, 0)
	if err != nil {
		return d, err
	}
	var name []byte
	for length := min(int(r[0]), 64); len(name) < length; {
		if r, err = t.ask(i, 1, byte(len(name))); err != nil {
			return d, err
		}
		for _, b := range r {
			if len(name) == length || b == 0 {
				length = len(name)
				break
			}
			name = append(name, b)
		}
	}
	d.name = nameStart.ReplaceAllString(string(name), "")
	if r, err = t.ask(i, 2); err != nil {
		return d, err
	}
	d.kind = map[byte]string{0: "keyboard", 2: "keyboard", 3: "mouse", 4: "mouse", 5: "mouse"}[r[0]]
	return d, nil
}

// change sends the device to another of its computers, as its Easy-Switch button would. It doesn't answer.
func (t talk) change(host int, changer byte) error { return t.tell(changer, 1, byte(host)) }

// Tests put a made-up device here.
var openChannel = open

// describe asks for the device's own number, and which of its computers this is.
func (d *Device) describe() error {
	c, err := openChannel(d.hidpp)
	if err != nil {
		return err
	}
	defer c.close()
	about, err := talk{c: c, device: own}.describe()
	if err != nil {
		return err
	}
	d.about = about
	d.Unit, d.Hosts, d.Host = about.unit, about.hosts, about.host
	return nil
}

// send changes the device's computer, and checks that it left.
func (d Device) send(host int) error {
	c, err := openChannel(d.hidpp)
	if err != nil {
		return err
	}
	defer c.close()
	t, about := talk{c: c, device: own}, d.about
	if about.empty[host] {
		// It may have been paired since.
		if about, err = t.describe(); err != nil {
			return err
		}
	}
	if about.changer == 0 || about.empty[host] {
		return errCannotMove
	}
	for i := range 3 {
		if err := t.change(host, about.changer); err != nil && i == 0 {
			return errGone
		} else if err != nil {
			return nil // it left meanwhile
		}
		// Keep it open for a moment: closing right after the write can drop the report.
		for end := time.Now().Add(300 * time.Millisecond); time.Now().Before(end); {
			if _, err := c.read(time.Until(end)); err != nil {
				return nil
			}
		}
		if _, err := t.ask(about.changer, 0); err != nil {
			return nil
		}
	}
	return errCannotMove
}
