package sessions

import (
	"bufio"
	"crypto/rand"
	"database/sql"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// codex: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl. As in Sidelong's Core/Agents/Sources/CodexTranscripts.swift and
// CodexServer.swift.
func codex(root string) reader {
	return reader{tool: "codex", commands: []string{"codex"}, servers: []string{"app-server"}, runs: []string{"exec", "e", "review"},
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
			t := transcript{id: first(meta.str("id"), filepath.Base(file)), cwd: meta.str("cwd"), isRun: meta.str("source") == "exec"}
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
						if strings.Contains(e.str("codex_error_info"), "limit_exceeded") {
							t.lastEvent = "limited"
						}
					} else {
						t.endTurn(at)
					}
				case "event_msg/turn_aborted":
					t.stop(at)
				case "response_item/function_call", "response_item/custom_tool_call", "response_item/local_shell_call":
					input := parseObject([]byte(p.str("arguments")))
					if input == nil {
						input = p.obj("action")
					}
					t.toolStarted(p.str("call_id"), p.str("name"), input, at)
					if p.str("name") == "request_user_input" {
						t.ask(p.str("call_id"), answer, askedIn(input), at)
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
			codexRunners(root, all)
			// While a process has a session open, there's a file for it. Older versions have none of this.
			if locks := filepath.Join(root, "thread-writer-locks"); exists(locks) {
				for i, t := range all {
					if all[i].isOpen = &no; exists(filepath.Join(locks, t.id+".lock")) {
						all[i].isOpen = &yes
					}
				}
			}
			server := readObject(filepath.Join(root, "app-server-daemon", "daemon.pid")).whole("pid")
			var open []string
			for _, t := range all {
				if t.goesOn() && server != 0 && t.runner.pid == server {
					open = append(open, t.id)
				}
			}
			states := codexStates(root, open)
			for i := range all {
				t := &all[i]
				switch state := states[t.id]; {
				// It was closed, or stopped without a note. But the logs come up to ten seconds late, and `codex exec` has none.
				case state == idle && !t.isNewer():
					t.stop(time.Time{})
				case (state == approval || state == answer) && len(t.asked) == 0:
					at := t.lastActivity
					if n := len(t.pending); n > 0 {
						at = t.pending[n-1].started
					}
					t.ask(t.held(), state, "", at)
				}
			}
			return all
		}}
}

// chatGPT is transcript.app for the sessions of the ChatGPT app: its Codex and Work threads.
const chatGPT = "chatgpt"

// codexTitles adds the names of sessions and the projects that the ChatGPT app files them under. They're in a database; older
// versions have less in it.
func codexTitles(root string, all []transcript) {
	files := codexDatabases(root, "state")
	if len(files) == 0 || len(all) == 0 {
		return
	}
	db, err := openDatabase(files[0])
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
			all[i].title = first(row.str("name"), row.str("title"))
			if all[i].group = row.str("project"); all[i].group != "" {
				all[i].app = chatGPT
			}
		}
	}
}

// codexDatabases: Codex's databases have a number: "state_5.sqlite". It goes up when their shape changes. The newest one comes
// first. The user can keep them in another folder, with a setting or an environment variable, and the logs in one of their own.
func codexDatabases(root, name string) (found []string) {
	settings := codexSettings(root)
	folders := []string{first(settings["sqlite_home"], os.Getenv("CODEX_SQLITE_HOME"), root)}
	if logs := settings["log_dir"]; name == "logs" && logs != "" {
		folders = append(folders, logs)
	}
	number := func(file string) int {
		n, err := strconv.Atoi(strings.TrimSuffix(strings.TrimPrefix(filepath.Base(file), name+"_"), ".sqlite"))
		if err != nil {
			return -1
		}
		return n
	}
	for _, folder := range folders {
		if rest, ok := strings.CutPrefix(folder, "~"); ok {
			folder = filepath.Join(home(), rest)
		} else if !filepath.IsAbs(folder) {
			folder = filepath.Join(root, folder)
		}
		files, _ := filepath.Glob(filepath.Join(folder, name+"_*.sqlite"))
		found = append(found, files...)
	}
	found = slices.DeleteFunc(found, func(file string) bool { return number(file) < 0 })
	slices.SortStableFunc(found, func(a, b string) int { return number(b) - number(a) })
	return found
}

var codexSetting = regexp.MustCompile(`^\s*(\w+)\s*=\s*(?:"([^"]+)"|'([^']+)')`)

// codexSettings are those with a text in config.toml, before its tables.
func codexSettings(root string) map[string]string {
	text, _ := os.ReadFile(filepath.Join(root, "config.toml"))
	found := map[string]string{}
	for line := range strings.Lines(string(text)) {
		if strings.HasPrefix(strings.TrimSpace(line), "[") {
			break
		}
		if hit := codexSetting.FindStringSubmatch(line); hit != nil {
			found[hit[1]] = first(strings.ReplaceAll(hit[2], `\\`, `\`), hit[3])
		}
	}
	return found
}

// codexRunners adds the process that wrote each session's latest log line, and when. Older versions don't log that. The one
// inside an app can be of another version than the one in the terminal, with a database of its own.
func codexRunners(root string, all []transcript) {
	if len(all) == 0 {
		return
	}
	for _, file := range codexDatabases(root, "logs") {
		if db, err := openDatabase(file); err == nil {
			addRunners(db, all)
			db.Close()
		}
	}
}

func addRunners(db *sql.DB, all []transcript) {
	for i := range all {
		rows, ok := query(db, "SELECT process_uuid AS process, ts FROM logs WHERE thread_id = ? ORDER BY ts DESC, ts_nanos DESC, id DESC LIMIT 1", all[i].id)
		if !ok {
			return
		}
		if len(rows) == 0 {
			continue
		}
		// "pid:4711:<a random id>"
		if parts := strings.Split(rows[0].str("process"), ":"); len(parts) == 3 {
			pid, err := strconv.ParseInt(parts[1], 10, 32)
			if at := rows[0].time("ts"); err == nil && at.After(all[i].runner.since) {
				all[i].runner = owner{int32(pid), at}
			}
		}
	}
}

// A state besides approval and answer. Of one that's at work there's nothing to say.
const idle = "idle"

// codexStates asks the server in the background that runs the sessions of Codex in a terminal for what the logs don't tell:
// which of them wait for the user, and for what. It speaks JSON-RPC in WebSocket messages on a socket in Codex's folder. This
// only asks for the state of sessions, and never loads, continues or answers one. The server's first client gives its requests
// to OpenAI their name, so ask only for sessions that Codex itself has there.
func codexStates(root string, mine []string) map[string]string {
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
	states, open := map[string]string{}, len(mine)
	for open > 0 {
		message, err := receive(in)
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
