package sessions

import (
	"database/sql"
	"encoding/json"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"modernc.org/sqlite"
)

// The tools whose sessions can be read, as in Sidelong's Core/Agents/Sources/Transcripts.swift: when a tool's files
// change shape, change both.
func readers() []reader {
	return []reader{
		codex(folder("CODEX_HOME", ".codex")), gemini(folder("", ".gemini/tmp")), qwen(folder("", ".qwen/projects")),
		copilot(folder("COPILOT_HOME", ".copilot")), grok(folder("GROK_HOME", ".grok")), droid(folder("", ".factory/sessions")),
		amp(dataFolder("amp/threads")), kimi(folder("KIMI_CODE_HOME", ".kimi-code")),
		openCode(dataFolder("opencode")), kilo(dataFolder("kilo")), goose(gooseFolder()), cline(folder("CLINE_DIR", ".cline")),
		piFamily("pi", filepath.Join(folder("PI_CODING_AGENT_DIR", ".pi/agent"), "sessions"), "pi", "pi-coding-agent"),
		piFamily("oh-my-pi", folder("", ".omp/agent/sessions"), "omp"),
		piFamily("auggie", folder("", ".augment/sessions-v2"), "auggie", "auggie-v2"),
		devin(devinFolder()), vibe(folder("VIBE_HOME", ".vibe")), antigravity(folder("", ".gemini/antigravity-cli")),
		cursor(cursorFolder(), folder("", ".grok/agent-host-daemon"), folder("", ".cursor-agents"), folder("", ".molten-glass")),
	}
}

func hasExt(ext string) func(string) bool {
	return func(p string) bool { return filepath.Ext(p) == ext }
}
func hasName(name string) func(string) bool {
	return func(p string) bool { return filepath.Base(p) == name }
}

// gemini: ~/.gemini/tmp/<project>/chats/session-*.jsonl. A message is written again when it changes.
func gemini(root string) reader {
	return reader{tool: "gemini-cli", commands: []string{"gemini"},
		files: func() []string {
			return walk(root, func(p string) bool {
				return filepath.Ext(p) == ".jsonl" && filepath.Base(filepath.Dir(p)) == "chats"
			})
		},
		read: func(file string) ([]transcript, bool) {
			head, tail, ok := ends(file, 64<<10, 512<<10)
			if !ok {
				return nil, true
			}
			t := transcript{}
			lines(head, func(o object) { t.id = first(t.id, o.str("sessionId")) }, `"sessionId"`)
			t.id = first(t.id, filepath.Base(file))
			project, _ := os.ReadFile(filepath.Join(filepath.Dir(filepath.Dir(file)), ".project_root"))
			t.cwd = strings.TrimSpace(string(project))
			lines(tail, func(o object) {
				at, text := o.time("timestamp"), words(o["content"])
				switch o.str("type") {
				case "user":
					t.prompt(text, at)
				case "gemini":
					t.reply(text, at)
					calls := o.objs("toolCalls")
					for _, c := range calls {
						t.toolFinished(c.str("id"), at)
						if s := c.str("status"); s != "success" && s != "error" && s != "cancelled" {
							t.toolStarted(c.str("id"), c.str("name"), c.obj("args"), at)
						}
					}
					// An answer without tool calls is the last one.
					if len(calls) == 0 && text != "" {
						t.endTurn(at)
					}
				}
			})
			return []transcript{t}, true
		}}
}

// qwen: ~/.qwen/projects/<escaped folder>/chats/*.jsonl.
func qwen(root string) reader {
	return reader{tool: "qwen-code", commands: []string{"qwen", "qwen-code"},
		files: func() []string {
			return walk(root, func(p string) bool {
				return filepath.Ext(p) == ".jsonl" && strings.Contains(filepath.ToSlash(p), "/chats/")
			})
		},
		read: func(file string) ([]transcript, bool) {
			_, tail, ok := ends(file, 0, 512<<10)
			if !ok {
				return nil, true
			}
			t := transcript{id: strings.TrimSuffix(filepath.Base(file), ".jsonl")}
			lines(tail, func(o object) {
				t.cwd = first(o.str("cwd"), t.cwd)
				at, parts, text := o.time("timestamp"), o.obj("message").objs("parts"), ""
				for _, p := range parts {
					if !p.boolean("thought") {
						text += p.str("text")
					}
				}
				switch o.str("type") {
				case "user":
					if text != "" {
						t.prompt(text, at)
					}
				case "tool_result":
					for _, p := range parts {
						t.toolFinished(p.obj("functionResponse").str("id"), at)
					}
				case "assistant":
					t.reply(text, at)
					calls := false
					for _, p := range parts {
						if c := p.obj("functionCall"); c != nil {
							calls = true
							t.toolStarted(c.str("id"), c.str("name"), c.obj("args"), at)
						}
					}
					if !calls && text != "" {
						t.endTurn(at)
					}
				}
			})
			return []transcript{t}, true
		}}
}

