package main

import (
	"context"
	"fmt"
	"log"
	"net"
	"reflect"
	"slices"
	"sync"
	"time"

	"github.com/emr/sidelong/agent/internal/input"
	"github.com/emr/sidelong/agent/internal/link"
	"github.com/emr/sidelong/agent/internal/monitor"
	"github.com/emr/sidelong/agent/internal/seat"
	"github.com/emr/sidelong/agent/internal/sessions"
)

// rules are what the Mac wants of this computer.
type rules struct {
	// Inputs is this computer's input on each shared monitor, by the monitor's key. Those monitors are watched, and
	// taken when a device arrives here while the Mac can't be reached.
	Inputs map[string]inputCode `json:"inputs,omitempty"`
	// Keys lists the keyboards on which a key press counts.
	Keys []string `json:"keys,omitempty"`
	// Receivers are the units of those that move between the computers, with a USB switch.
	Receivers []string `json:"receivers,omitempty"`
}

type inputCode struct {
	// Write selects it. Some monitors report another code than the one that selects an input.
	Write int `json:"write"`
	Read  int `json:"read"`
	// LG selects it on an LG monitor that ignores the standard command. 0: the standard one works.
	LG int `json:"lg,omitempty"`
}

type monitorState struct {
	monitor.Monitor
	Key string `json:"key"`
	// Input is what the monitor shows now; nil when it doesn't answer.
	Input *int `json:"input"`
}

type agent struct {
	config *config
	input  *input.Watcher

	mu       sync.Mutex
	conn     *link.Conn // nil while the Mac can't be reached
	devices  deviceList
	visited  []input.Device // came here while the Mac couldn't be reached
	monitors []monitorState
	sessions sessionList
	arrivals chan *link.Conn // connections from the Mac; nil when this agent doesn't listen
	listener net.Listener
	stopKeys chan struct{}
	keysDone chan struct{} // closed when the last WatchKeys has ended

	looking      sync.Mutex
	inBackground bool // another account of this computer is on the screen
	rests        bool // its agent does the work
}

type deviceList struct {
	List []input.Device `json:"list"`
	// Receivers of wireless keyboards and mice. They only tell something when they move themselves, with a USB switch.
	Receivers []input.Device `json:"receivers,omitempty"`
	// Settling: the computer just started or woke up, so devices come and go by themselves.
	Settling bool `json:"settling"`
	// Visited are the devices that came here while the Mac couldn't be reached, and have left again. One that woke the Mac up
	// may be among them.
	Visited []input.Device `json:"visited,omitempty"`
}

func (l deviceList) has(d input.Device) bool { return has(l.List, d) || has(l.Receivers, d) }

type sessionList struct {
	List  []sessions.Session `json:"list"`
	Tools []string           `json:"tools"`
}

func newAgent(c *config) *agent {
	a := &agent{config: c, devices: deviceList{List: []input.Device{}}}
	a.input = &input.Watcher{Changed: a.devicesChanged, IsBlind: a.isInBackground}
	return a
}

func (a *agent) run() {
	a.look()
	go func() {
		for {
			time.Sleep(time.Second)
			a.look()
		}
	}()
	a.waitForMac()
	go a.input.Run()
	go sessions.Run(func(all []sessions.Session, tools []string) {
		found := sessionList{all, tools}
		a.mu.Lock()
		a.sessions = found
		a.mu.Unlock()
		a.send("sessions", found)
	})
	go a.watchMonitors()
	a.applyKeys()
	if a.config.Listens {
		a.arrivals = make(chan *link.Conn)
		go a.listen()
		go a.announce()
	}
	wait := time.Second
	var next *link.Conn
	for {
		if next != nil && a.isResting() {
			next.Close()
			next = nil
		}
		a.waitForTurn()
		conn := next
		if next = nil; conn == nil {
			conn = a.connect()
		}
		if conn != nil {
			wait = time.Second
			log.Println("connected to", a.config.Mac.Name)
			a.serve(conn)
			log.Println("disconnected")
		}
		// The Mac takes the newest connection, so it may just have closed this one for another account's agent.
		a.look()
		pause := wait
		if a.isInBackground() {
			pause = max(pause, 3*time.Second) // the agent of the account on the screen may just have connected, and this one rests soon
		}
		select {
		case next = <-a.arrivals:
		case <-time.After(pause):
		}
		wait = min(wait*2, 15*time.Second)
		a.waitForMac()
	}
}

