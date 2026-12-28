package sessions

import (
	"database/sql"
	"path/filepath"
	"strings"
	"time"
)

// openCode: ~/.local/share/opencode/opencode*.db. Version 2 has tables of its own. Kilo Code is made from it. Neither writes
// down that it waits for an approval.
func openCode(root string) reader { return openCodeLike("opencode", root, "opencode", "opencode") }
func kilo(root string) reader     { return openCodeLike("kilo-code", root, "kilo", "kilo", "kilocode") }

func openCodeLike(tool, root, name string, commands ...string) reader {
	return reader{tool: tool, commands: commands, servers: []string{"serve", "web"}, companions: writeAheadLog,
		files: func() []string { hits, _ := filepath.Glob(filepath.Join(root, name+"*.db")); return hits },
		read: func(file string) (found []transcript, ok bool) {
			db, err := openDatabase(file)
			if err != nil {
				return nil, false
			}
			defer db.Close()
			tables, ok := query(db, "SELECT name FROM sqlite_master WHERE name IN ('session_v2', 'session_message', 'part') AND type = 'table'")
			if !ok {
				return nil, false
			}
			has := map[string]bool{}
			for _, t := range tables {
				has[t.str("name")] = true
			}
			sessionTable, messageTable, role := "session", "message", "json_extract(data, '$.role')"
			isNew := has["session_v2"] && has["session_message"]
			if isNew {
				sessionTable, messageTable, role = "session_v2", "session_message", "type"
			}
			all, ok := query(db, "SELECT id, title, directory FROM "+sessionTable+" WHERE parent_id IS NULL ORDER BY time_updated DESC LIMIT 10")
			for _, s := range all {
				t := transcript{id: s.str("id"), cwd: s.str("directory"), title: s.str("title")}
				if strings.HasPrefix(t.title, "New session - ") {
					t.title = ""
				}
				messages, read := query(db, "SELECT id, "+role+` AS role, time_created, json_extract(data, '$.time.completed') AS completed,
					json_extract(data, '$.finish') AS finish, json_extract(data, '$.error.name') AS error,
					json_extract(data, '$.error.data.message') AS reason
					FROM `+messageTable+" WHERE session_id = ? ORDER BY time_created DESC LIMIT 6", t.id)
				ok = ok && read
				// One whose first prompt was never sent would hide the session that goes on in its folder.
				if len(messages) == 0 {
					continue
				}
				for i := len(messages) - 1; i >= 0; i-- {
					var parts []object
					if has["part"] && !isNew {
						parts, read = openCodeParts(db, messages[i].str("id"))
						ok = ok && read
					}
					t.addOpenCode(messages[i], parts)
				}
				found = append(found, t)
			}
			return found, ok
		}}
}

func openCodeParts(db *sql.DB, message string) ([]object, bool) {
	return query(db, `SELECT json_extract(data, '$.type') AS type, json_extract(data, '$.text') AS text, json_extract(data, '$.callID') AS call,
		json_extract(data, '$.tool') AS tool, json_extract(data, '$.state.input') AS input, time_created
		FROM part WHERE message_id = ? AND json_extract(data, '$.synthetic') IS NOT 1
			AND (json_extract(data, '$.type') = 'text'
				OR json_extract(data, '$.type') = 'tool' AND json_extract(data, '$.state.status') IN ('pending', 'running'))
		ORDER BY time_created`, message)
}

func (t *transcript) addOpenCode(m object, parts []object) {
	var text []string
	for _, p := range parts {
		if p.str("type") == "text" && p.str("text") != "" {
			text = append(text, p.str("text"))
		}
	}
	switch m.str("role") {
	case "user":
		t.prompt(strings.Join(text, "\n\n"), m.time("time_created"))
	case "assistant":
		done := m.time("completed")
		t.lastEvent = "text"
		t.touch(m.time("time_created"))
		t.reply(strings.Join(text, "\n\n"), done)
		// Each step of a turn is a message of its own; "tool-calls" means another one follows.
		switch e := m.str("error"); {
		case e == "MessageAbortedError":
			t.stop(time.Time{})
		case e != "":
			t.fail(first(m.str("reason"), e), time.Time{})
		case !done.IsZero() && m.str("finish") != "tool-calls":
			t.endTurn(time.Time{})
		default:
			t.turnOver = &no
			for _, p := range parts {
				if p.str("type") != "tool" {
					continue
				}
				input, at := parseObject([]byte(p.str("input"))), p.time("time_created")
				t.toolStarted(p.str("call"), p.str("tool"), input, at)
				if p.str("tool") == "question" {
					t.ask(p.str("call"), answer, askedIn(input), at)
				}
			}
		}
	}
}
