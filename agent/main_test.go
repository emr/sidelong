package main

import (
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/emr/sidelong/agent/internal/input"
	"github.com/emr/sidelong/agent/internal/link"
)

// fakeMac answers one agent with `talk`.
func fakeMac(t *testing.T, key link.Key, talk func(*link.Conn)) *link.Conn {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		defer l.Close()
		if c, err := l.Accept(); err == nil {
			if conn, err := link.Accept(c, key); err == nil {
				defer conn.Close()
				talk(conn)
			}
		}
	}()
	own, _ := link.NewKey()
	conn, err := link.Dial(l.Addr().String(), own)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	return conn
}

func TestOnlyADeadConnectionIsReplaced(t *testing.T) {
	key, _ := link.NewKey()
	a := newAgent(&config{Mac: &pairedMac{Key: key.Public}})
	a.arrivals = make(chan *link.Conn, 1)
	silent := func(c *link.Conn) { c.Receive() }
	first := fakeMac(t, key, silent)
	a.met(first)
	if <-a.arrivals != first {
		t.Fatal("the Mac was turned away")
	}
	a.conn = first
	// A second copy of Sidelong on the same Mac.
	a.met(fakeMac(t, key, silent))
	stranger, _ := link.NewKey()
	a.met(fakeMac(t, stranger, silent))
	if len(a.arrivals) != 0 || !first.IsAlive() {
		t.Fatal("the connection was replaced")
	}
	first.Silence(time.Minute)
	last := fakeMac(t, key, silent)
	a.met(last)
	if len(a.arrivals) != 1 || first.Send("ping", nil) == nil {
		t.Fatal("the dead connection stayed")
	}
}

func TestReceiversAreAListOfTheirOwn(t *testing.T) {
	a := newAgent(&config{})
	mouse, receiver := input.Device{ID: "m"}, input.Device{ID: "r", IsReceiver: true}
	a.devicesChanged([]input.Device{mouse, receiver}, true)
	if len(a.devices.List) != 1 || len(a.devices.Receivers) != 1 || !a.devices.has(receiver) || len(a.visited) != 0 {
		t.Fatalf("%+v %+v", a.devices, a.visited)
	}
	a.devicesChanged(nil, false)
	a.devicesChanged([]input.Device{receiver}, false)
	if a.devices.List == nil || len(a.visited) != 1 {
		t.Fatalf("%+v %+v", a.devices, a.visited)
	}
}

func TestRestsWhileAnotherAccountsAgentWorks(t *testing.T) {
	key, _ := link.NewKey()
	a := newAgent(&config{Mac: &pairedMac{Key: key.Public}})
	a.arrivals = make(chan *link.Conn, 1)
	a.conn = fakeMac(t, key, func(c *link.Conn) { c.Receive() })
	a.listener, _ = net.Listen("tcp", "127.0.0.1:0")
	a.took(false, false)
	if !a.input.IsBlind() || a.conn.Send("ping", nil) != nil {
		t.Fatal("the only agent has to stay connected, without keyboards and mice")
	}
	a.took(false, true)
	if a.conn.Send("ping", nil) == nil {
		t.Fatal("still connected")
	}
	if _, err := a.listener.Accept(); err == nil {
		t.Fatal("still has the port")
	}
	a.conn = nil
	a.met(fakeMac(t, key, func(c *link.Conn) { c.Receive() }))
	if len(a.arrivals) != 0 {
		t.Fatal("took a connection")
	}
	// The Mac answers one that it was just connecting to.
	a.serve(fakeMac(t, key, func(c *link.Conn) { c.Receive(); c.Send("welcome", nil); c.Receive() }))
	if a.conn != nil {
		t.Fatal("connected")
	}
	a.took(true, false)
	a.met(fakeMac(t, key, func(c *link.Conn) { c.Receive() }))
	if len(a.arrivals) != 1 || a.input.IsBlind() {
		t.Fatal("still rests")
	}
}

func TestLogFile(t *testing.T) {
	file := filepath.Join(t.TempDir(), "agent.log")
	os.WriteFile(file, []byte("before\n"), 0o600)
	l := &logFile{path: file, most: 20}
	for _, line := range []string{"one\n", "two two two\n", "three\n"} {
		if n, err := l.Write([]byte(line)); err != nil || n != len(line) {
			t.Fatal(n, err)
		}
	}
	defer l.file.Close()
	now, _ := os.ReadFile(file)
	old, _ := os.ReadFile(file + ".old")
	if string(now) != "three\n" || string(old) != "before\none\ntwo two two\n" {
		t.Fatalf("%q, before that %q", now, old)
	}
}