// look finds out who has the screen, every second and whenever it matters.
func (a *agent) look() {
	a.looking.Lock()
	defer a.looking.Unlock()
	a.took(seat.Look())
}

// took gets who has the screen. This computer has one port and one place in the workspace, so when another account's agent
// takes over, this one lets go of both.
func (a *agent) took(isHere, isTaken bool) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.inBackground == isHere || a.rests != isTaken {
		log.Printf("on the screen: %t, another account's agent does the work: %t", isHere, isTaken)
	}
	a.inBackground, a.rests = !isHere, isTaken
	if !a.rests {
		return
	}
	a.visited = nil
	if a.conn != nil {
		a.conn.Close()
	}
	if a.listener != nil {
		a.listener.Close()
	}
}

func (a *agent) isInBackground() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.inBackground
}

func (a *agent) isResting() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.rests
}

// waitForTurn returns once no other account's agent does the work. That one may have changed the file.
func (a *agent) waitForTurn() {
	if !a.isResting() {
		return
	}
	for a.isResting() {
		time.Sleep(500 * time.Millisecond)
	}
	a.waitForMac()
	if c, err := loadConfig(); err == nil {
		a.mu.Lock()
		keys := !slices.Equal(c.Rules.Keys, a.config.Rules.Keys)
		a.config.Rules = c.Rules
		a.mu.Unlock()
		if keys {
			a.applyKeys()
		}
	}
}

// listen takes connections from the Mac, whose own firewall keeps this agent out.
func (a *agent) listen() {
	for said := ""; ; time.Sleep(2 * time.Second) {
		if a.isResting() {
			continue
		}
		l, err := net.Listen("tcp4", fmt.Sprint(":", link.AgentPort))
		if err == nil {
			a.mu.Lock()
			if a.listener = l; a.rests {
				l.Close()
			}
			a.mu.Unlock()
			err = link.Serve(l, a.key, a.met)
			l.Close()
		}
		if now := err.Error(); now != said && !a.isResting() {
			log.Println(now)
			said = now
		}
	}
}

func (a *agent) key() link.Key {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.config.key()
}

func (a *agent) met(conn *link.Conn) {
	a.mu.Lock()
	isWanted := !a.rests && a.config.Mac != nil && samePeer(conn.PeerKey, a.config.Mac.Key)
	if isWanted && a.conn != nil {
		// The Mac restarted, and the old connection is dead. Or a second copy of Sidelong runs there: the first one stays.
		if isWanted = !a.conn.IsAlive(); isWanted {
			a.conn.Close()
		}
	}
	a.mu.Unlock()
	if isWanted {
		select {
		case a.arrivals <- conn:
			return
		case <-time.After(10 * time.Second):
		}
	}
	conn.Close()
}

// announce tells the Mac where to connect, as long as it hasn't.
func (a *agent) announce() {
	for {
		a.mu.Lock()
		isAlone, key := a.conn == nil && a.config.Mac != nil && !a.rests, a.config.Public
		a.mu.Unlock()
		if isAlone {
			link.Announce(key, false)
		}
		time.Sleep(4 * time.Second)
	}
}

// waitForMac returns once this computer is paired. "join" and "leave" change the file while this runs.
func (a *agent) waitForMac() {
	for said := false; ; {
		if c, err := loadConfig(); err != nil {
			log.Println(err)
		} else {
			a.mu.Lock()
			a.config.Private, a.config.Public, a.config.Mac, a.config.Listens = c.Private, c.Public, c.Mac, c.Listens
			a.mu.Unlock()
		}
		if a.config.Mac != nil {
			return
		}
		if !said {
			log.Println("not joined yet: run sidelong-agent join")
			said = true
			a.setRules(rules{})
		}
		time.Sleep(3 * time.Second)
	}
}

