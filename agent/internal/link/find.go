package link

import (
	"context"
	"encoding/base64"
	"net"
	"strconv"
	"strings"
	"time"

	"golang.org/x/net/dns/dnsmessage"
)

const service = "_sidelong._tcp.local."

// multicast is where multicast DNS goes to, out on each of multicastInterfaces.
var multicast = &net.UDPAddr{IP: net.IPv4(224, 0, 0, 251), Port: 5353}

func multicastInterfaces() (found []net.Interface) {
	all, _ := net.Interfaces()
	for _, i := range all {
		if i.Flags&net.FlagUp != 0 && i.Flags&net.FlagMulticast != 0 && i.Flags&net.FlagLoopback == 0 {
			found = append(found, i)
		}
	}
	return found
}

// Mac is a Sidelong on this network.
type Mac struct {
	Name    string
	Address string // host:port
	ID      string // KeyID of its key
}

// KeyID names a key in the open: Sidelong announces it, so a paired agent finds its own Mac.
func KeyID(key []byte) string { return base64.RawURLEncoding.EncodeToString(key)[:16] }

// Find asks the network for Sidelong (multicast DNS) until `ctx` ends or `found` returns true.
func Find(ctx context.Context, found func(Mac) bool) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	answers := make(chan Mac)
	for _, i := range multicastInterfaces() {
		// Joining the group (rather than waiting for a direct answer) gets past firewalls, which let mDNS through.
		c, err := net.ListenMulticastUDP("udp4", &i, multicast)
		if err != nil {
			continue
		}
		go func() { <-ctx.Done(); c.Close() }()
		go func() {
			for ctx.Err() == nil {
				c.WriteToUDP(question(), multicast)
				select {
				case <-ctx.Done():
				case <-time.After(time.Second):
				}
			}
		}()
		go func() {
			buf := make([]byte, 9000)
			for {
				n, from, err := c.ReadFromUDP(buf)
				if err != nil {
					return
				}
				for _, m := range parse(buf[:n], from.IP) {
					select {
					case answers <- m:
					case <-ctx.Done():
						return
					}
				}
			}
		}()
	}
	for {
		select {
		case m := <-answers:
			if found(m) {
				return
			}
		case <-ctx.Done():
			return
		}
	}
}

func question() []byte {
	b := dnsmessage.NewBuilder(nil, dnsmessage.Header{})
	b.StartQuestions()
	b.Question(dnsmessage.Question{Name: dnsmessage.MustNewName(service), Type: dnsmessage.TypePTR, Class: dnsmessage.ClassINET})
	data, _ := b.Finish()
	return data
}

// parse reads the Sidelongs in an answer. It comes from the Mac itself, so the sender's address is the Mac's.
func parse(data []byte, from net.IP) (found []Mac) {
	var m dnsmessage.Message
	if m.Unpack(data) != nil || !m.Response {
		return nil
	}
	ids, names := map[string]string{}, map[string]string{}
	all := append(m.Answers, m.Additionals...)
	for _, r := range all {
		if t, ok := r.Body.(*dnsmessage.TXTResource); ok {
			for _, s := range t.TXT {
				if id, ok := strings.CutPrefix(s, "id="); ok {
					ids[strings.ToLower(r.Header.Name.String())] = id
				}
				if n, ok := strings.CutPrefix(s, "name="); ok {
					names[strings.ToLower(r.Header.Name.String())] = n
				}
			}
		}
	}
	for _, r := range all {
		name := r.Header.Name.String()
		s, ok := r.Body.(*dnsmessage.SRVResource)
		if !ok || !strings.HasSuffix(strings.ToLower(name), "."+service) {
			continue
		}
		title := names[strings.ToLower(name)]
		if title == "" {
			title = name[:len(name)-len(service)-1]
		}
		found = append(found, Mac{
			Name:    title,
			Address: net.JoinHostPort(from.String(), strconv.Itoa(int(s.Port))),
			ID:      ids[strings.ToLower(name)],
		})
	}
	return found
}
