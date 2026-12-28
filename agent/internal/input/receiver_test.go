package input

import (
	"errors"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// fakeReceiver is a receiver with a keyboard (1), a mouse (2), an older mouse without Easy-Switch (3) and one that only speaks the
// first version of the protocol (4).
type fakeReceiver struct {
	mu        sync.Mutex
	reports   chan []byte
	flags     [3]byte
	devices   map[byte]*fakeDevice
	unplugged bool
	missed    int // so many questions to the receiver itself get lost
	busyUntil time.Time
	announced int // how often it was asked to say who's here
}

type fakeDevice struct {
	name    string
	kind    byte
	unit    byte
	hosts   []byte // 1: paired
	host    int
	isHere  bool
	ignores int // so many orders to leave
	busy    int // so many questions it has no time for
	sentTo  int
}

func newFakeReceiver() *fakeReceiver {
	return &fakeReceiver{reports: make(chan []byte, 256), flags: [3]byte{0x10, 0, 0}, devices: map[byte]*fakeDevice{
		1: {name: "MX Keys S", unit: 0x11, hosts: []byte{1, 1, 0}, isHere: true, sentTo: -1},
		2: {name: "Wireless Mouse MX Master 3S", kind: 3, unit: 0x22, hosts: []byte{1, 1, 1}, host: 0, isHere: true, sentTo: -1},
		3: {name: "Wireless Mouse M185", kind: 3, unit: 0x33, isHere: true, sentTo: -1},
		4: {kind: 3, unit: 0x44, isHere: true, sentTo: -1},
	}}
}

func (f *fakeReceiver) close() {}

func (f *fakeReceiver) read(timeout time.Duration) ([]byte, error) {
	select {
	case r := <-f.reports:
		if r == nil {
			return nil, errGone
		}
		return r, nil
	case <-time.After(timeout):
		return nil, nil
	}
}

func (f *fakeReceiver) say(kind byte, r ...byte) {
	length := longLength
	if kind == shortReport {
		length = shortLength
	}
	f.reports <- append(append([]byte{kind}, r...), make([]byte, length-1-len(r))...)
}

// tell says whether a device is here, if it was asked to.
func (f *fakeReceiver) tell(number byte) {
	d := f.devices[number]
	kind := byte(2)
	if d.kind == 0 {
		kind = 1
	}
	if !d.isHere {
		kind |= 0x40
	}
	if f.flags[1]&1 == 1 {
		f.say(shortReport, number, 0x41, 0x10, kind, d.unit, 0xB0)
	}
}

func (f *fakeReceiver) turn(number byte, isHere bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.devices[number].isHere = isHere
	f.tell(number)
}

func (f *fakeReceiver) write(r []byte) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.unplugged {
		return errGone
	}
	if r[0] == shortReport && r[1] == own {
		if len(r) != shortLength {
			return errors.New("bad report")
		}
		if f.missed > 0 {
			f.missed--
			return nil
		}
		if time.Now().Before(f.busyUntil) {
			f.say(shortReport, own, 0x8F, r[2], r[3], 0x07)
			return nil
		}
		switch {
		case r[2] == 0x81 && r[3] == 0x00:
			f.say(shortReport, own, 0x81, 0x00, f.flags[0], f.flags[1], f.flags[2])
		case r[2] == 0x80 && r[3] == 0x00:
			f.flags = [3]byte(r[4:7])
			f.say(shortReport, own, 0x80, 0x00)
		case r[2] == 0x80 && r[3] == 0x02:
			f.announced++
			f.tell(1) // some come before the answer
			f.say(shortReport, own, 0x80, 0x02)
			f.tell(2)
			f.tell(3)
			f.tell(4)
		}
		return nil
	}
	d, number, feature, call := f.devices[r[1]], r[1], r[2], r[3]
	if d == nil || !d.isHere {
		f.say(shortReport, number, 0x8F, feature, call, 0x09)
		return nil
	}
	if d.busy > 0 {
		d.busy--
		f.say(shortReport, number, 0x8F, feature, call, 0x07)
		return nil
	}
	if d.name == "" {
		if r[0] == shortReport { // it doesn't hear the long ones
			f.say(shortReport, number, 0x8F, feature, call, 0x01)
		}
		return nil
	}
	const info, name, change, hosts = 2, 3, 10, 11
	answer := func(body ...byte) { f.say(longReport, append([]byte{number, feature, call}, body...)...) }
	switch function := call >> 4; {
	case feature == 0 && function == 1:
		answer(4, 5, r[6])
	case feature == 0:
		has := map[int]byte{featureInfo: info, featureName: name, featureChangeHost: change, featureHosts: hosts}
		if len(d.hosts) == 0 {
			delete(has, featureChangeHost)
		}
		answer(has[int(r[4])<<8|int(r[5])])
	case feature == info:
		answer(3, d.unit, 0, 0, 1, 0, 2, 0xB0, d.unit)
	case feature == name && function == 0:
		answer(byte(len(d.name)))
	case feature == name && function == 1:
		answer([]byte(d.name[r[4]:min(len(d.name), int(r[4])+16)])...)
	case feature == name:
		answer(d.kind)
	case feature == change && function == 0:
		answer(byte(len(d.hosts)), byte(d.host))
	case feature == hosts:
		answer(r[4], d.hosts[r[4]])
	case feature == change:
		if d.ignores > 0 {
			d.ignores--
			return nil
		}
		d.sentTo, d.isHere = int(r[4]), false
		f.tell(number)
	}
	return nil
}