// connect tries the Mac's last address, then looks for it on the network. Only the paired Mac's key will do. When this agent
// listens, it mostly waits for the Mac instead.
func (a *agent) connect() *link.Conn {
	mac := a.config.Mac
	if a.arrivals != nil {
		select {
		case conn := <-a.arrivals:
			return conn
		case <-time.After(20 * time.Second):
		}
	}
	if a.isResting() {
		return nil
	}
	try := func(address string) *link.Conn {
		conn, err := link.Dial(address, a.config.key())
		if err != nil {
			return nil
		}
		if !samePeer(conn.PeerKey, mac.Key) {
			conn.Close()
			return nil
		}
		return conn
	}
	if conn := try(mac.Address); conn != nil || a.arrivals != nil {
		return conn
	}
	var conn *link.Conn
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	link.Find(ctx, func(m link.Mac) bool {
		if m.ID != link.KeyID(mac.Key) || m.Address == mac.Address {
			return false
		}
		if conn = try(m.Address); conn != nil {
			mac.Address = m.Address
			a.config.save()
		}
		return conn != nil
	})
	return conn
}

func (a *agent) serve(conn *link.Conn) {
	defer conn.Close()
	gone := func() {
		a.mu.Lock()
		a.conn = nil
		a.mu.Unlock()
	}
	defer gone()
	// The Mac takes the newest connection.
	if a.isResting() || conn.Send("hello", whoami()) != nil {
		return
	}
	go conn.KeepAlive()
	for {
		m, err := conn.Receive()
		if err != nil {
			return
		}
		switch m.Type {
		case "welcome":
			a.mu.Lock()
			if a.rests {
				a.mu.Unlock()
				return
			}
			a.conn = conn
			devices, monitors, found := a.devices, a.monitors, a.sessions
			for _, d := range a.visited {
				if !devices.has(d) {
					devices.Visited = append(devices.Visited, d)
				}
			}
			a.visited = nil
			a.mu.Unlock()
			// What's here already didn't just arrive.
			devices.Settling = true
			a.send("devices", devices)
			a.send("monitors", map[string]any{"list": monitors})
			if found.List != nil {
				a.send("sessions", found)
			}
		case "refuse", "closed":
			// The Mac forgot this computer, so its monitors are none of this agent's business any more. It can be added
			// again, so keep trying, slowly.
			gone()
			a.setRules(rules{})
			time.Sleep(time.Minute)
			return
		case "rules":
			var r rules
			if m.Decode(&r) == nil {
				a.setRules(r)
			}
		case "switch":
			var body struct {
				Monitor  string
				Code, LG int
			}
			if m.Decode(&body) == nil {
				go a.switchMonitor(body.Monitor, body.Code, body.LG)
			}
		case "send":
			var body struct {
				Device string
				Host   int
			}
			if m.Decode(&body) == nil {
				go func() {
					if err := a.input.Send(body.Device, body.Host); err != nil {
						log.Println(body.Device, err)
						a.send("stayed", map[string]string{"device": body.Device})
					}
				}()
			}
		}
	}
}

func (a *agent) send(kind string, body any) bool {
	a.mu.Lock()
	conn := a.conn
	a.mu.Unlock()
	return conn != nil && conn.Send(kind, body) == nil
}

func (a *agent) setRules(r rules) {
	a.mu.Lock()
	same := reflect.DeepEqual(r, a.config.Rules)
	keys := !slices.Equal(r.Keys, a.config.Rules.Keys)
	a.config.Rules = r
	a.mu.Unlock()
	if !same {
		if err := a.config.save(); err != nil {
			log.Println(err)
		}
	}
	if keys {
		a.applyKeys()
	}
}

