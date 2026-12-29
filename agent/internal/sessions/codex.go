package sessions

import (
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// codex: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl. As in Sidelong's Core/Agents/Sources/CodexTranscripts.swift,
// CodexDatabases.swift and CodexServer.swift.
func codex(root string) reader {
	var runners lastAnswers[owner]
	var names lastAnswers[codexName]
	var daemon codexServer
	return reader{tool: "codex", commands: []string{"codex"}, servers: []string{"app-server"}, runs: []string{"exec", "e", "review"},
		files: func() []string { return walk(filepath.Join(root, "sessions"), hasExt(".jsonl")) },
		read: func(file string) ([]transcript, bool) {
			head, tail, ok := ends(file, 256<<10, 256<<10)
			if !ok {
				return nil, false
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
						t.askQuestion(p.str("call_id"), input, at)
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
			codexTitles(root, all, &names)
			codexRunners(root, all, &runners)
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
			states := daemon.states(root, open)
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

type codexName struct{ title, project string }

// codexTitles adds the names of sessions and the projects that the ChatGPT app files them under. They're in a database; older
// versions have less in it. While it can't be read, what it said last stays.
func codexTitles(root string, all []transcript, last *lastAnswers[codexName]) {
	files := codexDatabases(root, "state")
	if len(files) == 0 || len(all) == 0 {
		return
	}
	found := map[string]codexName{}
	db := openDatabase(files[0])
	if db != nil {
		readTitles(db, all, found)
		db.close()
	}
	found = last.filled(found, db != nil && !db.failed)
	for i := range all {
		if n, ok := found[all[i].id]; ok {
			all[i].title = n.title
			if all[i].group = n.project; n.project != "" {
				all[i].app = chatGPT
			}
		}
	}
}

func readTitles(db *sqliteFile, all []transcript, found map[string]codexName) {
	name, project, join, hasTitle := "NULL", "NULL", "", false
	columns := db.query("SELECT name FROM pragma_table_info('threads')")
	for _, c := range columns {
		switch c.str("name") {
		case "title":
			hasTitle = true
		case "name":
			name = "t.name"
		case "project_id":
			if hit := db.query("SELECT name FROM sqlite_master WHERE name = 'projects'"); len(hit) > 0 {
				project, join = "p.name", "LEFT JOIN projects p ON p.id = t.project_id"
			}
		}
	}
	if !hasTitle {
		return
	}
	these, ids := among(all)
	rows := db.query("SELECT t.id AS id, t.title AS title, "+name+" AS name, "+project+" AS project FROM threads t "+join+
		" WHERE t.id "+these, ids...)
	for _, row := range rows {
		if id := row.str("id"); id != "" {
			found[id] = codexName{first(row.str("name"), row.str("title")), row.str("project")}
		}
	}
}
