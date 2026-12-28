package sessions

import (
	"os"
	"path/filepath"
	"regexp"
	"slices"
)

// cline, in a terminal or an editor: ~/.cline/data/db/sessions.db has its sessions with their state and process, and
// ~/.cline/data/sessions/<session>/<session>.messages.json what was said.
func cline(root string) reader {
	isDatabase := hasExt(".db")
	// It tells which process started a session, but not which one opened it again.
	return reader{tool: "cline", commands: []string{"cline", ".cline"}, servers: []string{"--cline-hub-daemon"}, tellsProcess: true, // npm links its program under the second name
		companions: func(file string) []string {
			if isDatabase(file) {
				return writeAheadLog(file)
			}
			return nil
		},
		files: func() []string {
			database := filepath.Join(root, "data", "db", "sessions.db")
			if !exists(database) {
				return nil
			}
			found := []string{database}
			folders, _ := filepath.Glob(filepath.Join(root, "data", "sessions", "*"))
			for _, f := range folders { // those of its subagents are next to it
				found = append(found, filepath.Join(f, filepath.Base(f)+".messages.json"))
			}
			return found
		},
		read: func(file string) ([]transcript, bool) {
			if isDatabase(file) {
				return clineStates(file)
			}
			return clineMessages(file)
		},
		// The database doesn't change with every message.
		complete: func(all []transcript) (open []transcript) {
			for _, state := range all {
				if state.owner.pid == 0 {
					continue
				}
				i := slices.IndexFunc(all, func(t transcript) bool { return t.id == state.id && t.owner.pid == 0 })
				if i < 0 {
					open = append(open, state)
					continue
				}
				t := all[i]
				t.cwd, t.title, t.owner, t.isOpen, t.lastPrompt = state.cwd, state.title, state.owner, state.isOpen, first(t.lastPrompt, state.lastPrompt)
				if t.turnOver == nil {
					t.turnOver = state.turnOver
				}
				if state.isOver() {
					if !t.isOver() { // in the middle of the work: the user stopped it
						t.stop(state.lastActivity)
					}
				} else if len(state.asked) > 0 {
					t.ask(t.held(), approval, "", state.asked[0].since)
				}
				open = append(open, t)
			}
			return open
		}}
}

// clineStates reads the open sessions, with their processes.
func clineStates(file string) (found []transcript, ok bool) {
	db, err := openDatabase(file)
	if err != nil {
		return nil, false
	}
	defer db.Close()
	rows, ok := query(db, `SELECT * FROM sessions WHERE ended_at IS NULL AND is_subagent = 0 AND parent_session_id IS NULL ORDER BY updated_at DESC LIMIT 10`)
	for _, s := range rows {
		pid := s.whole("pid")
		if pid == 0 {
			continue
		}
		t := transcript{id: s.str("session_id"), cwd: first(s.str("cwd"), s.str("workspace_root")),
			title: parseObject([]byte(s.str("metadata_json"))).str("title"), owner: owner{pid, s.time("started_at")}, isOpen: &yes}
		// It goes up with each new state. At 0 no other process can have it yet: when its own is gone, it crashed.
		if n, ok := s["status_lock"].(int64); ok && n == 0 {
			t.isOpen = nil
		}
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
}

// clineMessages reads what was said last in a session.
func clineMessages(file string) ([]transcript, bool) {
	if info, err := os.Stat(file); err != nil || info.Size() > 8<<20 {
		return nil, true
	}
	o := readObject(file)
	if o == nil {
		return nil, false // it's being written
	}
	messages := o.objs("messages")
	if len(messages) == 0 {
		return nil, true
	}
	t := transcript{id: filepath.Base(filepath.Dir(file))}
	for _, m := range messages[max(0, len(messages)-12):] {
		t.addCline(m)
	}
	return []transcript{t}, true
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
