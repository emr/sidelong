// sidelong-agent runs on the other computers of a desk: it tells Sidelong on the Mac which monitors, keyboards, mice and
// AI agents this computer has, and switches them when Sidelong asks. The protocol is in README.md.
package main

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/user"
	"runtime"
	"strings"
	"time"

	"github.com/emr/sidelong/agent/internal/input"
	"github.com/emr/sidelong/agent/internal/link"
	"github.com/emr/sidelong/agent/internal/monitor"
	"github.com/emr/sidelong/agent/internal/sessions"
)

// version is set when it's built for a release.
var version = "dev"

const usage = `sidelong-agent makes this computer part of your Sidelong workspace.

  sidelong-agent join [address]   pair with Sidelong on your Mac
  sidelong-agent join --wait      the same, for a Mac whose firewall lets nothing in: it connects to this computer
  sidelong-agent run              stay connected to it (the background service does this)
  sidelong-agent status           show what this computer has
  sidelong-agent leave            forget the Mac
`

func main() {
	command := ""
	if len(os.Args) > 1 {
		command = os.Args[1]
	}
	c, err := loadConfig()
	if err != nil {
		fail(err)
	}
	switch command {
	case "join":
		address := ""
		if len(os.Args) > 2 {
			address = os.Args[2]
		}
		err := error(nil)
		if address == "--wait" {
			err = waitToJoin(c)
		} else {
			err = join(c, address)
		}
		if errors.Is(err, errKeptOut) {
			fmt.Println("Your Mac's firewall lets nothing in, so Sidelong has to connect to this computer. That needs TCP port 24812.")
			os.Exit(3) // the installers go on with that
		}
		if err != nil {
			fail(err)
		}
	case "run":
		newAgent(c).run()
	case "status":
		status(c)
	case "leave":
		c.Mac, c.Rules = nil, rules{}
		if err := c.save(); err != nil {
			fail(err)
		}
		fmt.Println("Restart this computer or the agent's service, so it stops talking to the Mac.")
	case "version":
		fmt.Println(version)
	default:
		fmt.Print(usage)
	}
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "sidelong-agent:", err)
	os.Exit(1)
}

type hello struct {
	Name    string `json:"name"`
	OS      string `json:"os"`
	User    string `json:"user"`
	Home    string `json:"home"`
	Version string `json:"version"`
	// Commit fixes this side's half of the pairing code. Only sent when pairing.
	Commit []byte `json:"commit,omitempty"`
}