// copilot, in the terminal, in VS Code and in its own app: ~/.copilot/session-state/<session>/events.jsonl and workspace.yaml.
// While a session is open, there's a file with the process id next to them.
func copilot(root string) reader {
	sessions := filepath.Join(root, "session-state")
	workspace := func(file string) []string { return []string{filepath.Join(filepath.Dir(file), "workspace.yaml")} }
	return reader{tool: "copilot-cli", commands: []string{"copilot"}, companions: workspace, tellsProcess: true,
		files: func() []string { hits, _ := filepath.Glob(filepath.Join(sessions, "*", "events.jsonl")); return hits },
		read: func(file string) ([]transcript, bool) {
			head, tail, ok := ends(file, 64<<10, 256<<10)
			if !ok {
				return nil, true
			}
			t := transcript{id: filepath.Base(filepath.Dir(file))}
			lines(head, func(o object) { t.cwd = first(o.obj("data").obj("context").str("cwd"), t.cwd) }, `"session.start"`)
			yaml, _ := os.ReadFile(workspace(file)[0])
			for _, line := range strings.Split(string(yaml), "\n") {
				key, value, _ := strings.Cut(line, ":")
				switch value = strings.Trim(value, " \"'\r"); {
				case value == "":
				case key == "cwd":
					t.cwd = value
				case key == "name":
					t.title = value
				}
			}
			goesOn := false // the answer that just ended has tool calls, so there will be another one
			// Helpers in the background work on after the answer, and again when the agent writes to them.
			isAnswered := false
			atWork := map[string]bool{} // those at work, with whether their answer goes on
			helped := func(at time.Time, wasStopped bool) {
				t.touch(at)
				switch {
				case !isAnswered:
				case len(atWork) > 0:
					t.turnOver = &no
				case t.isOver():
				case wasStopped:
					t.stop(at)
				default:
					t.endTurn(at)
				}
			}
			lines(tail, func(o object) {
				at, data, kind, helper := o.time("timestamp"), o.obj("data"), o.str("type"), o.str("agentId")
				switch {
				case kind == "permission.requested" || kind == "program.permission_requested":
					// The user's own hook has already decided some.
					if data.boolean("resolvedByHook") {
						return
					}
					what, text := data.obj("permissionRequest"), ""
					if command := what.str("fullCommandText"); command != "" {
						text = "Bash: " + command
					}
					for _, p := range t.pending {
						if text == "" && p.id == what.str("toolCallId") {
							text = p.summary
						}
					}
					t.ask(data.str("requestId"), approval, first(text, what.str("intention")), at)
				case kind == "permission.completed":
					t.answered(data.str("requestId"), at)
				case kind == "subagent.started" && data.str("executionMode") == "background":
					if helper != "" {
						atWork[helper] = true
					}
					t.touch(at)
				case kind == "subagent.completed" || kind == "subagent.failed":
					delete(atWork, helper)
					helped(at, data.boolean("cancelled"))
				case helper != "":
					goesOn, isAtWork := atWork[helper]
					switch kind {
					case "user.message", "assistant.turn_start":
						atWork[helper] = true
					case "assistant.message":
						if isAtWork {
							atWork[helper] = len(data.objs("toolRequests")) > 0
						}
					case "assistant.turn_end":
						if !goesOn {
							delete(atWork, helper)
						}
					case "session.error":
						delete(atWork, helper)
					}
					helped(at, false)
				case kind == "session.resume":
					if !data.boolean("sessionWasActive") {
						clear(atWork) // none outlived the process
					}
				case kind == "user.message":
					if data.str("source") == "" { // skills and other agents write in the user's name
						isAnswered = false
						t.prompt(data.str("content"), at)
					}
				case kind == "assistant.turn_start":
					t.turnOver, goesOn, isAnswered = &no, false, false
					t.touch(at)
				case kind == "assistant.message":
					t.reply(data.str("content"), at)
					goesOn = len(data.objs("toolRequests")) > 0
				case kind == "tool.execution_start":
					id, input := data.str("toolCallId"), data.obj("arguments")
					t.toolStarted(id, data.str("toolName"), input, at)
					switch data.str("toolName") {
					case "ask_user":
						t.ask(id, answer, askedIn(input), at)
					case "exit_plan_mode":
						t.ask(id, approval, "Plan", at)
					}
				case kind == "tool.execution_complete":
					t.toolFinished(data.str("toolCallId"), at)
				case kind == "assistant.turn_end":
					if len(t.pending) > 0 || goesOn || t.isOver() {
						return
					}
					isAnswered = true
					helped(at, false)
				case kind == "session.error":
					isAnswered = false
					t.fail(data.str("message"), at)
					code := data.str("errorCode")
					if data.str("errorType") == "quota" || code == "user_weekly_rate_limited" || code == "user_global_rate_limited" {
						t.lastEvent = "limited"
					}
				case kind == "abort" || kind == "session.shutdown":
					if isAnswered = false; !t.isOver() {
						t.stop(at)
					}
				}
			})
			return []transcript{t}, true
		},
		complete: func(all []transcript) []transcript {
			for i, t := range all {
				locks, _ := filepath.Glob(filepath.Join(sessions, t.id, "inuse.*.lock")) // "inuse.4711.lock"
				for _, lock := range locks {
					pid, err := strconv.ParseInt(strings.Split(filepath.Base(lock), ".")[1], 10, 32)
					info, _ := os.Stat(lock)
					if err == nil && info != nil && info.ModTime().After(all[i].owner.since) {
						all[i].owner = owner{int32(pid), info.ModTime()}
					}
				}
				if all[i].owner.pid == 0 {
					all[i].isOpen = &no
				}
			}
			return all
		}}
}

