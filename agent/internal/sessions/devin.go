package sessions

import (
	"os"
	"path/filepath"
	"time"
)

func devinFolder() string {
	if set := os.Getenv("DEVIN_SESSIONS_DIR"); set != "" {
		return set
	}
	return dataFolder("devin/cli")
}

// devin: its local sessions, ~/.local/share/devin/cli/sessions.db. It doesn't tell that it waits for an approval.
func devin(root string) reader {
	return reader{tool: "devin", commands: []string{"devin"}, companions: writeAheadLog,
		files: func() []string { hits, _ := filepath.Glob(filepath.Join(root, "sessions.db")); return hits },
		read: func(file string) (found []transcript, ok bool) {
			db, err := openDatabase(file)
			if err != nil {
				return nil, false
			}
			defer db.Close()
			rows, ok := query(db, `SELECT id, working_directory, title, last_activity_at FROM sessions WHERE hidden IS NOT 1
				ORDER BY last_activity_at DESC LIMIT 10`)
			for _, s := range rows {
				t := transcript{id: s.str("id"), cwd: s.str("working_directory"), title: s.str("title")}
				// A session is a tree, with branches where the user went back. main_chain_id is the last message of the one in use.
				messages, read := query(db, `WITH RECURSIVE chain(node_id, parent_node_id, chat_message, created_at, depth) AS (
						SELECT node_id, parent_node_id, chat_message, created_at, 0 FROM message_nodes
						WHERE session_id = ?1 AND node_id = (SELECT main_chain_id FROM sessions WHERE id = ?1)
						UNION ALL
						SELECT m.node_id, m.parent_node_id, m.chat_message, m.created_at, depth + 1
						FROM message_nodes m JOIN chain c ON m.node_id = c.parent_node_id WHERE m.session_id = ?1 AND depth < 11
					) SELECT chat_message, created_at FROM chain ORDER BY depth DESC`, t.id)
				ok = ok && read
				for _, m := range messages {
					t.addDevin(parseObject([]byte(m.str("chat_message"))), m.time("created_at"))
				}
				t.touch(s.time("last_activity_at"))
				found = append(found, t)
			}
			return found, ok
		}}
}

func (t *transcript) addDevin(m object, at time.Time) {
	text := words(m["content"])
	switch m.str("role") {
	case "user":
		// Notes of the program come in the user's name.
		if real, told := m.obj("metadata")["is_user_input"].(bool); real || !told {
			t.prompt(text, at)
		}
	case "tool":
		t.toolFinished(m.str("tool_call_id"), at)
	case "assistant":
		t.reply(text, at)
		calls := m.objs("tool_calls")
		for _, call := range calls {
			function := call.obj("function")
			if function == nil {
				function = call
			}
			input := function.obj("arguments")
			if input == nil {
				input = parseObject([]byte(function.str("arguments")))
			}
			t.toolStarted(call.str("id"), function.str("name"), input, at)
			if function.str("name") == "ask_user_question" {
				t.ask(call.str("id"), answer, askedIn(input), at)
			}
		}
		if len(calls) == 0 {
			t.endTurn(at)
		}
	}
}
