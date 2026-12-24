package link

import (
	"net"
	"strings"
	"testing"
	"time"

	"golang.org/x/net/dns/dnsmessage"
)

func pair(t *testing.T) (agent, mac *Conn) {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	a, _ := NewKey()
	m, _ := NewKey()
	done := make(chan *Conn)
	go func() {
		c, _ := l.Accept()
		conn, err := Accept(c, m)
		if err != nil {
			t.Error(err)
		}
		done <- conn
	}()
	agent, err = Dial(l.Addr().String(), a)
	if err != nil {
		t.Fatal(err)
	}
	mac = <-done
	if string(agent.PeerKey) != string(m.Public) || string(mac.PeerKey) != string(a.Public) {
		t.Fatal("wrong keys")
	}
	return
}

func TestMessagesOfAnySize(t *testing.T) {
	agent, mac := pair(t)
	for _, size := range []int{0, 1, maxChunk - 30, maxChunk, 3 * maxChunk} {
		text := strings.Repeat("x", size)
		go agent.Send("sessions", map[string]string{"text": text})
		m, err := mac.Receive()
		if err != nil || m.Type != "sessions" {
			t.Fatal(m.Type, err)
		}
		var body struct{ Text string }
		if m.Decode(&body); body.Text != text {
			t.Fatalf("%d bytes became %d", size, len(body.Text))
		}
	}
	go func() { mac.Send("ping", nil); mac.Send("welcome", nil) }()
	if m, err := agent.Receive(); err != nil || m.Type != "welcome" {
		t.Fatal(m.Type, err)
	}
}

func TestPairingCode(t *testing.T) {
	agent, mac := pair(t)
	a, m := NewNonce(), NewNonce()
	if agent.Code(a, m) != mac.Code(a, m) {
		t.Fatal("the two sides show different codes")
	}
	if string(a.Commit(agent)) != string(a.Commit(mac)) {
		t.Fatal("commitments differ")
	}
	other, _ := pair(t)
	if other.Code(a, m) == agent.Code(a, m) {
		t.Fatal("another connection has the same code")
	}
}

func TestTheMacCanConnectToTheAgent(t *testing.T) {
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	a, _ := NewKey()
	m, _ := NewKey()
	met := make(chan *Conn)
	go Serve(l, func() Key { return a }, func(c *Conn) { met <- c })
	silent, _ := net.Dial("tcp", l.Addr().String()) // someone who says nothing doesn't keep the Mac out
	defer silent.Close()
	c, err := net.Dial("tcp", l.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	mac, err := Accept(c, m)
	if err != nil {
		t.Fatal(err)
	}
	agent := <-met
	if string(agent.PeerKey) != string(m.Public) || string(mac.PeerKey) != string(a.Public) {
		t.Fatal("wrong keys")
	}
	go agent.Send("hello", nil)
	if got, err := mac.Receive(); err != nil || got.Type != "hello" {
		t.Fatal(got.Type, err)
	}
}

func TestAnnouncement(t *testing.T) {
	var m dnsmessage.Message
	if err := m.Unpack(announcement("abc", net.IPv4(192, 0, 2, 7), true, time.Minute)); err != nil {
		t.Fatal(err)
	}
	if !m.Response || len(m.Answers) != 4 || m.Answers[0].Body.(*dnsmessage.PTRResource).PTR.String() != "abc._sidelong-agent._tcp.local." {
		t.Fatalf("%+v", m)
	}
	if text := m.Answers[2].Body.(*dnsmessage.TXTResource).TXT; strings.Join(text, " ") != "id=abc address=192.0.2.7 join=1" {
		t.Fatal(text)
	}
}

func TestFindsSidelongInAnAnswer(t *testing.T) {
	name := dnsmessage.MustNewName("Sidelong-abc." + service)
	h := func(k dnsmessage.Type) dnsmessage.ResourceHeader {
		return dnsmessage.ResourceHeader{Name: name, Type: k, Class: dnsmessage.ClassINET}
	}
	m := dnsmessage.Message{Header: dnsmessage.Header{Response: true}, Additionals: []dnsmessage.Resource{
		{Header: h(dnsmessage.TypeSRV), Body: &dnsmessage.SRVResource{Port: 24811, Target: dnsmessage.MustNewName("mac.local.")}},
		{Header: h(dnsmessage.TypeTXT), Body: &dnsmessage.TXTResource{TXT: []string{"id=abc", "name=J. Doe's Mac"}}},
	}}
	data, err := m.Pack()
	if err != nil {
		t.Fatal(err)
	}
	found := parse(data, net.IPv4(192, 0, 2, 7))
	if len(found) != 1 || found[0] != (Mac{Name: "J. Doe's Mac", Address: "192.0.2.7:24811", ID: "abc"}) {
		t.Fatalf("%+v", found)
	}
}
