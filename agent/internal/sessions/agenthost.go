package sessions

import (
	"database/sql"
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"path/filepath"
	"time"
)

// The chats of an agent host: the background program of Grok Build's desktop app, which was called Cursor, and of version 2 of
// its terminal tool. As in Sidelong's Core/Agents/Sources/AgentHostChats.swift. Each is a folder, sessions/<chat>, with meta.json
// and session.sqlite. In the latter, everything is stored by its hash, from the chat's state (whose hash is in meta.json) down to
// a turn's steps, most of it as protocol buffers. An open approval can't be told from a tool that takes long.

// hostFiles lists the databases of the hosts with their data in these folders. A second backend or host has a folder inside.
func hostFiles(roots ...string) (found []string) {
	for _, root := range roots {
		for _, inside := range []string{"", "backends/*", "hosts/*"} {
			hosts, _ := filepath.Glob(filepath.Join(root, filepath.FromSlash(inside), "sessions"))
			for _, sessions := range hosts {
				helpers, _ := hostSubagents(filepath.Dir(sessions))
				hits, _ := filepath.Glob(filepath.Join(sessions, "*", "session.sqlite"))
				for _, file := range hits {
					if !helpers[filepath.Base(filepath.Dir(file))] {
						found = append(found, file)
					}
				}
			}
		}
	}
	return found
}

func hostCompanions(file string) []string {
	return append(writeAheadLog(file), filepath.Join(filepath.Dir(file), "meta.json"))
}

func readHost(file string) ([]transcript, bool) {
	folder := filepath.Dir(file)
	meta := readObject(filepath.Join(folder, "meta.json"))
	helpers, ok := hostSubagents(filepath.Dir(filepath.Dir(folder)))
	if meta == nil || !ok {
		return nil, false
	}
	db, err := openDatabase(file)
	if err != nil {
		return nil, false
	}
	defer db.Close()
	id, root := filepath.Base(folder), meta.str("latestRootBlobIdHex")
	if root == "" || helpers[id] {
		return nil, true
	}
	blobs := hostBlobs{db: db}
	t := transcript{id: id, title: meta.str("title"), cwd: home()}
	if paths, _ := meta["workspacePaths"].([]any); len(paths) > 0 {
		t.cwd, _ = paths[0].(string)
	}
	header, state := hostState(blobs.read(root))
	turn := parseMessage(blobs.read(blobs.lastTurn(header, state))).in(1)
	prompt, run := message{}, turn.in(17)
	if all := turn.texts[1]; len(all) > 0 {
		prompt = parseMessage(blobs.read(hash(all[0])))
	}
	at, text := prompt.millis(25), prompt.text(1)
	if at.IsZero() {
		at = run.millis(3)
	}
	if prompt.number(5) == 1 { // the app wrote it, such as when a background task is done
		text = ""
	}
	t.prompt(text, at)
	// The calls that haven't returned aren't steps yet, but their list also has others of the same reply.
	var calls []object
	for _, text := range state.texts[4] {
		calls = append(calls, parseObject([]byte(text)).objs("content")...)
	}
	returned := map[string]bool{}
	for _, id := range state.texts[34] {
		returned[id] = true
	}
	for _, call := range calls {
		if call.str("type") == "tool-result" {
			returned[call.str("toolCallId")] = true
		}
	}
	steps := turn.texts[2]
	for _, step := range steps[max(0, len(steps)-8-len(calls)):] {
		if id, isDone := t.addHost(parseMessage(blobs.read(hash(step))), &blobs); isDone {
			returned[id] = true
		}
	}
	for _, call := range calls {
		if id := call.str("toolCallId"); call.str("type") == "tool-call" && !returned[id] {
			t.startHost(id, call.str("toolName"), call.obj("args"), time.Time{})
		}
	}
	// Until summer 2026 the messages had no times: such a chat is old, whatever its file's date is.
	if !turn.has(17) && t.lastActivity.IsZero() {
		return nil, !blobs.failed
	}
	end := run.millis(4)
	switch run.number(2) {
	case 1:
		t.turnOver = &no
	case 2:
		t.endTurn(end)
	case 3:
		t.fail("", end)
	case 4:
		t.stop(end)
	default: // older ones don't tell
		if len(t.pending) == 0 {
			t.turnOver = nil
		}
	}
	return []transcript{t}, !blobs.failed
}

