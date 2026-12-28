package sessions

import (
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// antigravity, in a terminal: ~/.gemini/antigravity-cli/conversations/<session>.db, with a protocol buffer for each step.
// conversation_summaries.db next to that folder has the titles. Older sessions are encrypted (.pb), so they don't show.
func antigravity(root string) reader {
	return reader{tool: "antigravity", commands: []string{"agy"}, servers: []string{"server"}, companions: writeAheadLog,
		files: func() []string { hits, _ := filepath.Glob(filepath.Join(root, "conversations", "*.db")); return hits },
		read: func(file string) ([]transcript, bool) {
			db, err := openDatabase(file)
			if err != nil {
				return nil, false
			}
			defer db.Close()
			t := transcript{id: strings.TrimSuffix(filepath.Base(file), ".db")}
			about, ok := query(db, "SELECT data FROM trajectory_metadata_blob WHERE id = 'main'")
			for _, row := range about {
				t.cwd = uriPath(parseMessage(row.str("data")).text(7))
			}
			// The last prompt, what came last and whatever isn't done.
			steps, read := query(db, `
				WITH turn AS (SELECT max(idx) AS first, (SELECT max(idx) FROM steps) AS last FROM steps WHERE step_type = 14)
				SELECT step_type, status, metadata, CASE WHEN step_type IN (14, 15, 17) OR status = 9 THEN step_payload END AS step FROM steps, turn
				WHERE step_format = 0 AND length(step_payload) < 1000000
					AND (idx = first OR idx > first AND (idx > last - 8 OR status NOT IN (3, 4, 5, 6, 7, 12)))
				ORDER BY idx`)
			run := ""
			for _, s := range steps {
				about := parseMessage(s.str("metadata"))
				run = first(about.text(12), run)
				t.addAntigravity(parseMessage(s.str("step")), about, s.whole("step_type"), s.whole("status"))
			}
			ends, readEnds := query(db, "SELECT data FROM executor_metadata ORDER BY idx DESC LIMIT 1")
			for _, row := range ends {
				end := parseMessage(row.str("data"))
				if run == "" || end.text(9) != run {
					continue
				}
				switch end.number(1) {
				case 2:
					t.stop(time.Time{})
				case 1, 3, 6, 11:
					t.fail(t.failure, time.Time{})
				default:
					t.endTurn(time.Time{})
				}
			}
			return []transcript{t}, ok && read && readEnds
		},
		// The titles, and which are of subagents.
		complete: func(all []transcript) []transcript {
			summaries := filepath.Join(root, "conversation_summaries.db")
			if len(all) == 0 || !exists(summaries) {
				return all
			}
			db, err := openDatabase(summaries)
			if err != nil {
				return all
			}
			defer db.Close()
			var ids []any
			for _, t := range all {
				ids = append(ids, t.id)
			}
			rows, _ := query(db, `SELECT conversation_id AS id, title, parent_conversation_id AS parent FROM conversation_summaries
				WHERE conversation_id IN (?`+strings.Repeat(",?", len(ids)-1)+")", ids...)
			for _, row := range rows {
				i := slices.IndexFunc(all, func(t transcript) bool { return t.id == row.str("id") })
				if i < 0 {
					continue
				}
				if all[i].title = row.str("title"); row.str("parent") != "" {
					all = slices.Delete(all, i, i+1)
				}
			}
			return all
		}}
}

// addAntigravity: 14 is a prompt, 15 a reply, 17 an error, everything else a tool. Status 9 waits for the user; 3 to 7 and 12 are
// done, invalid, cleared, canceled, failed and interrupted.
func (t *transcript) addAntigravity(step, about message, kind, status int32) {
	at := about.timestamp(8)
	if at.IsZero() {
		at = about.timestamp(1)
	}
	switch kind {
	case 14:
		t.prompt(step.in(19).text(2), at)
	case 15:
		if t.failure != "" {
			t.endTurn(at) // it tried again
		}
		t.reply(step.in(20).text(1), at)
		t.turnOver = &no
	case 17:
		t.fail(first(step.in(24).in(3).text(2), step.in(24).in(3).text(1)), at)
	default:
		call := about.in(4)
		id, input := call.text(1), parseObject([]byte(call.text(3)))
		if id == "" {
			t.touch(at)
			return
		}
		t.toolStarted(id, call.text(2), input, at)
		if status >= 3 && status <= 7 || status == 12 {
			t.toolFinished(id, at)
		}
		if waits := step.in(56); status == 9 && (waits.has(22) || waits.has(20)) {
			t.ask(id, answer, askedIn(input), at)
		} else if status == 9 {
			t.ask(id, approval, "", at)
		}
	}
}
