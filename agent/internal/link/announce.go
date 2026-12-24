package link

import (
	"net"
	"time"

	"golang.org/x/net/dns/dnsmessage"
	"golang.org/x/net/ipv4"
)

const agentService = "_sidelong-agent._tcp.local."

// Announce tells the network (multicast DNS) once that this agent waits for its Mac to connect. `joins`: it isn't paired yet.
// The Mac remembers it for a while, so it has to be said again now and then.
func Announce(key []byte, joins bool) { announce(key, joins, 2*time.Minute) }

// Withdraw takes that back.
func Withdraw(key []byte) { announce(key, false, 0) }

func announce(key []byte, joins bool, lasts time.Duration) {
	group := &net.UDPAddr{IP: net.IPv4(224, 0, 0, 251), Port: 5353}
	interfaces, _ := net.Interfaces()
	for _, i := range interfaces {
		if i.Flags&net.FlagUp == 0 || i.Flags&net.FlagMulticast == 0 || i.Flags&net.FlagLoopback != 0 {
			continue
		}
		address := addressOn(i)
		if address == nil {
			continue
		}
		// From this port, because an answer from any other doesn't count.
		c, err := net.ListenMulticastUDP("udp4", &i, group)
		if err != nil {
			continue
		}
		ipv4.NewPacketConn(c).SetMulticastTTL(255)
		c.WriteToUDP(announcement(KeyID(key), address, joins, lasts), group)
		c.Close()
	}
}

func addressOn(i net.Interface) net.IP {
	all, _ := i.Addrs()
	for _, a := range all {
		if n, ok := a.(*net.IPNet); ok && n.IP.To4() != nil && !n.IP.IsLinkLocalUnicast() {
			return n.IP.To4()
		}
	}
	return nil
}

// announcement has the address in its text too: then the Mac doesn't have to ask for the rest.
func announcement(id string, address net.IP, joins bool, lasts time.Duration) []byte {
	service, name, host := dnsmessage.MustNewName(agentService), dnsmessage.MustNewName(id+"."+agentService), dnsmessage.MustNewName("sidelong-"+id+".local.")
	head := func(n dnsmessage.Name, class dnsmessage.Class) dnsmessage.ResourceHeader {
		return dnsmessage.ResourceHeader{Name: n, Class: class, TTL: uint32(lasts.Seconds())}
	}
	// The first bit says that these replace older ones of the same name.
	const own = dnsmessage.ClassINET | 1<<15
	text := []string{"id=" + id, "address=" + address.String()}
	if joins {
		text = append(text, "join=1")
	}
	b := dnsmessage.NewBuilder(nil, dnsmessage.Header{Response: true, Authoritative: true})
	b.StartAnswers()
	b.PTRResource(head(service, dnsmessage.ClassINET), dnsmessage.PTRResource{PTR: name})
	b.SRVResource(head(name, own), dnsmessage.SRVResource{Port: AgentPort, Target: host})
	b.TXTResource(head(name, own), dnsmessage.TXTResource{TXT: text})
	b.AResource(head(host, own), dnsmessage.AResource{A: [4]byte(address.To4())})
	data, _ := b.Finish()
	return data
}
