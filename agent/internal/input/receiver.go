package input

import (
	"errors"
	"maps"
	"slices"
	"sync"
	"time"
)

// receiver is a Logitech receiver (Bolt, Unifying or Lightspeed) and the devices on it. One goroutine runs it.
type receiver struct {
	c channel
	// devices are those that are switched on and on this computer, by their number.
	devices map[byte]description
	// asked are those that still have to say what they are, and how often they were asked.
	asked map[byte]int
	// paired is what the receiver itself knows of them.
	paired map[byte]pairedDevice
}

type pairedDevice struct {
	kind    string
	product int
}

func newReceiver(c channel) *receiver {
	return &receiver{c: c, devices: map[byte]description{}, asked: map[byte]int{}, paired: map[byte]pairedDevice{}}
}

// start has it tell which devices are here, now and each time that changes. It forgets this without power, and what it tells
// can get lost.
func (r *receiver) start() error {
	const notifications, connection, read, write = 0x00, 0x02, 0x81, 0x80
	flags, err := r.register(read, notifications, 0, 0, 0)
	if err != nil {
		return err
	}
	if flags[1]&1 == 0 {
		// The others belong to other programs.
		if _, err = r.register(write, notifications, flags[0], flags[1]|1, flags[2]); err != nil {
			return err
		}
	}
	_, err = r.register(write, connection, 2, 0, 0)
	return err
}

func (r *receiver) register(action, number byte, body ...byte) ([]byte, error) {
	if err := r.c.write(append([]byte{shortReport, own, action, number}, body...)); err != nil {
		return nil, err
	}
	for end := time.Now().Add(time.Second); time.Now().Before(end); {
		a, err := r.c.read(time.Until(end))
		switch {
		case err != nil:
			return nil, err
		case len(a) < shortLength:
		case a[1] != own:
			r.heard(a)
		case a[2] == action && a[3] == number:
			return a[4:7], nil
		case a[2] == 0x8F && a[3] == action && a[4] == number:
			return nil, errCannotMove
		}
	}
	return nil, errSilent
}

// wait returns once it has told something, or after so long.
func (r *receiver) wait(timeout time.Duration) error {
	if len(r.asked) > 0 {
		timeout = min(timeout, time.Second)
	}
	report, err := r.c.read(timeout)
	if err != nil {
		return err
	}
	r.heard(report)
	for _, device := range slices.Sorted(maps.Keys(r.asked)) {
		d, err := r.describe(device)
		times, isHere := r.asked[device]
		switch {
		case !isHere: // it left meanwhile
		case err == nil:
			delete(r.asked, device)
			r.devices[device] = d
		case errors.Is(err, errGone) || errors.Is(err, errSilent) && times == 5:
			delete(r.asked, device)
		case errors.Is(err, errSilent):
			r.asked[device]++ // it may need a moment
		default:
			return err
		}
	}
	return nil
}

func (r *receiver) describe(device byte) (description, error) {
	d, err := talk{r.c, device, r.heard}.describe()
	if errors.Is(err, errCannotMove) {
		d, err = description{}, nil // one of the first version tells nothing, but the receiver does
	}
	if known, ok := r.paired[device]; ok {
		d.product = known.product
		if known.kind != "" {
			d.kind = known.kind
		}
	}
	return d, err
}

func (r *receiver) heard(a []byte) {
	if len(a) < shortLength || a[1] < 1 || a[1] > 15 {
		return
	}
	isHere := false
	switch {
	case a[0] == shortReport && a[2] == 0x41:
		isHere = a[4]&0x40 == 0
		kinds := map[byte]string{1: "keyboard", 2: "mouse", 3: "keyboard", 8: "mouse", 9: "mouse"}
		r.paired[a[1]] = pairedDevice{kinds[a[4]&0x0F], int(a[5]) | int(a[6])<<8}
	case a[0] == shortReport && a[2] == 0x40: // not paired any more
	case a[0] == 0x20 && a[2] == 0x42: // as it tells it while Linux's driver has it
		isHere = a[3]&1 == 0
	default:
		return
	}
	device := a[1]
	if !isHere {
		delete(r.devices, device)
		delete(r.asked, device)
		return
	}
	_, isKnown := r.devices[device]
	if _, isAsked := r.asked[device]; !isKnown && !isAsked {
		r.asked[device] = 0
	}
}

// send sends a device to another of its computers, and waits until it has left.
func (r *receiver) send(device byte, host int) error {
	d, ok := r.devices[device]
	if !ok {
		return errGone
	}
	if d.empty[host] {
		// It may have been paired since.
		var err error
		if d, err = r.describe(device); err != nil {
			return err
		}
		if _, ok := r.devices[device]; !ok {
			return errGone
		}
		r.devices[device] = d
	}
	if host < 0 || host >= d.hosts || d.empty[host] {
		return errCannotMove
	}
	for range 3 {
		if err := (talk{r.c, device, nil}).change(host, d.changer); err != nil {
			return err
		}
		for end := time.Now().Add(700 * time.Millisecond); time.Now().Before(end); {
			if err := r.wait(time.Until(end)); err != nil {
				return err
			}
			if _, isHere := r.devices[device]; !isHere {
				return nil
			}
		}
	}
	return errCannotMove
}

