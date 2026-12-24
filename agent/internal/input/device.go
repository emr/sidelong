// Package input lists this computer's keyboards and mice, and sends Logitech Easy-Switch devices to another computer.
package input

import (
	"fmt"
	"hash/fnv"
	"regexp"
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
	// Unit is a Logitech device's own number: the same on every computer and however it's connected.
	Unit string `json:"unit,omitempty"`
	// Hosts is how many computers it can be paired with, and Host which of them this is (from 0). 0 hosts: it can't be
	// sent to another computer from here.
	Hosts int `json:"hosts,omitempty"`
	Host  int `json:"host"`

	// The Bluetooth address, where the system tells it. Only used to tell two of the same model apart.
	address string
	// How this system reaches it: its key presses and its HID++ channel. They never leave the agent.
	keys  []string
	hidpp string
}

const logitech = 0x046D

var receiver = regexp.MustCompile(`(?i)receiver|nano|lightspeed|dongle|touch ?screen`)

// finish fills in what's the same on every system. `first` is what the device calls itself first: many keyboards also
// have a mouse in them, and the other way around.
func (d *Device) finish(first string) {
	d.Kind = first
	if regexp.MustCompile(`(?i)mouse|trackpad|trackball|touchpad|mx master|mx anywhere|mx vertical|mx ergo`).MatchString(d.Name) {
		d.Kind = "mouse"
	} else if regexp.MustCompile(`(?i)keyboard|\bkeys\b|keychron`).MatchString(d.Name) {
		d.Kind = "keyboard"
	}
	d.ID = fmt.Sprintf("%s:%04x:%04x:%s", d.Bus, d.Vendor, d.Product, strings.ToLower(d.Name))
	if d.address != "" {
		h := fnv.New32a()
		h.Write([]byte(strings.ToLower(d.address)))
		d.ID += fmt.Sprintf(":%08x", h.Sum32())
	}
}

// isReceiver: a wireless receiver stays plugged in, so it says nothing about where its keyboard or mouse is. Neither does
// a touchscreen, which calls itself a mouse.
func (d Device) isReceiver() bool { return receiver.MatchString(d.Name) }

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
