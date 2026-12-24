package input

import (
	"encoding/hex"
	"errors"
	"sync"
	"time"
)

var (
	errGone       = errors.New("the device isn't connected here")
	errCannotMove = errors.New("the device can't be sent there")
	errSilent     = errors.New("the device didn't answer")
)

// channel is an open HID++ 2.0 device: 20-byte "long" reports.
type channel interface {
	write(report []byte) error
	// read returns nil when nothing came in time.
	read(timeout time.Duration) ([]byte, error)
	close()
}

const (
	featureRoot       = 0x0000
	featureInfo       = 0x0003
	featureChangeHost = 0x1814
	softwareID        = 0x0A
)

// Feature numbers, by device ID and feature. They're fixed for a device's firmware.
var features sync.Map

// Tests put a made-up device here.
var openChannel = open

func hidppReport(index, function byte, params ...byte) []byte {
	report := make([]byte, 20)
	copy(report, append([]byte{0x11, 0xFF, index, function<<4 | softwareID}, params...))
	return report
}

// request sends one and waits for its answer, whose parameters it returns.
func request(c channel, index, function byte, params ...byte) ([]byte, error) {
	out := hidppReport(index, function, params...)
	if err := c.write(out); err != nil {
		return nil, err
	}
	for end := time.Now().Add(600 * time.Millisecond); time.Now().Before(end); {
		r, err := c.read(time.Until(end))
		if err != nil {
			return nil, err
		}
		if len(r) < 7 || r[0] != 0x11 {
			continue
		}
		if r[2] == out[2] && r[3] == out[3] {
			return r[4:], nil
		}
		if r[2] == 0xFF && r[3] == out[2] {
			return nil, errCannotMove // it reports an error
		}
	}
	return nil, errSilent
}

func (d Device) feature(c channel, feature int) (byte, error) {
	key := [2]any{d.ID, feature}
	if known, ok := features.Load(key); ok {
		return known.(byte), nil
	}
	r, err := request(c, featureRoot, 0, byte(feature>>8), byte(feature))
	if err != nil {
		return 0, err
	}
	if r[0] == 0 {
		return 0, errCannotMove
	}
	features.Store(key, r[0])
	return r[0], nil
}

// describe asks for the device's own number, what it is, and which of its computers this is.
func (d *Device) describe() error {
	c, err := openChannel(d.hidpp)
	if err != nil {
		return err
	}
	defer c.close()
	i, err := d.feature(c, featureInfo)
	if err != nil {
		return err
	}
	info, err := request(c, i, 0)
	if err != nil {
		return err
	}
	// The number is unique among devices of one model, so both together name it.
	d.Unit = hex.EncodeToString(info[1:5]) + "-" + hex.EncodeToString(info[7:13])
	i, err = d.feature(c, featureChangeHost)
	if errors.Is(err, errCannotMove) {
		return nil
	} else if err != nil {
		return err
	}
	host, err := request(c, i, 0)
	if err != nil {
		return err
	}
	if n, now := int(host[0]), int(host[1]); n > 1 && n < 8 && now < n {
		d.Hosts, d.Host = n, now
	}
	return nil
}

// send changes the device's computer, as its Easy-Switch button would, and checks that it left.
func (d Device) send(host int) error {
	c, err := openChannel(d.hidpp)
	if err != nil {
		return err
	}
	defer c.close()
	i, err := d.feature(c, featureChangeHost)
	if err != nil {
		return err
	}
	for range 3 {
		if err := c.write(hidppReport(i, 1, byte(host))); err != nil {
			return nil // it's gone
		}
		// Keep it open for a moment: closing right after the write can drop the report.
		for end := time.Now().Add(300 * time.Millisecond); time.Now().Before(end); {
			if _, err := c.read(time.Until(end)); err != nil {
				return nil
			}
		}
		if _, err := request(c, i, 0); err != nil {
			return nil
		}
	}
	return errCannotMove
}
