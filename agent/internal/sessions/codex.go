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
	"strconv"
	"strings"
	"time"
)

// codex: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl. As in Sidelong's Core/Agents/Sources/CodexTranscripts.swift and
// CodexServer.swift.
func codex(root string) reader {
	return reader{tool: "codex", commands: []string{"codex"}, server: "app-server",
		files: func() []string { return walk(filepath.Join(root, "sessions"), hasExt(".jsonl")) },
		read: func(file string) ([]transcript, bool) {
			head, tail, ok := ends(file, 256<<10, 256<<10)
			if !ok {
				return nil, true
			}
			var meta object
			lines(head, func(o object) {
				if meta == nil {
					meta = o.obj("payload")
				}
			}, `"session_meta"`)
			// Subagents and Codex's own helpers aren't sessions of the user.
			if source := meta.obj("source"); meta == nil || source["subagent"] != nil || source["internal"] != nil {
				return nil, true
			}
			t := transcript{id: first(meta.str("id"), filepath.Base(file)), cwd: meta.str("cwd")}
			if by := strings.ToLower(meta.str("originator")); by == "codex desktop" || by == "codex_work_desktop" {
				t.app = chatGPT
			}
			lines(tail, func(o object) {
				p, at := o.obj("payload"), o.time("timestamp")
				switch o.str("type") + "/" + p.str("type") {
				case "event_msg/task_started":
					t.prompt("", at)
				case "event_msg/user_message":
					t.prompt(p.str("message"), at)
				case "event_msg/agent_message":
					t.reply(p.str("message"), at)
				case "event_msg/item_completed": // what newer versions write instead of the two above
					item := p.obj("item")
					switch item.str("type") {
					case "UserMessage":
						t.prompt(words(item["content"]), at)
					case "AgentMessage":
						t.reply(words(item["content"]), at)
					}
				case "event_msg/task_complete":
					if e := p.obj("error"); e != nil {
						// An error of the service comes as it was received: {"error":{"message":…}}.
						t.fail(first(parseObject([]byte(e.str("message"))).obj("error").str("message"), e.str("message")), at)
					} else {
						t.endTurn(at)
					}
				case "event_msg/turn_aborted":
					t.endTurn(at)
				case "response_item/function_call", "response_item/custom_tool_call", "response_item/local_shell_call":
					input := parseObject([]byte(p.str("arguments")))
					if input == nil {
						input = p.obj("action")
					}
					t.toolStarted(p.str("call_id"), p.str("name"), input, at)
					if p.str("name") == "request_user_input" {
						t.ask(p.str("call_id"), answer, firstQuestion(input), at)
					}
				case "response_item/function_call_output", "response_item/custom_tool_call_output":
					t.toolFinished(p.str("call_id"), at)
				default:
					if o.str("type") == "turn_context" {
						t.cwd = first(p.str("cwd"), t.cwd)
					}
				}
			})
			return []transcript{t}, true
		},
		complete: func(found []transcript) (all []transcript) {
			// A session that went on in a second file has both; they come newest first.
			for _, t := range found {
				if !slices.ContainsFunc(all, func(x transcript) bool { return x.id == t.id }) {
					all = append(all, t)
				}
			}
			codexTitles(root, all)
			var quiet []string
			for _, t := range all {
				if t.goesOn() && len(t.asked) == 0 && len(t.pending) > 0 {
					quiet = append(quiet, t.id)
				}
			}
			waits := codexWaits(root, quiet)
			for i := range all {
				if kind := waits[all[i].id]; kind != "" {
					call := all[i].pending[len(all[i].pending)-1]
					all[i].ask(call.id, kind, "", call.started)
				}
			}
			return all
		}}
}

// chatGPT is transcript.app for the sessions of the ChatGPT app: its Codex and Work threads.
const chatGPT = "chatgpt"

func firstQuestion(input object) string {
	if all := input.objs("questions"); len(all) > 0 {
		return all[0].str("question")
	}
	return input.str("question")
}

// codexTitles adds the names of sessions and the projects that the ChatGPT app files them under. They're in a database; older
// versions have less in it.
func codexTitles(root string, all []transcript) {
	file := newestDatabase(root, "state")
	if file == "" || len(all) == 0 {
		return
	}
	db, err := openDatabase(file)
	if err != nil {
		return
	}
	defer db.Close()
	name, project, join := "NULL", "NULL", ""
	columns, _ := query(db, "SELECT name FROM pragma_table_info('threads')")
	for _, c := range columns {
		switch c.str("name") {
		case "name":
			name = "t.name"
		case "project_id":
			if hit, _ := query(db, "SELECT name FROM sqlite_master WHERE name = 'projects'"); len(hit) > 0 {
				project, join = "p.name", "LEFT JOIN projects p ON p.id = t.project_id"
			}
		}
	}
	ids := make([]any, len(all))
	for i, t := range all {
		ids[i] = t.id
	}
	rows, _ := query(db, "SELECT t.id AS id, t.title AS title, "+name+" AS name, "+project+" AS project FROM threads t "+join+
		" WHERE t.id IN (?"+strings.Repeat(",?", len(ids)-1)+")", ids...)
	for _, row := range rows {
		for i := range all {
			if all[i].id != row.str("id") {
				continue
			}
			all[i].title = clean(first(row.str("name"), row.str("title")), 120)
			if all[i].group = row.str("project"); all[i].group != "" {
				all[i].app = chatGPT
			}
		}
	}
}

