// Package input lists this computer's keyboards and mice, and sends Logitech Easy-Switch devices to another computer.
package input

import (
	"fmt"
	"hash/fnv"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
)

// Device is a keyboard or a mouse that isn't part of the computer.
type Device struct {
	// ID is this agent's own name for it.
	ID   string `json:"id"`
	Kind string `json:"kind"` // "keyboard" or "mouse"
	Name string `json:"name"`
	Bus  string `json:"bus"` // "usb" or "bluetooth"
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

	// The Bluetooth address, where the system tells it. It never leaves the agent.
	address string
	// How this system reaches it: its key presses and its HID++ channel. They never leave the agent.
	keys  []string
	hidpp string
}

const logitech = 0x046D

// What isn't a keyboard or mouse that a person types on or points with, though it calls itself one.
var notInput = regexp.MustCompile(`(?i)touch ?screen|yubikey|security key|fido|barcode|scanner|card reader`)

var receiver = regexp.MustCompile(`(?i)receiver|transceiver|dongle|\bbridge\b`)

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
	return d.Bus == "usb" && (d.Vendor == logitech && d.Product>>8 == 0xC5 || receiver.MatchString(d.Name) || slices.Contains(receivers, d.model()))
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
	if serial != "" {
		d.Unit = d.model() + ":" + hash(serial) // the Mac makes the same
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

// Watcher keeps the list current. Its functions can be called from any goroutine.
type Watcher struct {
	// Changed gets the new list. While `settling`, just after the start or after sleep, devices come and go by themselves.
	Changed func(list []Device, settling bool)

	mu         sync.Mutex
	list       []Device
	details    map[string]Device // Unit, Hosts and Host by ID, so a device that comes back is known at once
	settled    time.Time
	refreshing sync.Mutex
}

const (
	pollEvery     = 250 * time.Millisecond
	settleAtStart = 5 * time.Second
	settleAwake   = 30 * time.Second
)

// Run polls until the program ends. Listing the system's devices costs next to nothing; they're only looked at when the
// list changed.
func (w *Watcher) Run() {
	w.details = map[string]Device{}
	w.settled = time.Now().Add(settleAtStart)
	last, wall := "", time.Now().Round(0)
	for {
		if now := time.Now().Round(0); now.Sub(wall) > 10*time.Second {
			w.mu.Lock()
			w.settled = time.Now().Add(settleAwake) // the clock jumped: the computer slept
			w.mu.Unlock()
		}
		wall = time.Now().Round(0)
		if now := fingerprint(); now != last {
			last = now
			w.refresh()
		}
		time.Sleep(pollEvery)
	}
}

func (w *Watcher) refresh() {
	w.refreshing.Lock() // so an older list never comes after a newer one
	defer w.refreshing.Unlock()
	list := list()
	w.mu.Lock()
	var unknown []Device
	for i := range list {
		if known, ok := w.details[list[i].ID]; ok {
			list[i].Unit, list[i].Hosts, list[i].Host = known.Unit, known.Hosts, known.Host
		} else if list[i].hidpp != "" {
			unknown = append(unknown, list[i])
		}
	}
	same := equal(list, w.list)
	w.list = list
	settling := time.Now().Before(w.settled)
	w.mu.Unlock()
	if !same {
		w.Changed(list, settling)
	}
	for _, d := range unknown {
		go w.ask(d)
	}
}

// ask gets a Logitech device's own number and channel. It may need a moment after connecting.
func (w *Watcher) ask(d Device) {
	for range 5 {
		if err := d.describe(); err == nil {
			w.mu.Lock()
			w.details[d.ID] = d
			w.mu.Unlock()
			w.refresh()
			return
		}
		time.Sleep(time.Second)
	}
}

func equal(a, b []Device) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		x, y := a[i], b[i]
		if x.ID != y.ID || x.Unit != y.Unit || x.Hosts != y.Hosts || x.Host != y.Host {
			return false
		}
	}
	return true
}

func (w *Watcher) find(id string) (Device, bool) {
	w.mu.Lock()
	defer w.mu.Unlock()
	for _, d := range w.list {
		if d.ID == id {
			return d, true
		}
	}
	return Device{}, false
}

// Send sends a device to another of the computers it's paired with.
func (w *Watcher) Send(id string, host int) error {
	d, ok := w.find(id)
	if !ok {
		return errGone
	}
	if host < 0 || host >= d.Hosts {
		return errCannotMove
	}
	return d.send(host)
}

// WatchKeys calls `pressed` when a key goes down on one of these keyboards, until `stop` is closed. It never tells which
// key, and other keyboards aren't read at all.
func (w *Watcher) WatchKeys(ids []string, pressed func(id string), stop <-chan struct{}) {
	wanted := map[string]bool{}
	for _, id := range ids {
		wanted[id] = true
	}
	if len(wanted) == 0 {
		return
	}
	var last sync.Map
	watchKeys(w, wanted, func(id string) {
		if t, ok := last.Load(id); ok && time.Since(t.(time.Time)) < 500*time.Millisecond {
			return
		}
		last.Store(id, time.Now())
		pressed(id)
	}, stop)
}

// List returns the devices once, with all that can be known of them.
func List() []Device {
	all := list()
	for i := range all {
		if all[i].hidpp != "" {
			all[i].describe()
		}
	}
	return all
}
