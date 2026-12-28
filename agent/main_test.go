package main

import (
	"net"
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

func TestOnlyAConfirmedMacPairs(t *testing.T) {
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	t.Setenv("HOME", t.TempDir())
	t.Setenv("AppData", t.TempDir())
	key, _ := link.NewKey()
	welcome := func(c *link.Conn) { c.Receive(); c.Send("welcome", nil); c.Receive() }
	never := func(string, string) bool { t.Error("asked"); return true }

	c := &config{}
	if err := pair(c, link.Mac{}, fakeMac(t, key, welcome), never); err == nil || c.Mac != nil {
		t.Fatal("a stranger got in without a code")
	}
	// The one it already belongs to doesn't need another code.
	c.Mac = &pairedMac{Key: key.Public}
	if err := pair(c, link.Mac{Address: "192.0.2.7:1"}, fakeMac(t, key, welcome), never); err != nil || c.Mac.Address != "192.0.2.7:1" {
		t.Fatal(err)
	}

	c = &config{}
	nonce := link.NewNonce()
	ask := map[string]any{"name": "Mac", "nonce": nonce[:]}
	conn := fakeMac(t, key, func(c *link.Conn) {
		c.Receive()
		c.Send("pair", ask)
		for m, err := c.Receive(); err == nil; m, err = c.Receive() {
			if m.Type == "confirm" {
				c.Send("welcome", nil)
			}
		}
	})
	if err := pair(c, link.Mac{}, conn, func(name, code string) bool { return name == "Mac" && len(code) == 7 }); err != nil || c.Mac == nil {
		t.Fatal(err)
	}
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