// grok: ~/.grok/sessions/<escaped folder>/<session>/updates.jsonl, events.jsonl for the approvals, and summary.json.
// ~/.grok/active_sessions.json has those open in terminals with their processes. Version 2 has its sessions in ~/.grok/agent-host.
func grok(root string) reader {
	isHost := hasExt(".sqlite")
	events := func(file string) []string {
		if isHost(file) {
			return hostCompanions(file)
		}
		return []string{filepath.Join(filepath.Dir(file), "events.jsonl")}
	}
	list := func() []object {
		data, _ := os.ReadFile(filepath.Join(root, "active_sessions.json"))
		var open any
		json.Unmarshal(data, &open)
		return objects(open)
	}
	log := grokLog{latest: map[string]grokLine{}}
	// An editor's `grok agent stdio` has all of its threads. `grok agent leader` runs those of the terminals.
	return reader{tool: "grok", commands: []string{"grok"}, servers: []string{"agent"}, companions: events, tellsProcess: true,
		files: func() []string {
			return append(walk(filepath.Join(root, "sessions"), hasName("updates.jsonl")), hostFiles(filepath.Join(root, "agent-host"))...)
		},
		read: func(file string) ([]transcript, bool) {
			if isHost(file) {
				return readHost(file)
			}
			dir := filepath.Dir(file)
			summary := readObject(filepath.Join(dir, "summary.json"))
			_, tail, ok := ends(file, 0, 256<<10)
			if !ok {
				return nil, true
			}
			escaped, _ := url.PathUnescape(filepath.Base(filepath.Dir(dir)))
			t := transcript{id: first(summary.obj("info").str("id"), filepath.Base(dir)),
				cwd: first(summary.obj("info").str("cwd"), escaped), title: first(summary.str("generated_title"), summary.str("session_summary"))}
			text, speaker := "", "" // messages come in chunks
			lines(tail, func(o object) {
				u := o.obj("params").obj("update")
				kind, at := u.str("sessionUpdate"), o.time("timestamp")
				if kind == "" {
					return
				}
				if kind != speaker {
					text = ""
				}
				speaker = kind
				text += u.obj("content").str("text")
				switch kind {
				case "user_message_chunk":
					t.prompt(text, at)
				case "agent_message_chunk":
					t.reply(text, at)
					t.turnOver = &no
				case "agent_thought_chunk":
					t.lastEvent, t.turnOver = "thinking", &no
					t.touch(at)
				case "tool_call":
					id, input := u.str("toolCallId"), u.obj("rawInput")
					t.toolStarted(id, u.str("title"), input, at)
					switch first(u.obj("_meta").obj("x.ai/tool").str("name"), u.str("title")) {
					case "ask_user_question":
						t.ask(id, answer, askedIn(input), at)
					case "exit_plan_mode":
						t.ask(id, approval, "Plan", at)
					}
				case "tool_call_update":
					if s := u.str("status"); s == "completed" || s == "failed" {
						t.toolFinished(u.str("toolCallId"), at)
					}
				case "turn_completed":
					switch u.str("stop_reason") {
					case "error":
						t.fail(u.str("agent_result"), at)
					case "cancelled":
						t.stop(at)
					default:
						t.endTurn(at)
					}
				}
			})
			// The requests have no id, but come one after the other.
			var since time.Time
			_, latest, _ := ends(events(file)[0], 0, 32<<10)
			lines(latest, func(o object) {
				if since = (time.Time{}); o.str("type") == "permission_requested" {
					since = o.time("ts")
				}
			}, `"permission_re`, `"turn_`)
			if n := len(t.pending); t.goesOn() && len(t.asked) == 0 && !since.IsZero() {
				id := ""
				if n > 0 { // it writes down a call right before it asks for it, and the next one after the answer
					id = t.pending[n-1].id
				}
				t.ask(id, approval, "", since)
			}
			return []transcript{t}, true
		},
		// Every terminal is in the list. A `grok -p` or an editor's `grok agent` isn't.
		terminals: func() (found []int32) {
			for _, o := range list() {
				found = append(found, o.whole("pid"))
			}
			return found
		},
		complete: func(all []transcript) []transcript {
			for _, o := range list() {
				for i := range all {
					if pid := o.whole("pid"); pid > 0 && all[i].id == o.str("session_id") {
						all[i].owner = owner{pid, o.time("opened_at")}
					}
				}
			}
			if len(all) > 0 {
				log.read(filepath.Join(root, "logs", "unified.jsonl"))
			}
			for i, t := range all {
				if last, ok := log.latest[t.id]; ok && t.owner.pid == 0 && !exists(filepath.Join(root, "agent-host", "sessions", t.id)) {
					if all[i].runner = last.by; last.isEnd {
						all[i].isOpen = &no
					}
				}
			}
			return all
		}}
}

