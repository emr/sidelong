// Package link is the encrypted connection between this agent and Sidelong on the Mac.
//
// It's Noise_XX_25519_AESGCM_SHA256: both sides prove a key of their own, which the other keeps after pairing. The agent
// connects out, so the PC needs no firewall rule. Only when the Mac's own firewall lets nothing in, the Mac connects to the
// agent. The Mac's half is Sources/Sidelong/Core/Workspace/NoiseLink.swift.
package link

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"sync"
	"sync/atomic"
	"time"

	"github.com/flynn/noise"
)

const (
	// Port is where Sidelong listens.
	Port = 24811
	// AgentPort is where an agent listens whose Mac can't be reached.
	AgentPort = 24812
	// Prologue is mixed into the handshake, so another version of the protocol can't be mistaken for this one.
	Prologue = "sidelong-agent/1"

	maxFrame   = 65535
	maxChunk   = maxFrame - 16 - 1
	maxMessage = 4 << 20
	// A side that's silent for this long is gone. Both send a ping every pingEvery.
	silence   = 20 * time.Second
	pingEvery = 7 * time.Second
)

var suite = noise.NewCipherSuite(noise.DH25519, noise.CipherAESGCM, noise.HashSHA256)

// Key is this computer's own, made once.
type Key = noise.DHKey

func NewKey() (Key, error) { return suite.GenerateKeypair(rand.Reader) }

// Message is one line of the protocol: a type and what belongs to it.
type Message struct {
	Type string `json:"type"`
	raw  json.RawMessage
}

// Decode reads the message's own fields.
func (m Message) Decode(into any) error { return json.Unmarshal(m.raw, into) }

type Conn struct {
	net       net.Conn
	in, out   *noise.CipherState
	write     sync.Mutex
	PeerKey   []byte
	heard     atomic.Int64
	handshake []byte // the handshake's hash: the same on both sides only when nobody sits in between
}

// Dial connects to Sidelong and does the handshake. The caller checks PeerKey.
func Dial(address string, key Key) (*Conn, error) {
	c, err := net.DialTimeout("tcp", address, 3*time.Second)
	if err != nil {
		return nil, err
	}
	return Start(c, key)
}

// Start does the agent's half of the handshake, whichever side connected. The caller checks PeerKey.
func Start(c net.Conn, key Key) (*Conn, error) {
	conn, err := handshake(c, key, true)
	if err != nil {
		c.Close()
		return nil, err
	}
	return conn, nil
}

// Accept does the Mac's half. Only the tests use it.
func Accept(c net.Conn, key Key) (*Conn, error) { return handshake(c, key, false) }

// Serve hands every connection to `l` that does the handshake to `met`, until `l` closes. A few at a time: anyone on the
// network can connect.
func Serve(l net.Listener, key func() Key, met func(*Conn)) error {
	free := make(chan struct{}, 4)
	for {
		c, err := l.Accept()
		if err != nil {
			return err
		}
		select {
		case free <- struct{}{}:
			go func() {
				conn, err := Start(c, key())
				<-free
				if err == nil {
					met(conn)
				}
			}()
		default:
			c.Close()
		}
	}
}

func handshake(c net.Conn, key Key, initiator bool) (*Conn, error) {
	c.SetDeadline(time.Now().Add(5 * time.Second))
	h, err := noise.NewHandshakeState(noise.Config{CipherSuite: suite, Pattern: noise.HandshakeXX, Initiator: initiator,
		Prologue: []byte(Prologue), StaticKeypair: key})
	if err != nil {
		return nil, err
	}
	var a, b *noise.CipherState
	for i, mine := 0, initiator; i < 3; i, mine = i+1, !mine {
		if mine {
			var out []byte
			if out, a, b, err = h.WriteMessage(nil, nil); err == nil {
				err = writeFrame(c, out)
			}
		} else {
			var in []byte
			if in, err = readFrame(c); err == nil {
				_, a, b, err = h.ReadMessage(nil, in)
			}
		}
		if err != nil {
			return nil, fmt.Errorf("handshake: %w", err)
		}
	}
	c.SetDeadline(time.Time{})
	conn := &Conn{net: c, out: a, in: b, PeerKey: h.PeerStatic(), handshake: h.ChannelBinding()}
	if !initiator {
		conn.out, conn.in = b, a
	}
	conn.heard.Store(time.Now().UnixNano())
	return conn, nil
}

