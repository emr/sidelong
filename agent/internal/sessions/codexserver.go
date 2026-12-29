package sessions

import (
	"bufio"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"path/filepath"
	"slices"
	"time"
)

// A state besides approval and answer. Of one that's at work there's nothing to say.
const idle = "idle"

// codexStates asks the server in the background that runs the sessions of Codex in a terminal for what the logs don't tell:
// which of them wait for the user, and for what. It speaks JSON-RPC in WebSocket messages on a socket in Codex's folder. This
// only asks for the state of sessions, and never loads, continues or answers one. The server's first client gives its requests
// to OpenAI their name, so ask only for sessions that Codex itself has there.
func codexStates(root string, mine []string) map[string]string {
	var s codexServer
	return s.states(root, mine)
}

// codexServer is left alone for a while after it didn't answer: it holds up the look at every tool's sessions.
type codexServer struct{ silentSince time.Time }

func (c *codexServer) states(root string, mine []string) map[string]string {
	if len(mine) == 0 || time.Since(c.silentSince).Abs() < 30*time.Second {
		return nil
	}
	asked := time.Now()
	found := askCodex(root, mine)
	if len(found) == 0 && time.Since(asked) > 500*time.Millisecond {
		c.silentSince = time.Now()
	}
	return found
}

func askCodex(root string, mine []string) map[string]string {
	server := dialCodex(root)
	if server == nil {
		return nil
	}
	defer server.conn.Close()
	server.send(object{"id": 0, "method": "initialize", "params": object{"clientInfo": object{"name": "sidelong", "title": "Sidelong", "version": "1"}}})
	server.send(object{"method": "initialized"})
	for i, id := range mine {
		server.send(object{"id": i + 1, "method": "thread/read", "params": object{"threadId": id}})
	}
	states, open := map[string]string{}, len(mine)
	for open > 0 {
		message, err := server.receive()
		if err != nil {
			break
		}
		id := int(message.whole("id"))
		// Its own requests and events have a method.
		if message["method"] != nil || id < 1 || id > len(mine) {
			continue
		}
		open--
		status := message.obj("result").obj("thread").obj("status")
		flags, _ := status["activeFlags"].([]any)
		switch kind := status.str("type"); {
		case kind == "idle" || kind == "notLoaded" || kind == "systemError":
			states[mine[id-1]] = idle
		case kind == "active" && slices.Contains(flags, any("waitingOnApproval")):
			states[mine[id-1]] = approval
		case kind == "active" && slices.Contains(flags, any("waitingOnUserInput")):
			states[mine[id-1]] = answer
		}
	}
	return states
}

// codexSocket is a connection to the server.
type codexSocket struct {
	conn net.Conn
	in   *bufio.Reader
}

// dialCodex connects to the server of this folder; nil when it doesn't run.
func dialCodex(root string) *codexSocket {
	socket, err := filepath.EvalSymlinks(filepath.Join(root, "app-server-control", "app-server-control.sock"))
	if err != nil {
		return nil
	}
	conn, err := net.DialTimeout("unix", socket, time.Second)
	if err != nil {
		return nil
	}
	conn.SetDeadline(time.Now().Add(2 * time.Second))
	key := make([]byte, 16)
	rand.Read(key)
	fmt.Fprintf(conn, "GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n\r\n",
		base64.StdEncoding.EncodeToString(key))
	in := bufio.NewReader(conn)
	if response, err := http.ReadResponse(in, nil); err != nil || response.StatusCode != http.StatusSwitchingProtocols {
		conn.Close()
		return nil
	}
	return &codexSocket{conn, in}
}

func (s *codexSocket) send(message object) {
	text, _ := json.Marshal(message)
	// A whole text message. Those of a client are masked.
	frame := []byte{0x81, 0x80 | byte(len(text))}
	if len(text) > 125 {
		frame = binary.BigEndian.AppendUint16([]byte{0x81, 0xFE}, uint16(len(text)))
	}
	mask := make([]byte, 4)
	rand.Read(mask)
	frame = append(frame, mask...)
	for i, b := range text {
		frame = append(frame, b^mask[i%4])
	}
	s.conn.Write(frame)
}

// receive reads the next WebSocket message.
func (s *codexSocket) receive() (object, error) {
	var text []byte
	for {
		head := make([]byte, 2)
		if _, err := io.ReadFull(s.in, head); err != nil {
			return nil, err
		}
		length := uint64(head[1] & 0x7F)
		if length > 125 {
			long := make([]byte, 8)
			part := long[6:]
			if length == 127 {
				part = long
			}
			if _, err := io.ReadFull(s.in, part); err != nil {
				return nil, err
			}
			length = binary.BigEndian.Uint64(long)
		}
		if length > 4<<20 || length+uint64(len(text)) > 4<<20 {
			return nil, io.ErrShortBuffer
		}
		part := make([]byte, length)
		if _, err := io.ReadFull(s.in, part); err != nil {
			return nil, err
		}
		switch head[0] & 0x0F {
		case 0, 1: // the first part, or another
			text = append(text, part...)
		case 8:
			return nil, io.EOF
		default:
			continue
		}
		if head[0]&0x80 != 0 {
			return parseObject(text), nil
		}
	}
}