// grokLog is Grok's own log. Each line has the process that wrote it and, if it's about one, the session.
type grokLog struct {
	stamp  stamp
	latest map[string]grokLine // the last line of each session
}

type grokLine struct {
	by    owner
	isEnd bool
}

func (l *grokLog) read(file string) {
	info, err := os.Stat(file)
	if err != nil || l.stamp == (stamp{info.ModTime(), info.Size()}) {
		return
	}
	// Only what's new, with a line that may have been half written.
	most := int64(1 << 20)
	if l.stamp.size > 0 && info.Size() >= l.stamp.size {
		most = min(most, info.Size()-l.stamp.size+8<<10)
	}
	l.stamp = stamp{info.ModTime(), info.Size()}
	_, tail, _ := ends(file, 0, most)
	lines(tail, func(o object) {
		if id, pid := o.str("sid"), o.whole("pid"); id != "" && pid > 0 {
			l.latest[id] = grokLine{owner{pid, o.time("ts")}, strings.HasPrefix(o.str("msg"), "session_end")}
		}
	}, `"sid"`)
}

// droid: ~/.factory/sessions/<escaped folder>/<session>.jsonl.
func droid(root string) reader {
	return reader{tool: "droid", commands: []string{"droid"},
		files: func() []string { return walk(root, hasExt(".jsonl")) },
		read: func(file string) ([]transcript, bool) {
			head, tail, ok := ends(file, 64<<10, 256<<10)
			if !ok {
				return nil, true
			}
			t := transcript{id: strings.TrimSuffix(filepath.Base(file), ".jsonl")}
			lines(head, func(o object) { t.cwd, t.title = first(o.str("cwd"), t.cwd), o.str("title") }, `"session_start"`)
			lines(tail, func(o object) {
				m, at := o.obj("message"), o.time("timestamp")
				if m == nil {
					return
				}
				text, calls := words(m["content"]), false
				for _, b := range m.objs("content") {
					switch b.str("type") {
					case "tool_result":
						if m.str("role") != "assistant" {
							t.toolFinished(b.str("tool_use_id"), at)
						}
					case "tool_use":
						calls = calls || m.str("role") == "assistant"
					}
				}
				if m.str("role") != "assistant" {
					if text != "" && !strings.HasPrefix(text, "<") {
						t.prompt(text, at)
					}
					return
				}
				t.reply(text, at)
				for _, b := range m.objs("content") {
					if b.str("type") == "tool_use" {
						t.toolStarted(b.str("id"), b.str("name"), b.obj("input"), at)
					}
				}
				if !calls && text != "" {
					t.endTurn(at)
				}
			}, `"message"`)
			return []transcript{t}, true
		}}
}