// newestDatabase: Codex's databases have a number: "state_5.sqlite". It goes up when their shape changes.
func newestDatabase(root, name string) (newest string) {
	files, _ := filepath.Glob(filepath.Join(root, name+"_*.sqlite"))
	most := -1
	for _, f := range files {
		number := strings.TrimSuffix(strings.TrimPrefix(filepath.Base(f), name+"_"), ".sqlite")
		if n, err := strconv.Atoi(number); err == nil && n > most {
			newest, most = f, n
		}
	}
	return newest
}

// codexWaits asks the server that runs Codex's sessions for what its logs don't tell: which of these waits for the user, and
// for what. It speaks JSON-RPC in WebSocket messages on a socket in Codex's folder. This only asks for the state of sessions,
// and never loads, continues or answers one.
func codexWaits(root string, sessions []string) map[string]string {
	var mine []string
	for _, id := range sessions {
		if codexServes(root, id) {
			mine = append(mine, id)
		}
	}
	if len(mine) == 0 {
		return nil
	}
	socket, err := filepath.EvalSymlinks(filepath.Join(root, "app-server-control", "app-server-control.sock"))
	if err != nil {
		return nil
	}
	conn, err := net.DialTimeout("unix", socket, time.Second)
	if err != nil {
		return nil
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(2 * time.Second))
	key := make([]byte, 16)
	rand.Read(key)
	fmt.Fprintf(conn, "GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n\r\n",
		base64.StdEncoding.EncodeToString(key))
	in := bufio.NewReader(conn)
	if response, err := http.ReadResponse(in, nil); err != nil || response.StatusCode != http.StatusSwitchingProtocols {
		return nil
	}
	send := func(message object) {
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
		conn.Write(frame)
	}
	send(object{"id": 0, "method": "initialize", "params": object{"clientInfo": object{"name": "sidelong", "title": "Sidelong", "version": "1"}}})
	send(object{"method": "initialized"})
	for i, id := range mine {
		send(object{"id": i + 1, "method": "thread/read", "params": object{"threadId": id}})
	}
	waits, open := map[string]string{}, len(mine)
	for open > 0 {
		message, err := receive(in)
		if err != nil {
			break
		}
		id, isNumber := message["id"].(float64)
		// Its own requests and events have a method.
		if message["method"] != nil || !isNumber || id < 1 || int(id) > len(mine) {
			continue
		}
		open--
		if status := message.obj("result").obj("thread").obj("status"); status.str("type") == "active" {
			flags, _ := status["activeFlags"].([]any)
			switch {
			case slices.Contains(flags, any("waitingOnApproval")):
				waits[mine[int(id)-1]] = approval
			case slices.Contains(flags, any("waitingOnUserInput")):
				waits[mine[int(id)-1]] = answer
			}
		}
	}
	return waits
}

// receive reads the next WebSocket message.
func receive(in *bufio.Reader) (object, error) {
	var text []byte
	for {
		head := make([]byte, 2)
		if _, err := io.ReadFull(in, head); err != nil {
			return nil, err
		}
		length := uint64(head[1] & 0x7F)
		if length > 125 {
			long := make([]byte, 8)
			part := long[6:]
			if length == 127 {
				part = long
			}
			if _, err := io.ReadFull(in, part); err != nil {
				return nil, err
			}
			length = binary.BigEndian.Uint64(long)
		}
		if length > 4<<20 || length+uint64(len(text)) > 4<<20 {
			return nil, io.ErrShortBuffer
		}
		part := make([]byte, length)
		if _, err := io.ReadFull(in, part); err != nil {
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

// codexServes tells whether a session's latest log lines are the server's. Its first client gives the server's requests to
// OpenAI their name, so nothing connects before Codex itself has.
func codexServes(root, session string) bool {
	pid, _ := readObject(filepath.Join(root, "app-server-daemon", "daemon.pid"))["pid"].(float64)
	file := newestDatabase(root, "logs")
	if pid == 0 || file == "" {
		return false
	}
	db, err := openDatabase(file)
	if err != nil {
		return false
	}
	defer db.Close()
	rows, _ := query(db, "SELECT process_uuid AS process FROM logs WHERE thread_id = ? ORDER BY ts DESC, ts_nanos DESC, id DESC LIMIT 1", session)
	return len(rows) > 0 && strings.HasPrefix(rows[0].str("process"), fmt.Sprintf("pid:%d:", int(pid)))
}