func settle(t *testing.T, r *receiver) {
	t.Helper()
	for range 10 {
		if err := r.wait(10 * time.Millisecond); err != nil {
			t.Fatal(err)
		}
	}
}

func TestReceiver(t *testing.T) {
	f := newFakeReceiver()
	r := newReceiver(f)
	if err := r.start(true); err != nil {
		t.Fatal(err)
	}
	settle(t, r)
	if f.flags != [3]byte{0x10, 1, 0} {
		t.Error("other programs' flags", f.flags)
	}
	list := r.list(Device{hidpp: "/dev/hidraw7", place: "usb-1"})
	if same := r.list(Device{hidpp: "/dev/hidraw9", place: "usb-1"}); !equal(list, same) {
		t.Error("its number changes with each start")
	}
	if len(list) != 4 {
		t.Fatalf("%+v", list)
	}
	k, m := list[0], list[1]
	if k.Kind != "keyboard" || k.Name != "MX Keys S" || k.Bus != "receiver" || k.Hosts != 3 || k.Host != 0 || k.Unit != "11000001-b01100000000" {
		t.Errorf("%+v", k)
	}
	if m.Kind != "mouse" || m.Name != "MX Master 3S" || m.ID == k.ID || m.Product != 0xB022 {
		t.Errorf("%+v", m)
	}
	if o := list[2]; o.Kind != "mouse" || o.Name != "M185" || o.Hosts != 0 || o.Unit == "" {
		t.Errorf("%+v", o)
	}
	if o := list[3]; o.Kind != "mouse" || o.Name != "" || o.Product != 0xB044 || o.ID == "receiver:" {
		t.Errorf("%+v", o)
	}

	// It leaves with its own button, and comes back. Linux's driver has the receiver tell it another way.
	f.turn(2, false)
	settle(t, r)
	if len(r.list(Device{})) != 3 {
		t.Error("it left")
	}
	f.turn(2, true)
	settle(t, r)
	if len(r.list(Device{})) != 4 {
		t.Error("it came back")
	}
	r.heard([]byte{0x20, 2, 0x42, 1, 0, 0, 0})
	if len(r.list(Device{})) != 3 {
		t.Error("it left again")
	}
	r.heard([]byte{0x20, 2, 0x42, 0, 0, 0, 0})
	settle(t, r)

	// The mouse only obeys the second time.
	f.devices[2].ignores = 1
	if err := r.send(2, 1); err != nil || f.devices[2].sentTo != 1 || len(r.list(Device{})) != 3 {
		t.Error(err, f.devices[2].sentTo)
	}
	if err := r.send(2, 1); !errors.Is(err, errGone) {
		t.Error(err)
	}

	// The keyboard would be lost on a slot that's empty, until it's paired.
	if err := r.send(1, 2); !errors.Is(err, errCannotMove) || f.devices[1].sentTo != -1 {
		t.Error(err)
	}
	f.devices[1].hosts[2] = 1
	if err := r.send(1, 2); err != nil || f.devices[1].sentTo != 2 {
		t.Error(err)
	}
	if err := r.send(3, 1); !errors.Is(err, errCannotMove) {
		t.Error("it has no other computer", err)
	}
}

func TestReceiverIsAskedAgain(t *testing.T) {
	f := newFakeReceiver()
	f.missed = 1
	f.devices[1].busy = 1
	r := newReceiver(f)
	if err := r.start(true); err != nil {
		t.Fatal(err)
	}
	settle(t, r)
	if _, ok := r.devices[1]; ok || len(r.devices) != 3 {
		t.Errorf("%+v", r.devices)
	}
	time.Sleep(time.Second)
	settle(t, r)
	if r.devices[1].hosts != 3 {
		t.Error("it was only busy")
	}
	// It's here but asleep, until someone uses it.
	delete(r.devices, 1)
	r.asked[1] = question{6, time.Now().Add(time.Minute)}
	settle(t, r)
	if len(r.devices) != 3 {
		t.Error("it can't be listed yet")
	}
	f.turn(1, true)
	settle(t, r)
	if len(r.devices) != 4 {
		t.Error("it woke up")
	}
	// Every minute, which doesn't disturb the devices.
	f.missed = 1
	if err := r.start(false); err != nil || f.announced != 1 {
		t.Error(err, f.announced)
	}
	f.busyUntil = time.Now().Add(100 * time.Millisecond)
	for range 20 {
		f.say(0x20, 2, 0x02) // the mouse moves meanwhile
	}
	if err := r.start(false); err != nil {
		t.Error(err)
	}
	// Another program turned it off, or it had no power.
	f.flags = [3]byte{}
	if err := r.start(false); err != nil || f.announced != 2 {
		t.Error(err, f.announced)
	}
	f.missed = 3
	if err := r.start(false); !errors.Is(err, errSilent) {
		t.Error(err)
	}
}

