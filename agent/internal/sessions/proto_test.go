package sessions

import (
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"
)

// The same made-up sessions as in Sidelong's Tests/SidelongTests/ProtoReaderTests.swift.

// proto writes a protocol buffer: numbers, text and other messages by their field.
type proto []byte

func (p proto) with(field int, value any) proto {
	number, isNumber := value.(int)
	if isNumber {
		return binary.AppendUvarint(binary.AppendUvarint(p, uint64(field<<3)), uint64(number))
	}
	text := ""
	switch v := value.(type) {
	case string:
		text = v
	case proto:
		text = string(v)
	}
	return append(binary.AppendUvarint(binary.AppendUvarint(p, uint64(field<<3|2)), uint64(len(text))), text...)
}

func (p proto) sql() string { return "x'" + hex.EncodeToString(p) + "'" }

func sqlText(s string) string { return "'" + strings.ReplaceAll(s, "'", "''") + "'" }

func TestProtoMessage(t *testing.T) {
	m := parseMessage(string(proto{}.with(1, 300).with(2, "one").with(2, "two").with(3, proto{}.with(4, "in")).with(200, 0)))
	if m.number(1) != 300 || m.text(2) != "two" || len(m.texts[2]) != 2 || m.in(3).text(4) != "in" || !m.has(200) || m.has(5) || m.in(5).text(1) != "" {
		t.Fatalf("%+v", m)
	}
	for _, broken := range []string{"0a", "0aff", "0aff01", "08", "08ffffffffffffffffffffffff", "00", "0b", "09aa", "0a7f41", "ffffffffffffffffff01", "0affffffffffffffffff01"} {
		data, _ := hex.DecodeString(broken)
		if m := parseMessage(string(data)); m.has(1) {
			t.Errorf("%s: %+v", broken, m)
		}
	}
	if m := parseMessage("\x08\x01\x0a\xff"); m.number(1) != 1 {
		t.Fatalf("%+v", m)
	}
}

func TestAntigravity(t *testing.T) {
	type step struct {
		kind, status     int
		body             proto
		tool, input, run string
	}
	read := func(end proto, title string, steps ...step) []transcript {
		root, rows := t.TempDir(), ""
		for i, s := range steps {
			about := proto{}.with(1, proto{}.with(1, 1767348000+i)).with(12, first(s.run, "r1"))
			if s.tool != "" {
				about = about.with(4, proto{}.with(1, fmt.Sprint("c", i)).with(2, s.tool).with(3, s.input))
			}
			rows += fmt.Sprintf("INSERT INTO steps VALUES (%d, %d, %d, %s, %s, 0);", i, s.kind, s.status, about.sql(), s.body.with(5, about).sql())
		}
		if end != nil {
			rows += "INSERT INTO executor_metadata VALUES (0, " + end.sql() + ");"
		}
		write(t, root, "conversations/old.pb", "x")
		database(t, filepath.Join(root, "conversations", "s1.db"), `
			CREATE TABLE steps (idx INTEGER, step_type INTEGER, status INTEGER, metadata BLOB, step_payload BLOB, step_format INTEGER);
			CREATE TABLE executor_metadata (idx INTEGER, data BLOB);
			CREATE TABLE trajectory_metadata_blob (id TEXT, data BLOB);
			INSERT INTO trajectory_metadata_blob VALUES ('main', `+proto{}.with(6, "s1").with(7, "file:///home/me/paper%20lantern").sql()+`);`+rows)
		database(t, filepath.Join(root, "conversation_summaries.db"), `
			CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, parent_conversation_id TEXT);
			INSERT INTO conversation_summaries VALUES ('s1', `+title+`);`)
		r := antigravity(root)
		return r.complete([]transcript{one(t, r)})
	}
	const title, folder = "'Lanterns', NULL", "/home/me/paper lantern"
	prompt := step{kind: 14, status: 3, body: proto{}.with(19, proto{}.with(2, "Paint the lantern"))}
	reply := step{kind: 15, status: 3, body: proto{}.with(20, proto{}.with(1, "I looked.\n\nIt is red."))}
	ended := func(reason int) proto { return proto{}.with(1, reason).with(9, "r1") }

	x := read(ended(4), title, prompt, reply)[0]
	expect(t, x, folder, "Lanterns", "", &yes)
	if x.lastPrompt != "Paint the lantern" || x.lastReply != "It is red." || x.lastEvent != "turnEnd" || x.lastActivity.Unix() != 1767348001 {
		t.Fatalf("%+v", x)
	}
	// It works on the reply, or on a run that began by itself after the last one.
	expect(t, read(nil, title, prompt, reply)[0], folder, "Lanterns", "", &no)
	expect(t, read(ended(4), title, prompt, reply, step{kind: 15, status: 8, run: "r2"})[0], folder, "Lanterns", "", &no)
	if x = read(ended(2), title, prompt)[0]; x.lastEvent != "interrupted" {
		t.Fatalf("%+v", x)
	}
	failed := step{kind: 17, status: 3, body: proto{}.with(24, proto{}.with(3, proto{}.with(1, "It stopped.").with(2, "Out of credits")))}
	if x = read(ended(1), title, prompt, failed)[0]; x.failure != "Out of credits" || x.lastEvent != "failed" {
		t.Fatalf("%+v", x)
	}
	if all := read(ended(4), "'Helper', 's0'", prompt, reply); len(all) != 0 {
		t.Fatalf("%+v", all)
	}

	command := step{kind: 21, status: 2, tool: "run_command", input: `{"CommandLine":"make"}`}
	x = read(nil, title, prompt, command)[0]
	expect(t, x, folder, "Lanterns", "Bash: make", &no)
	asks(t, x, "", "")
	// One that waits needn't be the last.
	command.status, command.body = 9, proto{}.with(56, proto{}.with(3, proto{}.with(1, "x")))
	steps := []step{prompt, command}
	for range 12 {
		steps = append(steps, step{kind: 8, status: 3, tool: "view_file", input: "{}"})
	}
	asks(t, read(nil, title, steps...)[0], approval, "Bash: make")
	asks(t, read(nil, title, prompt, step{138, 9, proto{}.with(56, proto{}.with(22, proto{}.with(1, "x"))), "ask_question",
		`{"questions":[{"question":"Which color?","options":["Red"]}]}`, ""})[0], answer, "Which color?")
}