func (c *Conn) Close() error { return c.net.Close() }

// Silence makes it look as if the other side said nothing for that long. Only the tests use it.
func (c *Conn) Silence(d time.Duration) { c.heard.Store(time.Now().Add(-d).UnixNano()) }

// IsAlive tells whether the other side said something lately. Sidelong sends a ping every 5 seconds.
func (c *Conn) IsAlive() bool { return time.Since(time.Unix(0, c.heard.Load())) < 12*time.Second }

func (c *Conn) RemoteHost() string {
	h, _, _ := net.SplitHostPort(c.net.RemoteAddr().String())
	return h
}

// Send writes one message: `kind`, plus the fields of `body` (a struct or a map; nil for none).
func (c *Conn) Send(kind string, body any) error {
	fields := map[string]json.RawMessage{}
	if body != nil {
		data, err := json.Marshal(body)
		if err != nil {
			return err
		}
		if err := json.Unmarshal(data, &fields); err != nil {
			return err
		}
	}
	fields["type"], _ = json.Marshal(kind)
	data, err := json.Marshal(fields)
	if err != nil {
		return err
	}
	if len(data) > maxMessage {
		return errors.New("message too large")
	}
	c.write.Lock()
	defer c.write.Unlock()
	c.net.SetWriteDeadline(time.Now().Add(5 * time.Second))
	for first := true; first || len(data) > 0; first = false {
		n := min(len(data), maxChunk)
		// Each frame starts with a byte that tells whether the message goes on in the next one.
		more := byte(0)
		if n < len(data) {
			more = 1
		}
		sealed, err := c.out.Encrypt(nil, nil, append([]byte{more}, data[:n]...))
		if err != nil {
			return err
		}
		if err := writeFrame(c.net, sealed); err != nil {
			return err
		}
		data = data[n:]
	}
	return nil
}

// Receive waits for the next message, other than a ping.
func (c *Conn) Receive() (Message, error) {
	for {
		var data []byte
		for {
			c.net.SetReadDeadline(time.Now().Add(silence))
			frame, err := readFrame(c.net)
			if err != nil {
				return Message{}, err
			}
			part, err := c.in.Decrypt(nil, nil, frame)
			if err != nil {
				return Message{}, err
			}
			c.heard.Store(time.Now().UnixNano())
			if len(part) == 0 || len(data)+len(part) > maxMessage {
				return Message{}, errors.New("bad frame")
			}
			data = append(data, part[1:]...)
			if part[0] == 0 {
				break
			}
		}
		m := Message{raw: data}
		if err := json.Unmarshal(data, &m); err != nil {
			return Message{}, err
		}
		if m.Type != "ping" {
			return m, nil
		}
	}
}

// KeepAlive sends pings until the connection closes.
func (c *Conn) KeepAlive() {
	for {
		time.Sleep(pingEvery)
		if c.Send("ping", nil) != nil {
			c.Close()
			return
		}
	}
}

func writeFrame(w io.Writer, data []byte) error {
	if len(data) > maxFrame {
		return errors.New("frame too large")
	}
	_, err := w.Write(append(binary.BigEndian.AppendUint16(nil, uint16(len(data))), data...))
	return err
}

func readFrame(r io.Reader) ([]byte, error) {
	var size [2]byte
	if _, err := io.ReadFull(r, size[:]); err != nil {
		return nil, err
	}
	data := make([]byte, binary.BigEndian.Uint16(size[:]))
	_, err := io.ReadFull(r, data)
	return data, err
}

// Nonce is one side's random part of the pairing code.
type Nonce [16]byte

func NewNonce() (n Nonce) { rand.Read(n[:]); return }

// Commit fixes a nonce before the other side tells its own, so neither can pick one that makes a certain code.
func (n Nonce) Commit(c *Conn) []byte {
	sum := sha256.Sum256(append(append([]byte("commit"), c.handshake...), n[:]...))
	return sum[:]
}

// Code is what both screens show while pairing. Someone in between has two different handshakes, so two codes.
func (c *Conn) Code(agent, mac Nonce) string {
	h := sha256.New()
	h.Write([]byte("code"))
	h.Write(c.handshake)
	h.Write(agent[:])
	h.Write(mac[:])
	n := binary.BigEndian.Uint64(h.Sum(nil)) % 1_000_000
	return fmt.Sprintf("%03d %03d", n/1000, n%1000)
}