// Windows and some of Linux's drivers have one source of key presses for all that's on a receiver.
func TestKeyboard(t *testing.T) {
	on := Device{ID: "r", IsReceiver: true, keys: []string{"K"}}
	w := &Watcher{list: []Device{on}}
	if w.keyboard("k") != "r" || w.keyboard("x") != "" {
		t.Error("it isn't listed yet")
	}
	w.list = []Device{on, {ID: "a", keys: []string{"K"}}}
	if w.keyboard("k") != "a" {
		t.Error("the one that's on it counts")
	}
}

func TestFollower(t *testing.T) {
	f := newFakeReceiver()
	openParts = func(Device) ([]channel, error) { return []channel{f}, nil }
	defer func() { openParts = openReceiver }()
	told := make(chan []Device, 16)
	follower := newFollower()
	go follower.follow(Device{hidpp: "x"}, func(d []Device) { told <- d })
	wait := func(count int) []Device {
		t.Helper()
		for {
			select {
			case d := <-told:
				if len(d) == count {
					return d
				}
			case <-time.After(5 * time.Second):
				t.Fatal("it didn't tell")
			}
		}
	}
	list := wait(4)

	// It's waiting for what the receiver says, but does this at once.
	started := time.Now()
	if err := follower.send(list[1].number, 2); err != nil || time.Since(started) > time.Second {
		t.Error(err, time.Since(started))
	}
	wait(3)

	f.mu.Lock()
	f.unplugged = true
	f.mu.Unlock()
	close(follower.dropped)
	f.reports <- nil
	wait(0)
	<-follower.over
	if err := follower.send(1, 1); !errors.Is(err, errGone) {
		t.Error(err)
	}
}

// counted tells how many receivers are open.
type counted struct {
	*fakeReceiver
	open *atomic.Int32
}

func (c counted) close() { c.open.Add(-1) }

func TestAnotherAccountOnTheScreen(t *testing.T) {
	var open atomic.Int32
	openParts = func(Device) ([]channel, error) {
		open.Add(1)
		return []channel{counted{newFakeReceiver(), &open}}, nil
	}
	listAll = func() []Device { return []Device{{ID: "r", IsReceiver: true, hidpp: "x"}, {ID: "m", Kind: "mouse"}} }
	defer func() { openParts, listAll = openReceiver, list }()
	var isBlind atomic.Bool
	type change struct {
		count    int
		settling bool
	}
	changes := make(chan change, 64)
	w := &Watcher{
		Changed:   func(list []Device, settling bool) { changes <- change{len(list), settling} },
		IsBlind:   isBlind.Load,
		receivers: map[string]*follower{},
	}
	wait := func(count int) {
		t.Helper()
		for {
			select {
			case c := <-changes:
				if !c.settling {
					t.Fatal("nothing came or left by itself")
				}
				if c.count == count {
					return
				}
			case <-time.After(5 * time.Second):
				t.Fatal("it didn't tell")
			}
		}
	}
	for range 3 {
		w.mu.Lock()
		w.settled = time.Time{}
		w.wasBlind = !isBlind.Load()
		w.mu.Unlock()
		w.refresh()
		wait(6)
		isBlind.Store(true)
		w.mu.Lock()
		w.settled = time.Time{}
		f := w.receivers["x"]
		w.mu.Unlock()
		w.refresh()
		wait(0)
		select {
		case <-f.over:
		case <-time.After(5 * time.Second):
			t.Fatal("it's still followed")
		}
		if n := open.Load(); n != 0 {
			t.Fatal(n, "still open")
		}
		isBlind.Store(false)
	}
}

func TestWithKeys(t *testing.T) {
	d := Device{keys: []string{"all"}, keysBehind: map[byte][]string{1: {"one"}}}
	mouse, a, b := Device{Kind: "mouse", number: 3}, Device{Kind: "keyboard", number: 1}, Device{Kind: "keyboard", number: 2}
	if x := d.withKeys([]Device{a, mouse}); x[0].keys[0] != "one" || x[1].keys != nil {
		t.Error(x)
	}
	if x := d.withKeys([]Device{b, mouse}); x[0].keys[0] != "all" || x[1].keys != nil {
		t.Error(x)
	}
	// It could be either.
	if x := d.withKeys([]Device{a, b}); x[1].keys != nil {
		t.Error(x)
	}
}
