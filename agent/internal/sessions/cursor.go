package sessions

import (
	"database/sql"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// cursorApp is transcript.app for the chats of the desktop app that was called Cursor until November 2026, now Grok Build.
const cursorApp = "cursor"

func cursorFolder() string {
	if app := os.Getenv("APPDATA"); app != "" {
		return filepath.Join(app, "Cursor")
	}
	return folder("", ".config/Cursor")
}

// cursor: its chats are in ~/.config/Cursor/User/globalStorage/state.vscdb, or in its new window's background program (hosts),
// which copies them there.
func cursor(root string, hosts ...string) reader {
	database := filepath.Join(root, "User", "globalStorage", "state.vscdb")
	return reader{tool: "cursor", commands: []string{"cursor", "grok build", "grok-build"}, isApp: true,
		companions: func(file string) []string {
			if file == database {
				return writeAheadLog(file)
			}
			return hostCompanions(file)
		},
		files: func() []string {
			found := hostFiles(hosts...)
			if exists(database) {
				found = append(found, database)
			}
			return found
		},
		read: func(file string) (found []transcript, ok bool) {
			if file == database {
				found, ok = cursorChats(file)
			} else {
				found, ok = readHost(file)
			}
			for i := range found {
				found[i].app, found[i].asksForGood = cursorApp, true
			}
			return found, ok
		},
		// Chats that were copied to the new window go on there.
		complete: func(all []transcript) []transcript {
			known := map[string]bool{}
			return slices.DeleteFunc(all, func(t transcript) bool {
				was := known[t.id]
				known[t.id] = true
				return was
			})
		}}
}

func cursorChats(file string) (found []transcript, ok bool) {
	db, err := openDatabase(file)
	if err != nil {
		return nil, false
	}
	defer db.Close()
	if tables, ok := query(db, "SELECT 1 FROM sqlite_master WHERE name = 'composerHeaders'"); len(tables) == 0 {
		return nil, ok
	}
	rows, ok := query(db, `
		WITH chats AS (
			SELECT composerId, lastUpdatedAt, json_extract(value, '$.name') AS name,
				coalesce(json_extract(value, '$.workspaceIdentifier.uri.fsPath'), json_extract(value, '$.workspaceIdentifier.uri.path')) AS folder,
				coalesce(json_extract(value, '$.workspaceIdentifier.configPath.fsPath'), json_extract(value, '$.workspaceIdentifier.configPath.path')) AS workspace,
				json_extract(value, '$.hasBlockingPendingActions') AS blocked, json_extract(value, '$.hasPendingPlan') AS plan
			FROM composerHeaders WHERE isArchived IS NOT 1 AND isSubagent IS NOT 1
				AND lastUpdatedAt > (SELECT max(lastUpdatedAt) - 86400000 FROM composerHeaders)
				AND CASE WHEN json_valid(value) THEN json_extract(value, '$.isDraft') IS NOT 1 ELSE 0 END
			ORDER BY blocked IS 1 OR plan IS 1 DESC, lastUpdatedAt DESC LIMIT 10)
		SELECT composerId AS id, lastUpdatedAt AS updated, blocked, plan, name, folder, workspace,
			json_extract(CAST(d.value AS TEXT), '$.status') AS status,
			json_array_length(CAST(d.value AS TEXT), '$.generatingBubbleIds') AS generating
		FROM chats JOIN cursorDiskKV d ON d.key = 'composerData:' || composerId AND json_valid(CAST(d.value AS TEXT))`)
	for _, row := range rows {
		t := transcript{id: row.str("id"), cwd: cursorPlace(row), title: row.str("name")}
		messages, read := cursorMessages(db, t.id)
		ok = ok && read
		for _, m := range messages {
			t.addCursor(m)
		}
		updated := row.time("updated")
		if t.lastActivity.After(updated) {
			updated = t.lastActivity
		}
		call := pendingTool{started: updated}
		if n := len(t.pending); n > 0 {
			call = t.pending[n-1]
		}
		switch status := row.str("status"); {
		case row.whole("blocked") == 1:
			if len(t.asked) == 0 {
				t.ask(call.id, approval, "", call.started)
			}
		case row.whole("generating") > 0 || status == "generating":
			t.turnOver = &no
		case len(t.asked) > 0 && status != "aborted":
		default:
			if t.endTurn(updated); status == "aborted" {
				t.lastEvent = "interrupted"
			}
			if row.whole("plan") == 1 {
				t.ask("", approval, "Plan", updated)
			}
		}
		t.touch(updated)
		found = append(found, t)
	}
	return found, ok
}

// cursorPlace is the folder of a chat's window. Of a workspace with several, it's where its file is. Windows without a folder, and
// workspaces that weren't saved, have none.
func cursorPlace(row object) string {
	if folder := row.str("folder"); folder != "" {
		return folder
	}
	if file := row.str("workspace"); strings.HasSuffix(file, ".code-workspace") {
		return filepath.Dir(file)
	}
	return home()
}

// cursorMessages are the last prompt and the last few messages after it.
func cursorMessages(db *sql.DB, chat string) (found []object, ok bool) {
	const user = 1
	last, ok := query(db, `
		SELECT json_extract(m.value, '$.bubbleId') AS id, json_extract(m.value, '$.type') AS type
		FROM cursorDiskKV d, json_each(CAST(d.value AS TEXT), '$.fullConversationHeadersOnly') m WHERE d.key = ? ORDER BY m.key DESC LIMIT 500`,
		"composerData:"+chat)
	prompt := slices.IndexFunc(last, func(m object) bool { return m.whole("type") == user })
	var wanted []object
	if prompt < 0 {
		wanted = last[:min(8, len(last))]
	} else {
		wanted = append(slices.Clone(last[:min(8, prompt)]), last[prompt])
	}
	for _, m := range slices.Backward(wanted) {
		rows, read := query(db, `
			SELECT json_extract(j, '$.type') AS type, json_extract(j, '$.text') AS text, json_extract(j, '$.createdAt') AS at,
				json_extract(j, '$.toolFormerData.toolCallId') AS call, json_extract(j, '$.toolFormerData.name') AS tool,
				json_extract(j, '$.toolFormerData.status') AS status, json_extract(j, '$.toolFormerData.additionalData.status') AS answer,
				ifnull(json_extract(j, '$.toolFormerData.params'), json_extract(j, '$.toolFormerData.rawArgs')) AS input
			FROM (SELECT CAST(value AS TEXT) AS j FROM cursorDiskKV WHERE key = ?) WHERE json_valid(j)`, "bubbleId:"+chat+":"+m.str("id"))
		ok = ok && read
		found = append(found, rows...)
	}
	return found, ok
}

func (t *transcript) addCursor(m object) {
	at, call := m.time("at"), m.str("call")
	if m.whole("type") == 1 {
		t.prompt(m.str("text"), at)
		return
	}
	t.reply(m.str("text"), at)
	if m.str("tool") == "" {
		return
	}
	input := parseObject([]byte(m.str("input")))
	t.toolStarted(call, m.str("tool"), input, at)
	status := m.str("status")
	if m.str("tool") == "ask_question" && m.str("answer") == "pending" && status != "cancelled" && status != "error" {
		t.ask(call, answer, askedIn(input), at)
	} else if status != "loading" {
		t.toolFinished(call, at)
	}
}
