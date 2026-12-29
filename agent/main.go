// sidelong-agent runs on the other computers of a desk: it tells Sidelong on the Mac which monitors, keyboards, mice and
// AI agents this computer has, and switches them when Sidelong asks. The protocol is in README.md.
package main

import (
	"bufio"
	"bytes"
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"os/user"
	"runtime"
	"strings"

	"github.com/emr/sidelong/agent/internal/input"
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
	if command == "run" {
		if runtime.GOOS == "windows" {
			log.SetOutput(&logFile{path: inFolder("agent.log"), most: 1 << 20})
		}
		log.Println("version", version)
		if isReplaced() {
			log.Println("there's an agent for all accounts now, which does this")
			retire()
			return
		}
	}
	c, err := loadConfig()
	if err != nil && command == "run" {
		log.Fatalln(err) // in the background on Windows, only the log can tell
	}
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

func status(c *config) {
	log.SetOutput(io.Discard)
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
