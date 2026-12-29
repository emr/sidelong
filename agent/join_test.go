package main

import (
	"testing"

	"github.com/emr/sidelong/agent/internal/link"
)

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
	c.Mac = &pairedMac{Key: key.Public, Name: "Mac"}
	again := link.Mac{Name: "192.0.2.7", Address: "192.0.2.7:1"}
	if err := pair(c, again, fakeMac(t, key, welcome), never); err != nil || c.Mac.Address != "192.0.2.7:1" || c.Mac.Name != "Mac" {
		t.Fatal(err, c.Mac)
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