func whoami() hello {
	h := hello{OS: runtime.GOOS, Version: version}
	h.Name, _ = os.Hostname()
	h.Name, _, _ = strings.Cut(h.Name, ".")
	h.Home, _ = os.UserHomeDir()
	if u, err := user.Current(); err == nil {
		h.User = u.Username[strings.LastIndex(u.Username, `\`)+1:]
	}
	return h
}

// ask reads an answer from the person, also when this program's own input is a script (curl … | sh).
func ask(question string) string {
	fmt.Print(question)
	var in io.Reader = os.Stdin
	name := "/dev/tty"
	if runtime.GOOS == "windows" {
		name = "CONIN$"
	}
	if tty, err := os.Open(name); err == nil {
		defer tty.Close()
		in = tty
	}
	line, err := bufio.NewReader(in).ReadString('\n')
	if err != nil {
		return "no" // nobody is there
	}
	return strings.ToLower(strings.TrimSpace(line))
}

func isYes(answer string) bool { return answer == "" || answer == "y" || answer == "yes" }

// errKeptOut: Sidelong tells the network that it's there, but nobody can connect to it.
var errKeptOut = errors.New("the Mac's firewall lets nothing in")

func confirm(name, code string) bool {
	return isYes(ask(fmt.Sprintf("\n    %s\n\nDoes Sidelong on %s show this code? [Y/n] ", code, name)))
}

func join(c *config, address string) error {
	// Sidelong puts its address in the command it shows, and the Mac this computer already knows may still be where it was.
	known := address
	if known == "" && c.Mac != nil {
		known = c.Mac.Address
	}
	if known != "" {
		mac := link.Mac{Name: known, Address: known}
		if _, _, err := net.SplitHostPort(known); err != nil {
			mac.Address = net.JoinHostPort(known, fmt.Sprint(link.Port))
		}
		if conn, err := link.Dial(mac.Address, c.key()); err == nil {
			defer conn.Close()
			c.Listens = false
			return pair(c, mac, conn, confirm)
		}
	}
	var mac link.Mac
	fmt.Println("Looking for Sidelong on this network…")
	var found []link.Mac
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	link.Find(ctx, func(m link.Mac) bool {
		for _, f := range found {
			if f.Name == m.Name {
				return false
			}
		}
		found = append(found, m)
		// Others get a moment more to answer.
		time.AfterFunc(1500*time.Millisecond, cancel)
		return false
	})
	if len(found) == 0 {
		return errors.New(`no Sidelong found. On your Mac, open the workspace setup in Sidelong, then run this again. If the two ` +
			"are on different networks, add the Mac's address: sidelong-agent join 192.168.1.20")
	}
	for _, m := range found {
		if len(found) == 1 || isYes(ask(fmt.Sprintf("Join %s? [Y/n] ", m.Name))) {
			mac = m
			break
		}
	}
	if mac.Address == "" {
		return errors.New("not joined")
	}
	conn, err := link.Dial(mac.Address, c.key())
	if err != nil {
		return errKeptOut
	}
	defer conn.Close()
	c.Listens = false
	return pair(c, mac, conn, confirm)
}

// waitToJoin lets the Mac connect, which it does while its workspace setup is open.
func waitToJoin(c *config) error {
	l, err := net.Listen("tcp4", fmt.Sprint(":", link.AgentPort))
	if err != nil {
		return fmt.Errorf("stop the agent that runs in the background first: %w", err)
	}
	defer l.Close()
	arrivals := make(chan *link.Conn)
	go link.Serve(l, c.key, func(conn *link.Conn) {
		select {
		case arrivals <- conn:
		case <-time.After(10 * time.Second):
			conn.Close()
		}
	})
	fmt.Println("Waiting for Sidelong on your Mac to connect…")
	defer link.Withdraw(c.Public)
	for end := time.Now().Add(2 * time.Minute); time.Now().Before(end); {
		link.Announce(c.Public, true)
		select {
		case conn := <-arrivals:
			defer conn.Close()
			mac := link.Mac{Name: conn.RemoteHost(), Address: net.JoinHostPort(conn.RemoteHost(), fmt.Sprint(link.Port))}
			c.Listens = true
			return pair(c, mac, conn, confirm)
		case <-time.After(2 * time.Second):
		}
	}
	return errors.New("Sidelong didn't connect. " +
		`On your Mac, open the workspace setup in Sidelong, and check that this computer's firewall lets TCP port 24812 in. Then run this again`)
}

// pair agrees on a code that both screens show. Each side's nonce is fixed before it learns the other's, so someone in
// between can't make the two codes the same.
func pair(c *config, mac link.Mac, conn *link.Conn, confirm func(name, code string) bool) error {
	nonce := link.NewNonce()
	me := whoami()
	me.Commit = nonce.Commit(conn)
	if err := conn.Send("hello", me); err != nil {
		return err
	}
	// Only a Mac whose code the person has seen may become this computer's, or the one that already is.
	isTrusted, isAsked := c.Mac != nil && samePeer(conn.PeerKey, c.Mac.Key), false
	for {
		m, err := conn.Receive()
		if err != nil {
			return fmt.Errorf("the connection ended: %w", err)
		}
		switch m.Type {
		case "pair":
			var body struct {
				Name  string
				Nonce []byte
			}
			// Once is enough: after the first, the other side knows this side's number.
			if err := m.Decode(&body); err != nil || len(body.Nonce) != len(link.Nonce{}) || isAsked {
				return errors.New("bad answer")
			}
			isAsked = true
			if err := conn.Send("reveal", map[string]any{"nonce": nonce[:]}); err != nil {
				return err
			}
			go conn.KeepAlive() // the person takes their time
			mac.Name = first(body.Name, mac.Name)
			if !confirm(mac.Name, conn.Code(nonce, link.Nonce(body.Nonce))) {
				conn.Send("refuse", nil)
				return errors.New("not joined")
			}
			if err := conn.Send("confirm", nil); err != nil {
				return err
			}
			isTrusted = true
			fmt.Println("Now tap Add in Sidelong.")
		case "welcome":
			if !isTrusted {
				return errors.New("bad answer")
			}
			c.Mac = &pairedMac{Key: conn.PeerKey, Name: mac.Name, Address: mac.Address}
			if err := c.save(); err != nil {
				return err
			}
			fmt.Printf("This computer is now part of the workspace of %s.\n", mac.Name)
			return nil
		case "closed":
			return errors.New(`Sidelong isn't adding computers right now. Open the workspace setup in Sidelong, then run this again`)
		case "refuse":
			return errors.New("Sidelong said no")
		}
	}
}

func first(all ...string) string {
	for _, s := range all {
		if s != "" {
			return s
		}
	}
	return ""
}

func status(c *config) {
	if c.Mac == nil {
		fmt.Println("Not joined. Run: sidelong-agent join")
	} else {
		fmt.Println("Mac:", c.Mac.Name)
	}
	for _, m := range monitor.List() {
		code, err := m.Input()
		if err != nil {
			fmt.Printf("Monitor: %s (can't be switched from here: %v)\n", m.Name, err)
		} else {
			fmt.Printf("Monitor: %s (input %d)\n", m.Name, code)
		}
	}
	for _, d := range input.List() {
		easy := ""
		if d.Hosts > 0 {
			easy = fmt.Sprintf(", Easy-Switch %d of %d", d.Host+1, d.Hosts)
		}
		if d.IsReceiver {
			fmt.Printf("Receiver: %s\n", d.Name)
			continue
		}
		name := d.Name
		if name == "" {
			name = "without a name"
		}
		fmt.Printf("%s%s: %s (%s%s)\n", strings.ToUpper(d.Kind[:1]), d.Kind[1:], name, d.Bus, easy)
	}
	fmt.Println("AI tools:", strings.Join(sessions.Installed(), ", "))
}

func samePeer(a, b []byte) bool { return len(a) > 0 && bytes.Equal(a, b) }