// The chats of version 2 and of its desktop app.
func TestGrokBuild2(t *testing.T) {
	hashed := func(n int) string { return strings.Repeat("\x00", 31) + string(rune(n)) }
	hasTimes, answered := true, ""
	read := func(run proto, pending string, isList bool, parent string, steps ...proto) []transcript {
		root, rows := t.TempDir(), ""
		put := func(n int, value proto) {
			rows += fmt.Sprintf("INSERT INTO cursorDiskKV VALUES ('agentKv:blob:%x', %s);", hashed(n), value.sql())
		}
		prompt := proto{}.with(1, "Paint the lantern")
		if hasTimes {
			prompt = prompt.with(25, 1767348000000)
		}
		put(1, prompt)
		turn, state := proto{}.with(1, hashed(1)), proto{}
		for i, s := range steps {
			turn = turn.with(2, hashed(10+i))
			put(10+i, s)
		}
		if run != nil {
			turn = turn.with(17, run)
		}
		put(2, proto{}.with(1, turn))
		if !isList {
			state = state.with(8, hashed(3)).with(8, hashed(2))
		}
		if pending != "" {
			state = state.with(4, pending)
		}
		if answered != "" {
			state = state.with(34, answered)
		}
		if header := `{"turns":[4,6]}`; isList {
			state = append(append(binary.LittleEndian.AppendUint32(nil, uint32(len(header))), header...), state...)
		}
		put(9, state)
		database(t, filepath.Join(filepath.Dir(write(t, root, "agent-host/sessions/s1/meta.json",
			fmt.Sprintf(`{"title":"Lanterns","workspacePaths":["/home/me/paper-lantern"],"latestRootBlobIdHex":"%x"}`, hashed(9)))), "session.sqlite"), `
			CREATE TABLE cursorDiskKV (key TEXT PRIMARY KEY, value BLOB);
			INSERT INTO cursorDiskKV VALUES ('agentHost:turns:000000000005', `+proto(hashed(2)+"\x00").sql()+`), ('agentHost:turns:000000000006', `+proto(hashed(3)+"\x00").sql()+`);`+rows)
		database(t, filepath.Join(root, "agent-host", "data.sqlite"), `
			CREATE TABLE ItemTable (key TEXT, value BLOB);
			INSERT INTO ItemTable VALUES ('agentHostDaemon:execConfig:s1', '{"parent":{"parentSessionId":"`+parent+`"}}');`)
		r := grok(root)
		file := filepath.Join(root, "agent-host/sessions/s1/session.sqlite")
		found, ok := r.read(file)
		if !ok || len(r.files()) > 0 != (parent == "" || parent == "s1") {
			t.Fatal(ok, r.files())
		}
		write(t, root, "agent-host/data.sqlite", "It is being written, so there's no telling which are of subagents.")
		if _, ok := r.read(file); ok || len(r.files()) != 1 {
			t.Fatal("it was read")
		}
		return r.complete(found)
	}
	status := func(n int) proto {
		return proto{}.with(1, "run").with(2, n).with(3, 1767348000000).with(4, 1767348009000)
	}
	said := proto{}.with(1, proto{}.with(1, "It is red.").with(2, 1767348005000))
	shell := proto{}.with(1, proto{}.with(1, proto{}.with(1, "make"))).with(57, "c")
	for _, isList := range []bool{false, true} {
		x := read(status(2), "", isList, "", proto{}.with(2, shell.with(60, 1767348004000)), said)[0]
		expect(t, x, "/home/me/paper-lantern", "Lanterns", "", &yes)
		if x.lastPrompt != "Paint the lantern" || x.lastReply != "It is red." || x.lastEvent != "turnEnd" || x.lastActivity.Unix() != 1767348009 {
			t.Fatalf("%+v", x)
		}
		expect(t, read(status(1), "", isList, "", proto{}.with(2, shell))[0], "/home/me/paper-lantern", "Lanterns", "Bash: make", &no)
	}
	if a, b := read(status(3), "", false, "", said)[0], read(status(4), "", false, "", said)[0]; a.lastEvent != "failed" || b.lastEvent != "interrupted" {
		t.Fatalf("%+v %+v", a, b)
	}
	expect(t, read(nil, "", false, "", said)[0], "/home/me/paper-lantern", "Lanterns", "", nil)
	if all, own := read(status(2), "", false, "s0", said), read(status(2), "", false, "s1", said); len(all) != 0 || len(own) != 1 {
		t.Fatalf("%+v %+v", all, own)
	}

	question := proto{}.with(1, proto{}.with(2, proto{}.with(1, "q").with(2, "Which color?")))
	asks(t, read(status(1), "", false, "", proto{}.with(2, proto{}.with(23, question).with(57, "c")))[0], answer, "Which color?")
	red := proto{}.with(2, proto{}.with(23, question.with(2, proto{}.with(1, "Red"))).with(57, "c"))
	asks(t, read(status(1), "", false, "", red)[0], "", "")
	calls := `{"role":"assistant","content":[{"type":"text","text":"x"},{"type":"tool-call","toolCallId":"c","toolName":"AskQuestion","args":{"questions":[{"prompt":"Which color?"}]}},
		{"type":"tool-call","toolCallId":"d","toolName":"Shell","args":{"command":"make"}}]}`
	asks(t, read(status(1), calls, false, "")[0], answer, "Which color?")
	// The other call of the same reply still runs.
	for _, x := range [][]transcript{read(status(1), calls, false, "", red), func() []transcript { answered = "c"; return read(status(1), calls, false, "") }()} {
		asks(t, x[0], "", "")
		expect(t, x[0], "/home/me/paper-lantern", "Lanterns", "Bash: make", &no)
	}
	// One from before they had times isn't new because its file is.
	if hasTimes, answered = false, ""; len(read(nil, "", false, "", proto{}.with(1, proto{}.with(1, "It is red.")))) != 0 {
		t.Fatal("a chat without times is shown")
	}
}