// amp: ~/.local/share/amp/threads/*.json.
func amp(root string) reader {
	return reader{tool: "amp", commands: []string{"amp"},
		files: func() []string { return walk(root, hasExt(".json")) },
		read: func(file string) ([]transcript, bool) {
			thread := readObject(file)
			if thread == nil {
				return nil, true
			}
			t := transcript{id: first(thread.str("id"), filepath.Base(file)), title: thread.str("title")}
			if trees := thread.obj("env").obj("initial").objs("trees"); len(trees) > 0 {
				t.cwd = uriPath(trees[0].str("uri"))
			}
			all := thread.objs("messages")
			for _, m := range all[max(0, len(all)-10):] {
				text, at := words(m["content"]), m.time("timestamp")
				if at.IsZero() {
					at = m.obj("usage").time("timestamp")
				}
				if m.str("role") != "assistant" {
					if text != "" {
						t.prompt(text, at)
					}
					continue
				}
				t.reply(text, at)
				switch m.obj("state").str("stopReason") {
				case "tool_use":
					t.turnOver = &no
				case "":
				default:
					t.endTurn(at)
				}
			}
			return []transcript{t}, true
		}}
}

// kimi: ~/.kimi-code/sessions/<folder>/<session>/agents/main/wire.jsonl and state.json. Older versions don't log the end of
// a turn; then a session counts as running while its log grows.
func kimi(root string) reader {
	wire := turnLog{markers: []string{`"turn.prompt"`, `"turn.ended"`}, begins: func(o object) bool { return o.str("type") == "turn.prompt" },
		ends: func(o object) bool { return o.str("type") == "turn.ended" }}
	return reader{tool: "kimi-code", commands: []string{"kimi", "kimi-code"},
		files: func() []string {
			return walk(filepath.Join(root, "sessions"), func(p string) bool {
				return filepath.Base(p) == "wire.jsonl" && filepath.Base(filepath.Dir(p)) == "main"
			})
		},
		read: func(file string) ([]transcript, bool) {
			before, tail, _, ok := wire.end(file)
			if !ok {
				return nil, true
			}
			session := filepath.Dir(filepath.Dir(filepath.Dir(file)))
			state := readObject(filepath.Join(session, "state.json"))
			t := transcript{id: filepath.Base(session), cwd: first(state.str("workDir"), state.str("cwd")), title: state.str("title")}
			logsEnds := false
			read := func(o object) {
				at := o.time("time")
				switch kind := o.str("type"); {
				case kind == "turn.prompt" || kind == "turn.steer":
					t.prompt(words(o["input"]), at)
					logsEnds = logsEnds || o["turnId"] != nil
				case kind == "turn.ended":
					logsEnds = true
					switch o.str("reason") {
					case "failed":
						t.fail(o.obj("error").str("message"), at)
					case "cancelled":
						t.stop(at)
					default:
						t.endTurn(at)
					}
				case kind == "turn.cancel" && o.str("target") != "queued":
					t.stop(at)
				case kind == "interaction.request" && o.str("kind") == "approval":
					request := o.obj("request")
					// What it shows the user: a command, a path, an address, or for other tools' own calls all of their input.
					input := request.obj("display")
					if input == nil {
						input = request.obj("input")
					} else if detail := input.obj("detail"); detail != nil {
						input = detail
					}
					t.ask(o.str("id"), approval, callSummary(first(request.str("toolName"), "tool"), input), at)
				case kind == "interaction.request" && o.str("kind") == "question":
					t.ask(o.str("id"), answer, askedIn(o.obj("request")), at)
				case kind == "interaction.resolved":
					t.answered(o.str("id"), at)
				default:
					t.touch(at)
				}
			}
			for _, o := range before {
				read(o)
			}
			lines(tail, read)
			if !logsEnds {
				t.turnOver = nil
			}
			return []transcript{t}, true
		}}
}