// list is what the Mac should see of its devices.
func (r *receiver) list(path string) []Device {
	all := []Device{}
	for _, number := range slices.Sorted(maps.Keys(r.devices)) {
		about := r.devices[number]
		if about.kind == "" && about.hosts == 0 {
			continue
		}
		d := Device{Kind: about.kind, Name: about.name, Bus: "receiver", Vendor: logitech, Product: about.product, Unit: about.unit,
			Hosts: about.hosts, Host: about.host, receiver: path, number: number}
		if d.Kind == "" {
			d.Kind = "mouse"
		}
		d.ID = "receiver:" + d.Unit
		if d.Unit == "" {
			d.ID += hash(path) + ":" + string('0'+rune(number))
		}
		all = append(all, d)
	}
	return all
}

// wire is an open receiver. Waiting for what it says ends early when there's a job.
type wire struct {
	parts   []channel // Windows has one for each length of message, the short ones first
	reports chan []byte
	failed  chan struct{}
	done    chan struct{}
	pumps   sync.WaitGroup
	jobs    <-chan job
	waiting []job
}

func newWire(parts []channel, jobs <-chan job) *wire {
	w := &wire{parts: parts, jobs: jobs, reports: make(chan []byte, 64), failed: make(chan struct{}), done: make(chan struct{})}
	var once sync.Once
	for _, c := range parts {
		w.pumps.Go(func() {
			for {
				r, err := c.read(time.Second)
				if err != nil {
					once.Do(func() { close(w.failed) })
					return
				}
				if r != nil {
					select {
					case w.reports <- r:
					case <-w.done:
					}
				}
				select {
				case <-w.done:
					return
				default:
				}
			}
		})
	}
	return w
}

func (w *wire) close() {
	close(w.done)
	w.pumps.Wait() // nothing may use what's closed next
	for _, c := range w.parts {
		c.close()
	}
}

func (w *wire) write(report []byte) error {
	if report[0] == shortReport {
		return w.parts[0].write(report)
	}
	return w.parts[len(w.parts)-1].write(report)
}

func (w *wire) read(timeout time.Duration) ([]byte, error) {
	select {
	case r := <-w.reports:
		return r, nil
	case <-w.failed:
		return nil, errGone
	case j := <-w.jobs:
		w.waiting = append(w.waiting, j)
	case <-time.After(timeout):
	}
	return nil, nil
}

// follower keeps a receiver open as long as it's plugged in.
type follower struct {
	devices []Device
	tells   bool // it has told something
	jobs    chan job
	over    chan struct{}
}

type job struct {
	device byte
	host   int
	result chan error
}

func newFollower() *follower { return &follower{jobs: make(chan job), over: make(chan struct{})} }

func (f *follower) send(device byte, host int) error {
	j := job{device, host, make(chan error, 1)}
	timeout := time.After(5 * time.Second)
	select {
	case f.jobs <- j:
	case <-f.over:
		return errGone
	case <-timeout:
		return errSilent
	}
	select {
	case err := <-j.result:
		return err
	case <-timeout:
		return errSilent
	}
}

// Tests put a made-up receiver here.
var openParts = openReceiver

// follow gives `told` the receiver's devices, each time that changes, and nil while it can't tell.
func (f *follower) follow(d Device, isPlugged func() bool, told func([]Device)) {
	defer close(f.over)
	for failures := 0; isPlugged(); {
		f.listen(d, told, func() { failures = 0 })
		told(nil)
		// It may need a moment after it was plugged in.
		failures++
		pause := time.Second
		if failures >= 5 {
			pause = 15 * time.Second
		}
		time.Sleep(pause)
	}
}

func (f *follower) listen(d Device, told func([]Device), works func()) error {
	parts, err := openParts(d)
	if err != nil {
		return err
	}
	w := newWire(parts, f.jobs)
	defer w.close()
	r := newReceiver(w)
	var before []Device
	for asked := (time.Time{}); ; {
		// What it tells by itself can get lost, and it may have been without power while the computer slept. That's why it's the
		// time of day.
		if now := time.Now().Round(0); now.Sub(asked) > time.Minute {
			if err := r.start(); err != nil {
				return err
			}
			asked = now
			works()
		}
		if before != nil {
			if err := r.wait(5 * time.Second); err != nil {
				return err
			}
		}
		for ; len(w.waiting) > 0; w.waiting = w.waiting[1:] {
			j := w.waiting[0]
			j.result <- r.send(j.device, j.host)
		}
		if now := r.list(d.hidpp); before == nil || !equal(now, before) {
			told(now)
			before = now
		}
	}
}