// A folder that can't be read is tried again at every look, which must leave nothing open.
func TestHostWithoutMeta(t *testing.T) {
	file := write(t, t.TempDir(), "sessions/s1/session.sqlite")
	database(t, file, "CREATE TABLE cursorDiskKV (key TEXT, value BLOB);")
	before := runtime.NumGoroutine()
	for range 50 {
		if _, ok := readHost(file); ok {
			t.Fatal("it was read")
		}
	}
	if after := runtime.NumGoroutine(); after > before+5 {
		t.Fatal(before, after)
	}
}

func TestCursor(t *testing.T) {
	place, more := `,"workspaceIdentifier":{"uri":{"fsPath":"/home/me/paper-lantern"}}`, ""
	all := func(status, last, header, generating string) []transcript {
		t.Helper()
		root, ids, rows := t.TempDir(), "", ""
		for i := range 20 {
			ids += fmt.Sprintf(`{"bubbleId":"x%d","type":2},`, i)
			rows += fmt.Sprintf(`INSERT INTO cursorDiskKV VALUES ('bubbleId:s1:x%d', '{"type":2}');`, i)
		}
		file := write(t, root, "User/globalStorage/state.vscdb")
		database(t, file, `
			CREATE TABLE composerHeaders (composerId TEXT, value TEXT, lastUpdatedAt INTEGER, isArchived INTEGER, isSubagent INTEGER);
			CREATE TABLE cursorDiskKV (key TEXT UNIQUE, value BLOB);
			INSERT INTO composerHeaders VALUES ('s1', '{"name":"Lanterns"`+place+header+`}', 1767348009000, 0, 0),
				('old', '{}', 1767048009000, 0, 0), ('gone', '{}', 1767348009000, 1, 0), ('sub', '{}', 1767348009000, 0, 1), ('draft', '{"isDraft":true}', 1767348009000, 0, 0);
			INSERT INTO cursorDiskKV SELECT 'composerData:' || composerId, '{}' FROM composerHeaders WHERE composerId <> 's1';
			INSERT INTO cursorDiskKV VALUES ('composerData:s1', CAST('{"status":"`+status+`","generatingBubbleIds":[`+generating+`],"fullConversationHeadersOnly":[{"bubbleId":"b0","type":2},
					{"bubbleId":"b1","type":1},`+ids+`{"bubbleId":"b2","type":2}]}' AS BLOB)),
				('bubbleId:s1:b1', '{"type":1,"text":"Paint the lantern","createdAt":"2026-01-02T10:00:00.000Z"}'), ('bubbleId:s1:b2', `+sqlText(last)+`);`+rows+more)
		r := cursor(root)
		found, ok := r.read(r.files()[0])
		if found = r.complete(append(found, found...)); !ok {
			t.Fatalf("%+v", found)
		}
		return found
	}
	read := func(status, last, header, generating string) transcript {
		t.Helper()
		found := all(status, last, header, generating)
		if len(found) != 1 || found[0].id != "s1" || found[0].app != cursorApp {
			t.Fatalf("%+v", found)
		}
		return found[0]
	}
	const folder = "/home/me/paper-lantern"
	said := `{"type":2,"text":"It is red.","createdAt":"2026-01-02T10:00:05.000Z"}`
	x := read("completed", said, "", "")
	expect(t, x, folder, "Lanterns", "", &yes)
	if x.lastPrompt != "Paint the lantern" || x.lastReply != "It is red." || x.lastEvent != "turnEnd" {
		t.Fatalf("%+v", x)
	}
	if x = read("aborted", said, "", ""); x.lastEvent != "interrupted" {
		t.Fatalf("%+v", x)
	}
	expect(t, read("completed", said, "", `"b2"`), folder, "Lanterns", "", &no)
	x = read("completed", said, `,"hasPendingPlan":true`, "")
	x.endTurnUnlessSince(time.Date(2026, 1, 2, 11, 0, 0, 0, time.UTC)) // it still waits after a restart
	asks(t, x, approval, "Plan")
	// The date of the chat needn't move while it works.
	if x = read("generating", `{"type":2,"text":"It is red.","createdAt":"2026-01-02T10:20:00.000Z"}`, "", ""); x.lastActivity.UTC().Minute() != 20 {
		t.Fatal(x.lastActivity)
	}

	call := func(name, status, input, answer string) string {
		return fmt.Sprintf(`{"type":2,"createdAt":"2026-01-02T10:00:05.000Z","toolFormerData":{"toolCallId":"c","name":"%s","status":"%s","rawArgs":"","params":%q,"additionalData":{"status":"%s"}}}`, name, status, input, answer)
	}
	command := call("run_terminal_command_v2", "loading", `{"command":"make"}`, "")
	x = read("generating", command, "", "")
	expect(t, x, folder, "Lanterns", "Bash: make", &no)
	asks(t, x, "", "")
	asks(t, read("generating", command, `,"hasBlockingPendingActions":true`, ""), approval, "Bash: make")
	expect(t, read("generating", `{"type":2,"toolFormerData":{"toolCallId":"c","name":"edit_file_v2","status":"loading","params":"{\"relativeWorkspacePath\":\"/a/lamp.svg\"}"}}`, "", ""),
		folder, "Lanterns", "edit_file_v2: lamp.svg", &no)
	expect(t, read("aborted", command, "", ""), folder, "Lanterns", "", &yes) // a chat's calls stay as they were when it stopped
	const blocked = `,"hasBlockingPendingActions":true`
	for _, header := range []string{"", blocked} {
		asks(t, read("generating", call("ask_question", "completed", `{"questions":[{"prompt":"Which color?"}]}`, "pending"), header, ""), answer, "Which color?")
	}
	for _, status := range []string{"cancelled", "error"} {
		asks(t, read("generating", call("ask_question", status, `{"questions":[{"prompt":"Which color?"}]}`, "pending"), "", ""), "", "")
	}
	x = read("aborted", call("ask_question", "completed", `{"questions":[{"prompt":"Which color?"}]}`, "pending"), "", "")
	if asks(t, x, "", ""); x.lastEvent != "interrupted" {
		t.Fatalf("%+v", x)
	}

	// Only the last few are read, but those that wait first.
	for i := range 12 {
		more += fmt.Sprintf(`INSERT INTO composerHeaders VALUES ('n%d', '{}', 1767348010000, 0, 0); INSERT INTO cursorDiskKV VALUES ('composerData:n%d', '{}');`, i, i)
	}
	if found := all("generating", "{}", "", ""); slices.ContainsFunc(found, func(x transcript) bool { return x.id == "s1" }) {
		t.Fatalf("%+v", found)
	}
	if found := all("generating", "{}", blocked, ""); found[0].id != "s1" {
		t.Fatalf("%+v", found)
	}
	// One that is broken hides no others.
	more = `INSERT INTO composerHeaders VALUES ('b1', '{"na', 1767348010000, 0, 0), ('b2', '{}', 1767348010000, 0, 0);
		INSERT INTO cursorDiskKV VALUES ('composerData:b1', '{}'), ('composerData:b2', '');`
	expect(t, read("generating", `{"type`, "", ""), folder, "Lanterns", "", &no)
	more = ""

	for want, where := range map[string]string{
		"/home/me/lanterns": `{"configPath":{"fsPath":"/home/me/lanterns/all.code-workspace"}}`,
		home():              `{"configPath":{"fsPath":"/home/me/.config/Cursor/Workspaces/1767348/workspace.json"}}`,
	} {
		place = `,"workspaceIdentifier":` + where
		expect(t, read("completed", said, "", ""), filepath.FromSlash(want), "Lanterns", "", &yes)
	}
}

// An app has its sessions wherever they are, and only its own.
func TestSessionsOfAnApp(t *testing.T) {
	now := time.Now()
	made := func(id, app string, ago time.Duration) transcript {
		x := transcript{id: id, cwd: "/home/me/" + id, app: app}
		x.endTurn(now.Add(-ago))
		return x
	}
	all := []transcript{made("a", cursorApp, time.Minute), made("b", cursorApp, 2*time.Hour), made("c", cursorApp, 25*time.Hour), made("d", "", time.Minute)}
	got := ""
	for _, s := range match("cursor", all, []process{{pid: 7, cwd: "/", started: now.Add(-time.Hour), kind: app}}, false, now, "/home/me") {
		got += fmt.Sprintln(s.SessionID, s.PID, s.Entrypoint)
	}
	if got != "a 0 cursor\nb 0 cursor\n" || len(match("cursor", all, nil, false, now, "/home/me")) != 0 {
		t.Fatal(got)
	}
}
