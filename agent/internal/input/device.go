// Package input lists this computer's keyboards and mice, and sends Logitech Easy-Switch devices to another computer.
package input

import (
	"fmt"
	"hash/fnv"
	"regexp"
	"slices"
	"strings"
)

// Device is a keyboard or a mouse that isn't part of the computer.
type Device struct {
	// ID is this agent's own name for it.
	ID   string `json:"id"`
	Kind string `json:"kind"` // "keyboard" or "mouse"
	Name string `json:"name"`
	Bus  string `json:"bus"` // "usb", "bluetooth" or, behind a Logitech one, "receiver"
	// Vendor and product, as on the USB or Bluetooth it's connected with.
	Vendor  int `json:"vendor"`
	Product int `json:"product"`
	// Unit is the own number of a Logitech device or a receiver: the same on every computer and however it's connected.
	Unit string `json:"unit,omitempty"`
	// Hosts is how many computers it can be paired with, and Host which of them this is (from 0). 0 hosts: it can't be
	// sent to another computer from here.
	Hosts int `json:"hosts,omitempty"`
	Host  int `json:"host"`

	// IsReceiver: a wireless receiver, whose keyboard or mouse comes and goes without it.
	IsReceiver bool `json:"-"`
	// Tells: a receiver that tells what's on it. Those are listed as devices of their own.
	Tells bool `json:"tells,omitempty"`

	// The Bluetooth address, where the system tells it. It never leaves the agent.
	address string
	// How this system reaches it: its key presses and its HID++ channel, on Windows a second one for a receiver's short
	// messages. Or the receiver it's behind, and its number there. They never leave the agent.
	keys       []string
	hidpp      string
	hidppShort string
	receiver   string
	number     byte
	place      string // where it's plugged in
	about      description
	// The key presses of those behind this receiver, by their number, where the system tells them apart.
	keysBehind map[byte][]string
}

const logitech = 0x046D

// What isn't a keyboard or mouse that a person types on or points with, though it calls itself one.
var notInput = regexp.MustCompile(`(?i)touch ?screen|yubikey|security key|fido|barcode|scanner|card reader`)

var receiverName = regexp.MustCompile(`(?i)receiver|transceiver|dongle|\bbridge\b`)

// Receivers whose name doesn't say so, by vendor and product. InputDevice.swift has the same list.
var receivers = strings.Fields(`
	045e:0745 045e:07a5 045e:07b1 045e:0800
	0b05:1ace
	1532:0062 1532:006f 1532:0072 1532:0077 1532:007b 1532:007d 1532:0088 1532:0090 1532:0094 1532:009a
	1532:009f 1532:00a6 1532:00ab 1532:00b3 1532:00b4 1532:00b7 1532:0271 1532:0290 1532:0296
	17ef:6042
	1b1c:1b66 1b1c:1bdc 1b1c:2b00
	24ae:1205 24ae:1422 24ae:1870
	3434:d024 3434:d026 3434:d027 3434:d028 3434:d029 3434:d030 3434:d031 3434:d05a 3434:d05b 3434:d078
`)

func (d Device) looksLikeReceiver() bool {
	return d.Bus == "usb" && (d.Vendor == logitech && d.Product>>8 == 0xC5 || receiverName.MatchString(d.Name) || slices.Contains(receivers, d.model()))
}

var mouseName = regexp.MustCompile(`(?i)mouse|trackpad|trackball|touchpad|mx master|mx anywhere|mx vertical|mx ergo|keychron (m|g|bm|lm)\d`)
var keyboardName = regexp.MustCompile(`(?i)keyboard|\bkeys\b|\bkb\b|keychron`)

// finish fills in what's the same on every system. `first` is what the device calls itself first: many keyboards also
// have a mouse in them, and the other way around.
func (d *Device) finish(first string) {
	d.Kind = first
	if mouseName.MatchString(d.Name) {
		d.Kind = "mouse"
	} else if keyboardName.MatchString(d.Name) {
		d.Kind = "keyboard"
	}
	d.ID = fmt.Sprintf("%s:%04x:%04x:%s", d.Bus, d.Vendor, d.Product, strings.ToLower(d.Name))
	if d.address != "" {
		d.ID += ":" + hash(d.address)
	}
}

// asReceiver marks a receiver, with the serial number that its maker may have given it.
func (d *Device) asReceiver(serial string) {
	d.IsReceiver = true
	// A keyboard may be on it, when it has a part for one.
	if !mouseName.MatchString(d.Name) && !keyboardName.MatchString(d.Name) {
		d.Kind = "mouse"
		if len(d.keys) > 0 {
			d.Kind = "keyboard"
		}
	}
	if serial != "" {
		d.Unit = d.model() + ":" + hash(serial) // the Mac makes the same
		d.ID += ":" + hash(serial)              // so that it keeps it when another one leaves
	}
}

func (d Device) model() string { return fmt.Sprintf("%04x:%04x", d.Vendor, d.Product) }

// Is tells whether this is the receiver that the Mac means. A system may not tell the serial number.
func (d Device) Is(unit string) bool {
	return unit != "" && (unit == d.Unit || unit == d.model() || d.Unit == "" && strings.HasPrefix(unit, d.model()+":"))
}

func hash(text string) string {
	h := fnv.New32a()
	h.Write([]byte(strings.ToLower(text)))
	return fmt.Sprintf("%08x", h.Sum32())
}

// unique gives two of the same model different IDs.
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