// hostState is the state itself or, before it, its length and a JSON header that says where the lists are that it had inside
// before.
func hostState(data string) (header object, state message) {
	if len(data) > 5 && data[4] == '{' {
		length := int(binary.LittleEndian.Uint32([]byte(data[:4])))
		if length <= len(data)-4 {
			return parseObject([]byte(data[4 : 4+length])), parseMessage(data[4+length:])
		}
	}
	return nil, parseMessage(data)
}

func hash(blob string) string { return hex.EncodeToString([]byte(blob)) }

type hostBlobs struct {
	db     *sql.DB
	failed bool
}

func (b *hostBlobs) value(text string, values ...any) string {
	rows, ok := query(b.db, text, values...)
	b.failed = b.failed || !ok
	for _, row := range rows {
		return row.str("value")
	}
	return ""
}

func (b *hostBlobs) read(hash string) string {
	return b.value("SELECT value FROM cursorDiskKV WHERE key = ? AND length(value) < 4000000", "agentKv:blob:"+hash)
}

func (b *hostBlobs) lastTurn(header object, state message) string {
	if last := header.str("lastTurn"); last != "" {
		return last
	}
	if turns, _ := header["turns"].([]any); len(turns) == 2 {
		key := func(i int) string { return fmt.Sprintf("agentHost:turns:%012.0f", turns[i]) }
		last := hash(b.value("SELECT value FROM cursorDiskKV WHERE key >= ? AND key < ? ORDER BY key DESC LIMIT 1", key(0), key(1)))
		return last[:min(64, len(last))]
	}
	return hash(state.text(8))
}

// hostTools say something about what goes on, by their number in a step.
var hostTools = map[int]string{1: "Bash", 3: "Delete", 8: "Read", 12: "Edit", 19: "Subagent", 23: hostQuestion}

const hostQuestion = "AskQuestion"

// addHost returns the id of a tool call, and whether it has returned.
func (t *transcript) addHost(step message, blobs *hostBlobs) (id string, isDone bool) {
	switch {
	case step.has(1):
		said := step.in(1)
		t.touch(said.millis(2))
		t.reply(said.text(1), said.millis(3))
	case step.has(2):
		call := step.in(2)
		// One that's too large is somewhere else.
		if full := call.in(34).texts[1]; len(full) > 0 {
			call = parseMessage(blobs.read(hash(full[0]))).in(2)
		}
		done := call.millis(60)
		id = call.text(57)
		for kind, name := range hostTools {
			if !call.has(kind) {
				continue
			}
			input, arguments := call.in(kind).in(1), object{}
			switch name {
			case hostQuestion:
				arguments["question"] = first(input.in(2).text(2), input.text(1))
			case "Bash":
				arguments["command"] = input.text(1)
			default:
				arguments["path"] = input.text(1)
			}
			t.startHost(id, name, arguments, call.millis(59))
			if isDone = !done.IsZero() || call.in(kind).has(2); isDone {
				t.toolFinished(id, done)
			}
			return id, isDone
		}
		t.touch(done)
		return id, !done.IsZero()
	default:
		t.touch(step.in(3).millis(3))
		t.touch(step.in(3).millis(4))
	}
	return "", false
}

func (t *transcript) startHost(id, name string, input object, at time.Time) {
	for _, p := range t.pending {
		if p.id == id {
			return
		}
	}
	if t.toolStarted(id, name, input, at); name == hostQuestion {
		t.ask(id, answer, askedIn(input), at)
	}
}

// hostSubagents are the chats that another one started, which the host keeps next to the sessions. ok is false when that can't be
// read right now.
func hostSubagents(host string) (found map[string]bool, ok bool) {
	file := filepath.Join(host, "data.sqlite")
	if !exists(file) {
		return nil, true
	}
	db, err := openDatabase(file)
	if err != nil {
		return nil, false
	}
	defer db.Close()
	const key = "agentHostDaemon:execConfig:"
	rows, ok := query(db, `
		SELECT id FROM (SELECT substr(key, length(?) + 1) AS id, CAST(value AS TEXT) AS config FROM ItemTable WHERE substr(key, 1, length(?)) = ?)
		WHERE CASE WHEN json_valid(config) THEN json_extract(config, '$.parent.parentSessionId') NOT IN ('', id) ELSE 0 END`, key, key, key)
	found = map[string]bool{}
	for _, row := range rows {
		found[row.str("id")] = true
	}
	return found, ok
}
