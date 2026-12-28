package sessions

import (
	"os"
	"path/filepath"
	"regexp"
)

// cline, in a terminal or an editor: ~/.cline/data/db/sessions.db has its sessions with their state and process, and
// ~/.cline/data/sessions/<session>/<session>.messages.json what was said.
func cline(root string) reader {
	// It tells which sessions are open. Its background process doesn't belong to one, so there are no commands.
	return reader{tool: "cline", companions: writeAheadLog, tellsProcess: true,
		files: func() []string {
			hits, _ := filepath.Glob(filepath.Join(root, "data", "db", "sessions.db"))
			return hits
		},
		read: func(file string) (found []transcript, ok bool) {
			db, err := openDatabase(file)
			if err != nil {
				return nil, false
			}
			defer db.Close()
			rows, ok := query(db, `SELECT session_id, pid, started_at, updated_at, status, cwd, workspace_root, prompt, metadata_json AS metadata
				FROM sessions WHERE ended_at IS NULL AND is_subagent = 0 AND parent_session_id IS NULL ORDER BY updated_at DESC LIMIT 10`)
			for _, s := range rows {
				pid, _ := s["pid"].(int64)
				t := transcript{id: s.str("session_id"), cwd: first(s.str("cwd"), s.str("workspace_root")),
					title: parseObject([]byte(s.str("metadata"))).str("title"), owner: owner{int32(pid), s.time("started_at")}}
				at := s.time("updated_at")
				t.prompt(clinePrompt(s.str("prompt")), s.time("started_at"))
				switch s.str("status") {
				case "running":
					t.touch(at)
				case "pending":
					t.ask("", approval, "", at)
				default:
					t.endTurn(at)
				}
				found = append(found, t)
			}
			return found, ok
		},
		// The database doesn't change with every message.
		complete: func(all []transcript) []transcript {
			for i, state := range all {
				file := filepath.Join(root, "data", "sessions", state.id, state.id+".messages.json")
				if info, err := os.Stat(file); err != nil || info.Size() > 8<<20 {
					continue
				}
				messages := readObject(file).objs("messages")
				if len(messages) == 0 {
					continue
				}
				t := state
				t.pending, t.asked = nil, nil
				for _, m := range messages[max(0, len(messages)-12):] {
					t.addCline(m)
				}
				if state.isOver() {
					if !t.isOver() {
						t.endTurn(state.lastActivity)
					}
				} else if len(state.asked) > 0 {
					id := ""
					if n := len(t.pending); n > 0 {
						id = t.pending[n-1].id
					}
					t.ask(id, approval, "", state.asked[0].since)
				}
				all[i] = t
			}
			return all
		}}
}

func (t *transcript) addCline(m object) {
	at, text := m.time("ts"), words(m["content"])
	if m.str("role") != "assistant" {
		for _, b := range m.objs("content") {
			if b.str("type") == "tool_result" {
				t.toolFinished(b.str("tool_use_id"), at)
			}
		}
		if text != "" {
			t.prompt(clinePrompt(text), at)
		}
		return
	}
	if m.obj("metadata").str("displayRole") == "error" {
		t.fail(text, at)
		return
	}
	t.reply(text, at)
	calls := false
	for _, b := range m.objs("content") {
		if b.str("type") != "tool_use" {
			continue
		}
		calls = true
		t.toolStarted(b.str("id"), b.str("name"), b.obj("input"), at)
		if b.str("name") == "ask_question" {
			t.ask(b.str("id"), answer, askedIn(b.obj("input")), at)
		}
	}
	if !calls && text != "" {
		t.endTurn(at)
	}
}

var clineInput = regexp.MustCompile(`(?s)<user_input[^>]*>(.*?)(?:</user_input>|$)`)

// clinePrompt reads `<user_input mode="act">Fix the map</user_input>`.
func clinePrompt(text string) string {
	if hit := clineInput.FindStringSubmatch(text); hit != nil {
		return hit[1]
	}
	return text
}