func writeAheadLog(file string) []string { return []string{file + "-wal"} }

// query returns a database's rows by column name; nil and false when it can't be read, e.g. because it's locked. One of another
// shape has none.
func query(db *sql.DB, text string, values ...any) ([]object, bool) {
	isShape := func(err error) bool {
		var problem *sqlite.Error
		return errors.As(err, &problem) && problem.Code()&0xff == 1 // SQLITE_ERROR
	}
	rows, err := db.Query(text, values...)
	if err != nil {
		return nil, isShape(err)
	}
	defer rows.Close()
	names, _ := rows.Columns()
	var out []object
	for rows.Next() {
		cells, into := make([]any, len(names)), make([]any, len(names))
		for i := range cells {
			into[i] = &cells[i]
		}
		if rows.Scan(into...) != nil {
			return nil, false
		}
		o := object{}
		for i, name := range names {
			if b, ok := cells[i].([]byte); ok { // some tools keep JSON text in blobs
				cells[i] = string(b)
			}
			if at, ok := cells[i].(time.Time); ok {
				cells[i] = at.Format(time.RFC3339Nano)
			}
			o[name] = cells[i]
		}
		out = append(out, o)
	}
	if err := rows.Err(); err != nil {
		return nil, isShape(err)
	}
	return out, true
}

// openDatabase opens another program's database read-only. Without a write-ahead log nobody has it open, and reading it as
// a plain file then keeps SQLite from wanting to create one.
func openDatabase(file string) (*sql.DB, error) {
	path := (&url.URL{Path: filepath.ToSlash(file)}).EscapedPath()
	if filepath.VolumeName(file) != "" {
		path = "/" + path
	}
	mode := "?mode=ro&_pragma=busy_timeout(500)"
	if !exists(file + "-wal") {
		mode += "&immutable=1"
	}
	return sql.Open("sqlite", "file://"+path+mode)
}

func gooseFolder() string {
	if app := os.Getenv("APPDATA"); app != "" {
		return filepath.Join(app, "Block", "goose", "data", "sessions")
	}
	return dataFolder("goose/sessions")
}

// goose: ~/.local/share/goose/sessions/sessions.db.
func goose(root string) reader {
	return reader{tool: "goose", commands: []string{"goose", "goosed"}, companions: writeAheadLog,
		files: func() []string { hits, _ := filepath.Glob(filepath.Join(root, "sessions.db")); return hits },
		read: func(file string) (found []transcript, ok bool) {
			db, err := openDatabase(file)
			if err != nil {
				return nil, false
			}
			defer db.Close()
			all, ok := query(db, "SELECT * FROM sessions ORDER BY updated_at DESC LIMIT 10")
			for _, s := range all {
				t := transcript{id: s.str("id"), cwd: s.str("working_dir"), title: first(s.str("description"), s.str("name"))}
				messages, read := query(db, `SELECT role, content_json, created_timestamp FROM messages WHERE session_id = ?
					ORDER BY created_timestamp DESC, id DESC LIMIT 10`, t.id)
				ok = ok && read
				for i := len(messages) - 1; i >= 0; i-- {
					m := messages[i]
					var content any
					json.Unmarshal([]byte(m.str("content_json")), &content)
					text, at := words(content), m.time("created_timestamp")
					calls, results := false, false
					if m.str("role") == "assistant" {
						t.reply(text, at)
					}
					for _, b := range objects(content) {
						switch b.str("type") {
						case "toolRequest":
							if m.str("role") == "assistant" {
								value := b.obj("toolCall").obj("value")
								name := value.str("name")
								if i := strings.LastIndex(name, "__"); i >= 0 {
									name = name[i+2:]
								}
								calls = true
								t.toolStarted(b.str("id"), name, value.obj("arguments"), at)
							}
						case "toolResponse":
							results = true
							t.toolFinished(b.str("id"), at)
						}
					}
					if m.str("role") == "assistant" {
						if !calls && text != "" {
							t.endTurn(at)
						}
					} else if !results {
						t.prompt(text, at)
					}
				}
				found = append(found, t)
			}
			return found, ok
		}}
}
