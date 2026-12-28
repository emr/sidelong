package input

import (
	"slices"
	"strings"
	"sync"
	"time"
)

// Watcher keeps the list current. Its functions can be called from any goroutine.
type Watcher struct {
	// Changed gets the new list. While `settling`, just after the start or after sleep, devices come and go by themselves.
	Changed func(list []Device, settling bool)
	// IsBlind tells whether the system only shows this program what was there before; nil if it never does that.
	IsBlind func() bool

	mu         sync.Mutex
	list       []Device
	details    map[string]Device    // Unit, Hosts and Host by ID, so a device that comes back is known at once
	asking     map[string]int       // tries left, by ID: two conversations with one device would take each other's answers
	receivers  map[string]*follower // by their channel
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
	w.details, w.asking, w.receivers = map[string]Device{}, map[string]int{}, map[string]*follower{}
	w.settled = time.Now().Add(settleAtStart)
	last, wall, wasBlind := "", time.Now().Round(0), false
	for {
		if now := time.Now().Round(0); now.Sub(wall) > 10*time.Second {
			w.mu.Lock()
			w.settled = time.Now().Add(settleAwake) // the clock jumped: the computer slept
			w.mu.Unlock()
		}
		wall = time.Now().Round(0)
		if isBlind := w.isBlind(); isBlind != wasBlind {
			w.mu.Lock()
			w.settled = time.Now().Add(settleAtStart)
			w.mu.Unlock()
			last, wasBlind = "", isBlind
		}
		if now := fingerprint(); now != last {
			last = now
			w.refresh()
		}
		time.Sleep(pollEvery)
	}
}

func (w *Watcher) isBlind() bool { return w.IsBlind != nil && w.IsBlind() }

func (w *Watcher) look() []Device {
	if w.isBlind() {
		return nil
	}
	return list()
}

func (w *Watcher) refresh() {
	w.refreshing.Lock() // so an older list never comes after a newer one
	defer w.refreshing.Unlock()
	list := w.look()
	w.mu.Lock()
	var unknown []Device
	plugged := map[string]bool{}
	for i, d := range list {
		if d.IsReceiver {
			if d.hidpp != "" {
				plugged[d.hidpp] = true
				devices, tells := w.behind(d)
				list = append(list, devices...)
				list[i].Tells = tells
			}
		} else if known, ok := w.details[d.ID]; ok {
			list[i].Unit, list[i].Hosts, list[i].Host, list[i].about = known.Unit, known.Hosts, known.Host, known.about
		} else if d.hidpp != "" {
			if w.asking[d.ID] == 0 {
				unknown = append(unknown, d)
			}
			w.asking[d.ID] = 5 // also for one that's being asked: it may just have come back
		}
	}
	for path := range w.receivers {
		if !plugged[path] {
			delete(w.receivers, path) // its follower notices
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
		go w.ask(d.ID)
	}
}

// behind returns the devices on a receiver, as far as it has told. The caller has the lock.
func (w *Watcher) behind(d Device) (devices []Device, tells bool) {
	if f := w.receivers[d.hidpp]; f != nil {
		return d.withKeys(f.devices), f.tells
	}
	f := newFollower()
	w.receivers[d.hidpp] = f
	isPlugged := func() bool {
		w.mu.Lock()
		defer w.mu.Unlock()
		return w.receivers[d.hidpp] == f
	}
	go f.follow(d, isPlugged, func(devices []Device) {
		w.mu.Lock()
		f.devices, f.tells = devices, f.tells || devices != nil
		w.mu.Unlock()
		w.refresh()
	})
	return nil, false
}

// withKeys adds how to notice key presses on what's behind this receiver.
func (d Device) withKeys(devices []Device) []Device {
	devices = slices.Clone(devices)
	keyboards := 0
	for i, x := range devices {
		if x.Kind == "keyboard" {
			keyboards++
			devices[i].keys = d.keysBehind[x.number]
		}
	}
	for i, x := range devices {
		if x.Kind == "keyboard" && x.keys == nil && keyboards == 1 {
			devices[i].keys = d.keys
		}
	}
	return devices
}

// ask gets a Logitech device's own number and channel. It may need a moment after connecting.
func (w *Watcher) ask(id string) {
	for {
		d, isHere := w.find(id) // each time, because it can come back on another path
		err := errGone
		if isHere {
			err = d.describe()
		}
		w.mu.Lock()
		if w.asking[id]--; err == nil {
			w.details[id], w.asking[id] = d, 0
		}
		left := w.asking[id]
		w.mu.Unlock()
		if err == nil {
			w.refresh()
		}
		if left == 0 {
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
		if x.ID != y.ID || x.Name != y.Name || x.Unit != y.Unit || x.Hosts != y.Hosts || x.Host != y.Host || x.Tells != y.Tells {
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
	if d.receiver == "" {
		return d.send(host)
	}
	w.mu.Lock()
	f := w.receivers[d.receiver]
	w.mu.Unlock()
	if f == nil {
		return errGone
	}
	return f.send(d.number, host)
}

// keyboard finds the one whose key presses come from here. A receiver comes before what's on it, which counts.
func (w *Watcher) keyboard(path string) (id string) {
	w.mu.Lock()
	defer w.mu.Unlock()
	for _, d := range w.list {
		if slices.ContainsFunc(d.keys, func(p string) bool { return strings.EqualFold(p, path) }) {
			id = d.ID
		}
	}
	return id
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
	for i, d := range all {
		if d.IsReceiver && d.hidpp != "" {
			all = append(all, d.behind()...)
		} else if d.hidpp != "" {
			all[i].describe()
		}
	}
	return all
}

// behind returns the devices on a receiver once.
func (d Device) behind() []Device {
	parts, err := openParts(d)
	if err != nil {
		return nil
	}
	w := newWire(parts, nil)
	defer w.close()
	r := newReceiver(w)
	if r.start(true) != nil {
		return nil
	}
	for end := time.Now().Add(2 * time.Second); time.Now().Before(end) && (len(r.asked) > 0 || time.Until(end) > 1500*time.Millisecond); {
		if r.wait(300*time.Millisecond) != nil {
			break
		}
	}
	return r.list(d)
}