func (a *agent) applyKeys() {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.stopKeys != nil {
		close(a.stopKeys)
	}
	stop, done, before, keys := make(chan struct{}), make(chan struct{}), a.keysDone, a.config.Rules.Keys
	a.stopKeys, a.keysDone = stop, done
	go func() {
		defer close(done)
		if before != nil {
			<-before // Windows only has one such watcher per program
		}
		a.input.WatchKeys(keys, func(id string) {
			if !a.send("key", map[string]string{"device": id}) {
				a.take()
			}
		}, stop)
	}()
}

func has(list []input.Device, d input.Device) bool {
	return slices.ContainsFunc(list, func(o input.Device) bool { return o.ID == d.ID })
}

func (a *agent) devicesChanged(list []input.Device, settling bool) {
	now := deviceList{List: []input.Device{}, Settling: settling}
	for _, d := range list {
		if d.IsReceiver {
			now.Receivers = append(now.Receivers, d)
		} else {
			now.List = append(now.List, d)
		}
	}
	log.Println(len(now.List), "keyboards and mice here")
	a.mu.Lock()
	before, moving := a.devices, a.config.Rules.Receivers
	a.devices = now
	if a.conn == nil && !settling {
		for _, d := range list {
			if !before.has(d) && !has(a.visited, d) {
				a.visited = append(a.visited, d)
			}
		}
	}
	a.mu.Unlock()
	if a.send("devices", now) || settling {
		return
	}
	for _, d := range list {
		if !before.has(d) && (!d.IsReceiver || slices.ContainsFunc(moving, d.Is)) {
			a.take()
			return
		}
	}
}

// take brings the shared monitors here without the Mac, which is asleep or gone. With it, the Mac decides.
func (a *agent) take() {
	a.mu.Lock()
	inputs, monitors := a.config.Rules.Inputs, a.monitors
	a.mu.Unlock()
	for key, in := range inputs {
		isHere := slices.ContainsFunc(monitors, func(m monitorState) bool {
			return m.Key == key && m.Input != nil && *m.Input == in.Read
		})
		if !isHere {
			a.switchMonitor(key, in.Write, in.LG)
		}
	}
}

func (a *agent) switchMonitor(key string, code, lg int) {
	for _, m := range monitor.List() {
		if m.Key() == key {
			if err := m.Switch(code, lg); err != nil {
				log.Println(m.Name, err)
			}
		}
	}
}

// watchMonitors lists the monitors every few seconds, and reads the shared ones' input every second, so Sidelong notices
// when someone uses the monitor's own buttons.
func (a *agent) watchMonitors() {
	var list []monitor.Monitor
	inputs, misses := map[string]*int{}, map[string]int{}
	last, wasBlind := time.Now().Round(0), false
	for tick := 0; ; tick++ {
		if now := time.Now().Round(0); now.Sub(last) > 30*time.Second {
			clear(inputs) // the computer slept, and the monitor may have been switched meanwhile
		}
		last = time.Now().Round(0)
		isBlind := a.isInBackground()
		if isBlind {
			list = nil
			clear(inputs)
		} else if tick%5 == 0 || wasBlind {
			list = monitor.List()
		}
		wasBlind = isBlind
		a.mu.Lock()
		shared := a.config.Rules.Inputs
		a.mu.Unlock()
		now := []monitorState{}
		for _, m := range list {
			key := m.Key()
			// The others are read now and then: while Sidelong sets one up, it wants to know its input too.
			if _, ok := shared[key]; ok || tick%2 == 0 {
				if code, err := m.Input(); err == nil {
					inputs[key], misses[key] = &code, 0
				} else if misses[key]++; misses[key] >= 3 {
					// One lost answer is normal. More, and the last one may not be true any more.
					inputs[key] = nil
				}
			}
			now = append(now, monitorState{m, key, inputs[key]})
		}
		a.mu.Lock()
		same := reflect.DeepEqual(now, a.monitors)
		a.monitors = now
		a.mu.Unlock()
		if !same {
			for _, m := range now {
				if m.Input != nil {
					log.Println(m.Name, "shows input", *m.Input)
				} else {
					log.Println(m.Name, "doesn't answer")
				}
			}
			a.send("monitors", map[string]any{"list": now})
		}
		time.Sleep(time.Second)
	}
}
