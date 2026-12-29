package sessions

import (
	"database/sql"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"
)

// The same made-up sessions as in Sidelong's Tests/SidelongTests/TranscriptTests.swift and OpenSessionTests.swift.

func write(t *testing.T, root, path string, text ...string) string {
	t.Helper()
	file := filepath.Join(root, filepath.FromSlash(path))
	os.MkdirAll(filepath.Dir(file), 0o755)
	if err := os.WriteFile(file, []byte(strings.Join(text, "\n")), 0o644); err != nil {
		t.Fatal(err)
	}
	return file
}

func one(t *testing.T, r reader) transcript {
	t.Helper()
	files := r.files()
	if len(files) == 0 {
		t.Fatal("no files")
	}
	found, ok := r.read(files[0])
	if !ok || len(found) == 0 {
		t.Fatal("no sessions")
	}
	return found[0]
}

func expect(t *testing.T, got transcript, cwd, title, pending string, over *bool) {
	t.Helper()
	call := ""
	if n := len(got.pending); n > 0 {
		call = got.pending[n-1].summary
	}
	sameEnd := got.turnOver == nil && over == nil || got.turnOver != nil && over != nil && *got.turnOver == *over
	if got.cwd != cwd || got.title != title || call != pending || !sameEnd {
		t.Fatalf("%+v", got)
	}
}

func TestCodex(t *testing.T) {
	root := t.TempDir()
	running := []string{
		`{"timestamp":"2026-01-02T10:00:00Z","type":"session_meta","payload":{"id":"a","cwd":"/home/me/atlas-web","source":"cli"}}`,
		`{"timestamp":"2026-01-02T10:00:01Z","type":"event_msg","payload":{"type":"task_started"}}`,
		`{"timestamp":"2026-01-02T10:00:01Z","type":"event_msg","payload":{"type":"user_message","message":"Fix the map"}}`,
		`{"timestamp":"2026-01-02T10:00:05Z","type":"response_item","payload":{"type":"function_call","name":"exec_command","call_id":"c1","arguments":"{\"cmd\":\"npm test\"}"}}`,
	}
	path := "sessions/2026/01/02/rollout-a.jsonl"
	write(t, root, path, running...)
	expect(t, one(t, codex(root)), "/home/me/atlas-web", "", "Bash: npm test", &no)
	write(t, root, path, append(running,
		`{"timestamp":"2026-01-02T10:00:09Z","type":"response_item","payload":{"type":"function_call_output","call_id":"c1","output":"ok"}}`,
		`{"timestamp":"2026-01-02T10:00:10Z","type":"event_msg","payload":{"type":"agent_message","message":"Changed it.\n\nThe **map** works."}}`,
		`{"timestamp":"2026-01-02T10:00:11Z","type":"event_msg","payload":{"type":"task_complete"}}`)...)
	got := one(t, codex(root))
	expect(t, got, "/home/me/atlas-web", "", "", &yes)
	if got.lastReply != "The map works." || !got.lastActivity.Equal(time.Date(2026, 1, 2, 10, 0, 11, 0, time.UTC)) {
		t.Fatalf("%+v", got)
	}
	write(t, root, path, `{"type":"session_meta","payload":{"id":"b","cwd":"/x","source":{"subagent":"review"}}}`)
	if found, _ := codex(root).read(codex(root).files()[0]); len(found) != 0 {
		t.Fatal("a subagent is a session")
	}
}

func TestOtherLogs(t *testing.T) {
	root := t.TempDir()
	write(t, root, "gemini/p/.project_root", "/home/me/tide-tables\n")
	write(t, root, "gemini/p/chats/session-1.jsonl", `{"sessionId":"s1"}`,
		`{"id":"1","timestamp":"2026-01-02T10:00:00Z","type":"user","content":[{"text":"Hi"}]}`,
		`{"id":"2","timestamp":"2026-01-02T10:00:01Z","type":"gemini","content":"","toolCalls":[{"id":"c","name":"read_file","args":{"absolute_path":"/home/me/tide-tables/a.txt"},"status":"executing"}]}`)
	expect(t, one(t, gemini(filepath.Join(root, "gemini"))), "/home/me/tide-tables", "", "read_file: a.txt", &no)

	write(t, root, "copilot/session-state/s1/workspace.yaml", "id: s1", "cwd: /home/me/birdwatch", "name: Add a bird")
	write(t, root, "copilot/session-state/s1/events.jsonl", `{"type":"user.message","timestamp":"2026-01-02T10:00:00Z","data":{"content":"Add a bird"}}`,
		`{"type":"tool.execution_start","timestamp":"2026-01-02T10:00:02Z","data":{"toolCallId":"c","toolName":"bash","arguments":{"command":"make"}}}`)
	expect(t, one(t, copilot(filepath.Join(root, "copilot"))), "/home/me/birdwatch", "Add a bird", "Bash: make", &no)

	write(t, root, "grok/sessions/x/s1/summary.json", `{"info":{"id":"s1","cwd":"/home/me/atlas-web"},"generated_title":"Maps"}`)
	write(t, root, "grok/sessions/x/s1/updates.jsonl",
		`{"timestamp":1767348000,"params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"All "}}}}`,
		`{"timestamp":1767348000,"params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"good"}}}}`,
		`{"timestamp":1767348000,"params":{"update":{"sessionUpdate":"turn_completed"}}}`)
	got := one(t, grok(filepath.Join(root, "grok")))
	expect(t, got, "/home/me/atlas-web", "Maps", "", &yes)
	if got.lastReply != "All good" {
		t.Fatal(got.lastReply)
	}

	wire := "kimi/sessions/wd/s1/agents/main/wire.jsonl"
	write(t, root, wire, `{"type":"turn.prompt","time":1767348000000,"turnId":1,"input":[{"type":"text","text":"Go"}]}`)
	expect(t, one(t, kimi(filepath.Join(root, "kimi"))), "", "", "", &no)
	old := `{"type":"turn.prompt","time":1767348000000,"input":[{"type":"text","text":"Go"}]}`
	write(t, root, wire, old)
	expect(t, one(t, kimi(filepath.Join(root, "kimi"))), "", "", "", nil)
	// A turn can be longer than what is read of the log.
	steps := slices.Repeat([]string{`{"type":"context.append_loop_event","time":1767348001000,"event":{"type":"tool.result","turnId":"1","result":{"output":"` +
		strings.Repeat("a", 100_000) + `"}}}`}, 9)
	write(t, root, wire, append([]string{old}, steps...)...)
	expect(t, one(t, kimi(filepath.Join(root, "kimi"))), "", "", "", nil)
	long := append([]string{`{"type":"turn.prompt","time":1767348000000,"turnId":1,"input":[{"type":"text","text":"Fix the map"}]}`}, steps...)
	for _, start := range [][]string{nil, append([]string{old}, steps...)} {
		write(t, root, wire, append(start, long...)...)
		if got := one(t, kimi(filepath.Join(root, "kimi"))); !got.goesOn() || got.lastPrompt != "Fix the map" {
			t.Fatalf("%+v", got)
		}
	}
	long = append(long, `{"type":"turn.ended","time":1767348002000,"turnId":1,"reason":"completed"}`)
	for _, after := range [][]string{nil, steps} {
		write(t, root, wire, append(slices.Clip(long), after...)...)
		if got := one(t, kimi(filepath.Join(root, "kimi"))); !got.isOver() || got.lastPrompt != "Fix the map" {
			t.Fatalf("%+v", got)
		}
	}
	// It's read again and again while it grows.
	reader, log := kimi(filepath.Join(root, "kimi")), []string{}
	next := `{"type":"turn.prompt","time":1767348003000,"turnId":2,"input":[{"type":"text","text":"Rest"}]}`
	for _, step := range []struct {
		lines  []string
		prompt string
		isOver bool
	}{{long[:1], "Fix the map", false}, {steps, "Fix the map", false}, {steps, "Fix the map", false}, {long[len(long)-1:], "Fix the map", true},
		{steps, "Fix the map", true}, {[]string{next}, "Rest", false}, {steps, "Rest", false}} {
		log = append(log, step.lines...)
		write(t, root, wire, log...)
		if got := one(t, reader); got.isOver() != step.isOver || got.lastPrompt != step.prompt {
			t.Fatalf("%+v", got)
		}
	}
	write(t, root, wire, append([]string{long[0]}, steps...)...)
	if got := one(t, reader); got.lastPrompt != "Fix the map" { // another file
		t.Fatalf("%+v", got)
	}

	write(t, root, "droid/x/s1.jsonl", `{"type":"session_start","title":"Fix","cwd":"/home/me/a"}`,
		`{"type":"message","timestamp":"2026-01-02T10:00:00Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"c","name":"Execute","input":{"command":"ls"}}]}}`)
	expect(t, one(t, droid(filepath.Join(root, "droid"))), "/home/me/a", "Fix", "Bash: ls", &no)

	write(t, root, "amp/T-1.json", `{"id":"T-1","title":"Boats","env":{"initial":{"trees":[{"uri":"vscode-remote://ssh/home/me/boats"}]}},"messages":[{"role":"user","content":[{"type":"text","text":"Hi"}]},{"role":"assistant","content":[{"type":"text","text":"Yes"}],"state":{"stopReason":"end_turn"}}]}`)
	expect(t, one(t, amp(filepath.Join(root, "amp"))), "/home/me/boats", "Boats", "", &yes)

	write(t, root, "qwen/p/chats/1.jsonl", `{"type":"assistant","cwd":"/home/me/q","timestamp":"2026-01-02T10:00:00Z","message":{"parts":[{"text":"Done"}]}}`)
	expect(t, one(t, qwen(filepath.Join(root, "qwen"))), "/home/me/q", "", "", &yes)
}

func database(t *testing.T, file, text string) {
	t.Helper()
	db, err := sql.Open("sqlite", file)
	if err == nil {
		_, err = db.Exec(text)
	}
	if err != nil {
		t.Fatal(err)
	}
	db.Close()
}

func TestDatabases(t *testing.T) {
	root := t.TempDir()
	database(t, filepath.Join(root, "opencode.db"), `
		CREATE TABLE session (id TEXT, parent_id TEXT, title TEXT, directory TEXT, time_updated INTEGER);
		CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT);
		INSERT INTO session VALUES ('s1', NULL, 'Paint it', '/home/me/paper-lantern', 2), ('sub', 's1', 'x', '/home/me/paper-lantern', 3);
		INSERT INTO message VALUES ('m1', 's1', 1767348000000, '{"role":"user"}');
		INSERT INTO message VALUES ('m2', 's1', 1767348001000, '{"role":"assistant","finish":"tool-calls","time":{"completed":1767348002000}}');`)
	got := one(t, openCode(root))
	expect(t, got, "/home/me/paper-lantern", "Paint it", "", &no)
	if got.lastActivity.Unix() != 1767348002 {
		t.Fatal(got.lastActivity)
	}
	database(t, filepath.Join(root, "sessions.db"), `
		CREATE TABLE sessions (id TEXT, name TEXT, working_dir TEXT, updated_at TEXT);
		CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id TEXT, role TEXT, content_json TEXT, created_timestamp INTEGER);
		INSERT INTO sessions VALUES ('s1', 'Cook', '/home/me/recipe-box', '2026-01-02 10:00:00');
		INSERT INTO messages VALUES (1, 's1', 'user', '[{"type":"text","text":"Cook"}]', 1767348000);
		INSERT INTO messages VALUES (2, 's1', 'assistant', '[{"type":"toolRequest","id":"c","toolCall":{"value":{"name":"developer__shell","arguments":{"command":"ls"}}}}]', 1767348001);`)
	expect(t, one(t, goose(root)), "/home/me/recipe-box", "Cook", "Bash: ls", &no)
}

func TestClaudeCode(t *testing.T) {
	root := t.TempDir()
	write(t, root, "sessions/7.json", `{"sessionId":"s","cwd":"/home/me/atlas.web","status":"waiting","waitingFor":"permission prompt","startedAt":1767348000000,"statusUpdatedAt":1767348005000}`)
	write(t, root, "sessions/8.json", `{"sessionId":"old","cwd":"/home/me","status":"busy","startedAt":1767348000000}`)
	write(t, root, "projects/-home-me-atlas-web/s.jsonl", `{"type":"ai-title","aiTitle":"Maps"}`,
		`{"type":"user","timestamp":"2026-01-02T10:00:00Z","message":{"content":"Fix the map"}}`,
		`{"type":"assistant","timestamp":"2026-01-02T10:00:01Z","message":{"content":[{"type":"tool_use","id":"a","name":"Task","input":{"description":"Look around"}},`+
			`{"type":"tool_use","id":"c","name":"Bash","input":{"command":"npm test","description":"Run the tests"}},`+
			`{"type":"tool_use","id":"d","name":"Bash","input":{"command":"git push","description":"Publish"}}]}}`)
	procs := newProcesses()
	procs.byPID[7] = process{pid: 7, started: time.UnixMilli(1767347999000)}
	found := newClaude(root).scan(procs, time.Now())
	if len(found) != 1 {
		t.Fatalf("%+v", found)
	}
	s := found[0]
	if s.Title != "Maps" || s.Status != "waiting" || s.PendingTool != "Bash: Run the tests" || s.Since != 1767348005000 || s.LastEvent != "tool" {
		t.Fatalf("%+v", s)
	}
}

func TestHowClaudeCodeStopped(t *testing.T) {
	prompt, end := `{"type":"user","message":{"content":"Fix the map"}}`, `{"type":"system","subtype":"turn_duration"}`
	failed := `{"type":"assistant","isApiErrorMessage":true,"message":{"content":[{"type":"text","text":"API Error: Overloaded"}]}}`
	limit := `{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","message":{"content":[{"type":"text","text":"You've hit your limit"}]}}`
	busy := `{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","message":{"content":[{"type":"text","text":"API Error: Too many requests"}]}}`
	compacted := `{"type":"system","subtype":"compact_boundary"}`
	stopped := `{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}`
	reply := `{"type":"assistant","message":{"content":[{"type":"text","text":"The map works."}]}}`
	for _, c := range []struct {
		want  string
		lines []string
	}{
		{"failed", []string{prompt, failed, end}},
		{"limited", []string{prompt, limit, end}},
		{"failed", []string{prompt, busy, end}},
		{"interrupted", []string{prompt, stopped}},
		{"prompt", []string{prompt, failed, prompt}},
		{"turnEnd", []string{prompt, failed, prompt, reply, end}},
		{"turnEnd", []string{prompt, failed, end, compacted}},
	} {
		if got := parseClaude([]byte(strings.Join(c.lines, "\n"))).lastEvent; got != c.want {
			t.Errorf("%s, not %s", got, c.want)
		}
	}
}

func TestWhichTranscriptsAreOpen(t *testing.T) {
	now := time.Now()
	made := func(id, cwd string, ago time.Duration) transcript {
		x := transcript{id: id}
		x.prompt("Go", now.Add(-ago))
		x.cwd = cwd
		return x
	}
	all := []transcript{made("new", "/home/me/a", 5*time.Second), made("other", "/home/me/b", 60*time.Second), made("old", "/home/me/a", 900*time.Second)}
	found := match("codex", all, []process{{pid: 7, cwd: "/home/me/a", started: now.Add(-time.Hour)}}, false, now, "/home/me")
	if len(found) != 1 || found[0].ID != "codex:new" || found[0].PID != 7 || found[0].Status != "busy" {
		t.Fatalf("%+v", found)
	}
	if found = match("codex", all, []process{{pid: 7, cwd: "/home/me/a", started: now.Add(time.Minute)}}, false, now.Add(time.Minute), "/home/me"); len(found) != 0 {
		t.Fatalf("an old transcript is a new process's: %+v", found)
	}
	if found = match("codex", all, []process{{pid: 7, cwd: "/home/me", started: now}}, false, now, "/home/me"); len(found) != 3 {
		t.Fatalf("%+v", found)
	}
	if found = match("copilot-cli", all, []process{{pid: 7, cwd: "/home/me", started: now}}, true, now, "/home/me"); len(found) != 0 {
		t.Fatalf("it would have told: %+v", found)
	}
	if !samePath(`C:\Work\App`, "c:/work/app") || samePath("/a", "/A") {
		t.Fatal("paths")
	}
}

func TestSessionsByTheProcessThatRanThem(t *testing.T) {
	now := time.Now()
	started := now.Add(-25 * time.Hour)
	made := func(id, cwd string, ago time.Duration, pid int32, over bool) transcript {
		x := transcript{id: id, runner: owner{pid, now.Add(-ago)}}
		x.prompt("Go", now.Add(-ago))
		if x.cwd = cwd; over {
			x.endTurn(time.Time{})
		}
		return x
	}
	asking := func(pid int32, ago time.Duration) transcript {
		x := made("asking", "/home/me/a", ago, pid, false)
		x.ask("q", answer, "Which map?", now.Add(-ago))
		return x
	}
	again := asking(7, time.Hour)
	again.runner.since = now
	app, back := asking(7, 2*time.Hour), made("b", "/home/me/b", 0, 9, true)
	app.app, back.app = chatGPT, chatGPT
	for name, c := range map[string]struct {
		all     []transcript
		running []process
		want    string
	}{
		"closed, though another runs": {[]transcript{asking(7, time.Minute)}, []process{{pid: 9, cwd: "/", started: started}}, ""},
		"another has its number":      {[]transcript{asking(7, time.Minute)}, []process{{pid: 7, cwd: "/home/me/a", started: now.Add(-20 * time.Second)}}, ""},
		"a launcher and its program":  {[]transcript{asking(7, time.Minute)}, []process{{pid: 6, cwd: "/x", started: started, programs: []int32{7}}}, "asking 6 waiting,"},
		"opened again since":          {[]transcript{again}, []process{{pid: 7, cwd: "/home/me/a", started: now.Add(-20 * time.Second)}}, "asking 7 idle,"},
		"a terminal's latest": {[]transcript{made("new", "/home/me/a", 0, 7, true), made("old", "/home/me/b", time.Minute, 7, true)},
			[]process{{pid: 7, cwd: "/home/me/a", started: started}}, "new 7 idle,"},
		"a server's": {[]transcript{made("a", "/home/me/b", time.Minute, 7, true), asking(7, 2*time.Hour), made("old", "/home/me/a", 2*time.Hour, 7, true), made("closed", "/home/me/a", 0, 0, true)},
			[]process{{pid: 7, cwd: "/home/me/a", started: started, kind: server}}, "a 7 idle,asking 7 waiting,"},
		"a daemon's, with and without a terminal": {[]transcript{made("a", "/home/me/a", time.Minute, 7, true), made("b", "/home/me/b", time.Minute, 7, true)},
			[]process{{pid: 7, cwd: "/home/me/b", started: started, kind: daemon}, {pid: 8, cwd: "/home/me/a", started: started}}, "a 8 idle,b 0 idle,"},
		"an app that's back":       {[]transcript{back, app}, []process{{pid: 9, cwd: "/x", started: now.Add(-time.Minute), kind: server}}, "b 9 idle,asking 0 idle,"},
		"an app that isn't":        {[]transcript{app}, []process{{pid: 9, cwd: "/x", started: now.Add(-time.Minute), kind: server}}, ""},
		"a terminal isn't the app": {[]transcript{app}, []process{{pid: 9, cwd: "/home/me", started: started}}, ""},
		"nor in its folder":        {[]transcript{app}, []process{{pid: 9, cwd: "/home/me/a", started: started}}, ""},
		"started at the top":       {[]transcript{made("a", "/", 2*time.Hour, 0, true), made("closed", "/home/me/a", 0, 0, true)}, []process{{pid: 7, cwd: "/", started: started}}, "a 7 idle,"},
	} {
		got := ""
		for _, s := range match("codex", c.all, c.running, false, now, "/home/me") {
			got += fmt.Sprintf("%s %d %s,", s.SessionID, s.PID, s.Status)
		}
		if got != c.want {
			t.Errorf("%s: %s", name, got)
		}
	}
}

func TestServersThatDontSayWhatTheyRun(t *testing.T) {
	now := time.Now()
	started := now.Add(-25 * time.Hour)
	made := func(id, cwd string, ago time.Duration) transcript {
		x := transcript{id: id}
		x.prompt("Go", now.Add(-ago))
		x.cwd = cwd
		x.endTurn(time.Time{})
		return x
	}
	list := func(tellsProcess bool, all []transcript, running ...process) (got string) {
		for _, s := range match("opencode", all, running, tellsProcess, now, "/home/me") {
			got += fmt.Sprintf("%s %d,", s.SessionID, s.PID)
		}
		return got
	}
	asking := made("asking", "/home/me/a", 2*time.Hour)
	asking.ask("q", answer, "Which map?", now.Add(-2*time.Hour))
	other := made("b", "/home/me/b", time.Minute)
	for _, k := range []kind{server, daemon} {
		if got := list(false, []transcript{made("home", "/home/me", 0), other, asking}, process{pid: 7, cwd: "/home/me", started: started, kind: k}); got != "home 7,b 0,asking 0," {
			t.Error(k, got)
		}
	}
	if got := list(false, []transcript{made("new", "/home/me/a", 0), other, asking}, process{pid: 7, cwd: "/home/me/a", started: started, kind: server}); got != "new 7,asking 0," {
		t.Error(got)
	}

	// An open session comes before a closed one.
	terminal := process{pid: 8, cwd: "/home/me/a", started: now.Add(-2*time.Hour - 10*time.Second)}
	closed, open := made("closed", "/home/me/a", 0), made("open", "/home/me/a", 2*time.Hour)
	closed.isOpen, open.isOpen = &no, &yes
	if a, b := list(false, []transcript{closed, open}, terminal), list(false, []transcript{closed}, terminal); a != "open 8," || b != "closed 8," {
		t.Error(a, b)
	}
	closed.runner, open.runner = owner{7, now}, owner{7, now.Add(-2 * time.Hour)}
	hub := process{pid: 7, cwd: "/", started: started, kind: daemon}
	if a, b := list(false, []transcript{closed, open}, hub, terminal), list(false, []transcript{closed}, hub, terminal); a != "open 8," || b != "" {
		t.Error(a, b)
	}
	editor := hub
	editor.kind = server
	if got := list(false, []transcript{closed}, editor); got != "closed 7," {
		t.Error(got)
	}
	closed.turnOver = &no
	if got := list(false, []transcript{closed, open}, hub, terminal); got != "open 8,closed 0," {
		t.Error(got)
	}

	// Neither does a server that has said nothing yet have a closed one.
	closed = made("closed", "/home/me/a", 0)
	closed.isOpen = &no
	for _, k := range []kind{server, daemon} {
		if got := list(false, []transcript{closed}, process{pid: 7, cwd: "/home/me/a", started: started, kind: k}); got != "" {
			t.Error(k, got)
		}
	}

	// Cline says who started a session, which can be its background server.
	x := made("a", "/home/me/a", time.Minute)
	x.owner = owner{7, now.Add(-2 * time.Hour)}
	if a, b := list(true, []transcript{x}, hub, terminal), list(true, []transcript{x}, hub); a != "a 8," || b != "a 0," {
		t.Error(a, b)
	}
	x.isOpen = &yes
	if got := list(true, []transcript{x}, hub, process{pid: 8, cwd: "/home/me/b", started: started}); got != "a 0," {
		t.Error("its window may be closed", got)
	}
	x.owner, x.isOpen = owner{}, &yes // it's gone, and another one opened it again
	new := process{pid: 8, cwd: "/home/me/a", started: now.Add(-20 * time.Second)}
	if a, b, c := list(true, []transcript{x}, hub, terminal), list(true, []transcript{x}, hub), list(true, []transcript{x}, new); a != "a 8," || b+c != "" {
		t.Error(a, b, c)
	}
	terminal.cwd, new.cwd = "/home/me/b", "/home/me/b"
	if a, b := list(true, []transcript{x}, hub, terminal), list(true, []transcript{x}, new); a != "a 8," || b != "" {
		t.Error("from another folder", a, b)
	}

	// Grok has a list of its terminals. What runs without one isn't in it.
	launcher := process{pid: 7, programs: []int32{8}}
	if got := unlisted([]process{launcher, {pid: 9}, {pid: 10, kind: server}}, []int32{8, 10}); len(got) != 2 || got[0].pid != 9 {
		t.Error(got)
	}
}

func TestSessionsThatAnotherProcessGoesOnWith(t *testing.T) {
	now := time.Now()
	since := func(pid int32, cwd string, ago time.Duration, k kind) process {
		return process{pid: pid, cwd: cwd, started: now.Add(-ago), kind: k}
	}
	made := func(id, cwd string, ago time.Duration, over bool) transcript {
		x := transcript{id: id, cwd: cwd}
		if x.prompt("Go", now.Add(-ago)); over {
			x.endTurn(time.Time{})
		}
		return x
	}
	day := 25 * time.Hour
	// `codex exec resume`, a moment after its terminal was closed, and one that's over.
	resumed, over, wentOn := made("r", "/home/me/a", 40*time.Second, false), made("o", "/home/me/a", time.Minute, true), made("w", "/home/me/a", time.Minute, true)
	resumed.runner, resumed.isOpen, wentOn.runner = owner{7, now.Add(-42 * time.Second)}, &yes, owner{8, now.Add(-time.Minute)}
	over.isOpen, over.isRun, wentOn.isOpen, wentOn.isRun = &no, true, &no, true
	run := since(8, "/home/me/a", 41*time.Second, oneSession)
	run.isRun = true
	exec := since(8, "/home/me/a", 30*time.Second, oneSession)
	// Codex writes its logs late, and `codex exec` none.
	x := made("a", "/home/me/a", 12*time.Second, false)
	x.runner = owner{7, now.Add(-time.Minute)}
	told, closed, next := x, x, made("next", "/home/me/a", 0, true)
	told.runner.since, closed.isOpen, next.runner = now.Add(-12*time.Second), &no, owner{7, now}
	elsewhere, here := made("open", "/home/me/a", time.Minute, true), made("here", "/home/me/b", 0, true)
	unknown := elsewhere
	elsewhere.isOpen = &yes
	daemons := elsewhere
	daemons.runner = owner{7, now}
	// After that time the logs would say so. The lock of a killed one stays until the next Codex starts.
	killed := made("k", "/home/me/a", time.Minute, false)
	killed.toolStarted("c", "shell", object{"command": "sleep 100"}, now.Add(-50*time.Second))
	killed.runner, killed.isOpen = owner{7, now.Add(-5 * time.Minute)}, &yes
	unlogged, apps := killed, killed
	unlogged.runner, apps.app, apps.isOpen = owner{}, "chatgpt", &no
	hub, terminal, its := since(7, "/", day, daemon), since(8, "/home/me/a", day, oneSession), since(9, "/home/me/a", 10*time.Minute, oneSession)
	its.isRun = true
	later := its
	later.started = now.Add(-20 * time.Second)
	// The prompt can be too long ago to know when it was.
	long := unlogged
	long.turnStarted = time.Time{}
	logged := made("logged", "/x", 24*time.Hour, true)
	logged.runner = owner{7, now.Add(-24 * time.Hour)}
	// The process of a new thread is known some seconds later.
	new, mine := made("new", "/home/me/a", 2*time.Second, false), made("mine", "/home/me/a", time.Minute, true)
	new.app, new.isOpen, mine.runner, mine.isOpen = "chatgpt", &yes, owner{7, now.Add(-time.Minute)}, &yes
	for name, c := range map[string]struct {
		all     []transcript
		running []process
		want    string
	}{
		"resumed at once":                {[]transcript{resumed}, []process{run}, "r 8 busy,"},
		"resumed, but not there":         {[]transcript{resumed}, []process{since(8, "/home/me/a", day, oneSession)}, ""},
		"a run that's over":              {[]transcript{over}, []process{since(8, "/home/me/a", day, oneSession)}, ""},
		"it went on in a terminal":       {[]transcript{wentOn}, []process{since(8, "/home/me/a", day, oneSession)}, "w 8 idle,"},
		"the logs are late":              {[]transcript{x}, []process{since(7, "/", day, oneSession)}, "a 7 busy,"},
		"a server's too":                 {[]transcript{x}, []process{since(7, "/", day, server)}, "a 7 busy,"},
		"a daemon's":                     {[]transcript{x}, []process{since(7, "/", day, daemon), exec}, "a 8 busy,"},
		"its terminal is closed":         {[]transcript{x}, []process{exec}, "a 8 busy,"},
		"its terminal has another":       {[]transcript{next, x}, []process{since(7, "/home/me/a", day, oneSession), exec}, "next 7 idle,a 8 busy,"},
		"closed with its terminal":       {[]transcript{told}, []process{exec}, ""},
		"closed":                         {[]transcript{closed}, []process{exec}, ""},
		"open in another folder, unsaid": {[]transcript{unknown}, []process{since(8, "/home/me/b", day, oneSession)}, ""},
		"open in another folder":         {[]transcript{elsewhere}, []process{since(8, "/home/me/b", 100*time.Second, oneSession)}, "open 8 idle,"},
		"began with no terminal there":   {[]transcript{elsewhere, logged}, []process{since(8, "/home/me/b", day, oneSession)}, ""},
		"a daemon's in another folder":   {[]transcript{daemons}, []process{since(7, "/", day, daemon), since(8, "/home/me/b", day, oneSession)}, "open 8 idle,"},
		"either has it":                  {[]transcript{elsewhere}, []process{since(8, "/home/me/b", 100*time.Second, oneSession), since(9, "/home/me/c", 100*time.Second, oneSession)}, "open 0 idle,"},
		"it crashed":                     {[]transcript{elsewhere}, []process{since(8, "/home/me/b", 20*time.Second, oneSession)}, ""},
		"the other has its own":          {[]transcript{here, elsewhere}, []process{since(8, "/home/me/b", day, oneSession)}, "here 8 idle,"},
		"one of two has its own":         {[]transcript{here, elsewhere}, []process{since(8, "/home/me/b", 100*time.Second, oneSession), since(9, "/home/me/b", 100*time.Second, oneSession)}, "here 0 idle,open 0 idle,"},
		"its run was killed":             {[]transcript{killed}, []process{hub}, ""},
		"next to an unused terminal":     {[]transcript{killed}, []process{hub, terminal}, ""},
		"without logs":                   {[]transcript{unlogged, logged}, []process{hub, terminal}, ""},
		"the logs can't be read":         {[]transcript{unlogged}, []process{hub, terminal}, "k 8 busy,"},
		"long ago":                       {[]transcript{long, logged}, []process{hub, terminal}, ""},
		"it runs since long ago":         {[]transcript{long, logged}, []process{hub, its}, "k 9 busy,"},
		"the next run has another one":   {[]transcript{killed}, []process{hub, later}, ""},
		"its run goes on":                {[]transcript{killed}, []process{hub, its}, "k 9 busy,"},
		"without logs too":               {[]transcript{unlogged, logged}, []process{hub, its}, "k 9 busy,"},
		"an app's, killed in a terminal": {[]transcript{apps}, []process{since(7, "/", day, server)}, "k 7 idle,"},
		"a new one of an app":            {[]transcript{new, mine}, []process{hub, since(9, "/", day, server), terminal}, "mine 8 idle,new 0 busy,"},
		"next to an unused terminal too": {[]transcript{new}, []process{hub, since(9, "/", day, server), terminal}, "new 0 busy,"},
		"the app isn't open":             {[]transcript{new}, []process{hub, terminal}, "new 8 busy,"},
	} {
		got := ""
		for _, s := range match("codex", c.all, c.running, false, now, "/home/me") {
			got += fmt.Sprintf("%s %d %s,", s.SessionID, s.PID, s.Status)
		}
		if got != c.want {
			t.Errorf("%s: %s", name, got)
		}
	}
}

func TestASessionIsClosedWithItsProcess(t *testing.T) {
	folder, now := t.TempDir(), time.Now()
	t.Chdir(folder)
	folder, _ = os.Getwd()
	write(t, folder, "log", "")
	x := transcript{id: "a", cwd: folder, owner: owner{pid: -1}}
	x.touch(now)
	source := &logSource{reader: reader{tool: "cline", commands: []string{"cline"}, tellsProcess: true, files: func() []string { return []string{filepath.Join(folder, "log")} },
		read:     func(string) ([]transcript, bool) { return []transcript{x}, true },
		complete: func(all []transcript) []transcript { return []transcript{x} }}}
	procs, me := newProcesses(), int32(os.Getpid())
	procs.byPID[me] = process{pid: me, name: "cline", started: now.Add(-time.Hour)}
	if found := source.scan(procs, now); len(found) != 0 {
		t.Fatalf("%+v", found)
	}
	x.isOpen = &yes // another one has it now
	if found := source.scan(procs, now); len(found) != 1 || found[0].PID != me {
		t.Fatalf("%+v", found)
	}
}

func TestLaunchersAndDaemons(t *testing.T) {
	procs := newProcesses()
	for _, x := range []process{{pid: 1}, {pid: 2, parent: 1}, {pid: 10, parent: 2}, {pid: 11, parent: 10}, {pid: 12, parent: 11}, {pid: 20, parent: 2}, {pid: 21, parent: 20}, {pid: 30, parent: 1},
		{pid: 3, parent: 1, name: "systemd"}, {pid: 40, parent: 3}, {pid: 50, parent: 2, started: time.Unix(5, 0)}, {pid: 51, parent: 50, started: time.Unix(4, 0)}} {
		procs.byPID[x.pid] = x
	}
	got := ""
	for _, x := range procs.grouped(map[int32]bool{10: false, 11: false, 12: true, 20: true, 21: true, 30: true, 40: true, 51: true}, func(int32) string { return "/x" }) {
		got += fmt.Sprintln(x.pid, x.kind == server, x.kind == daemon, x.programs)
	}
	if got != "10 false false [11]\n12 false true []\n20 true false [21]\n30 false true []\n40 false true []\n51 false true []\n" {
		t.Fatal(got)
	}
}

func TestNames(t *testing.T) {
	for want, arguments := range map[string][]string{
		"gemini":          {"node", "/usr/bin/gemini"},
		"tool":            {"node", "--flag", "/x/node_modules/@acme/tool/dist/index.js"},
		"kimi-code":       {"kimi-code"},
		"pi-coding-agent": {"node", `C:\npm\node_modules\@earendil-works\pi-coding-agent\dist\bundle\cli.js`},
		"omp":             {"bun", `C:\bun\node_modules\@oh-my-pi\pi-coding-agent\dist\cli.js`},
		"qwen":            {`C:\node.exe`, `C:\npm\node_modules\qwen\cli.js`},
		"grok":            {"node", "/x/grok/dist/cli-entry.mjs"},
		"codex":           {"node-22", "/usr/lib/node_modules/@openai/codex/bin/codex.js"},
	} {
		if got := scriptName("node", arguments); got != want {
			t.Errorf("%v is %q", arguments, got)
		}
	}
	if got := evalCommand(`source /x/shell-snapshots/a.sh && eval 'echo '"'"'hi'"'"' there' < /dev/null`); got != "echo 'hi' there" {
		t.Error(got)
	}
}

func TestInstalledFollowsMovedFolders(t *testing.T) {
	root := t.TempDir()
	for _, name := range []string{"HOME", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "XDG_DATA_HOME"} {
		t.Setenv(name, filepath.Join(root, "home"))
	}
	for variable, file := range map[string]string{
		"CLAUDE_CONFIG_DIR": "projects/x", "CODEX_HOME": "sessions/x", "COPILOT_HOME": "session-state/x", "GROK_HOME": "sessions/x",
		"KIMI_CODE_HOME": "x", "CLINE_DIR": "data/x", "PI_CODING_AGENT_DIR": "x", "VIBE_HOME": "logs/x",
	} {
		t.Setenv(variable, filepath.Join(root, variable))
		write(t, filepath.Join(root, variable), file, "")
	}
	want := []string{"Claude Code", "Codex", "Copilot", "Grok Build", "Kimi Code", "Cline", "Pi", "Mistral Vibe"}
	if got := Installed(); !slices.Equal(got, want) {
		t.Error(got)
	}
}

func TestAShellThatBecomesAnotherProgram(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("programs there don't take another's place")
	}
	shell := exec.Command("bash", "-c", "read; exec sleep 30")
	input, err := shell.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := shell.Start(); err != nil {
		t.Skip(err)
	}
	defer func() { shell.Process.Kill(); shell.Wait() }()
	pid, procs := int32(shell.Process.Pid), newProcesses()
	name := func() string { procs.refresh(); return procs.byPID[pid].name }
	wait := func(want string) {
		for end := time.Now().Add(5 * time.Second); name() != want; time.Sleep(20 * time.Millisecond) {
			if time.Now().After(end) {
				t.Fatalf("it's called %q, not %q", name(), want)
			}
		}
	}
	wait("bash")
	input.Write([]byte("\n"))
	wait("sleep")
}

func TestAProgramThatIsUpdatedWhileItRuns(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("only Linux says so in the path")
	}
	installed, err := exec.LookPath("sleep")
	if err != nil {
		t.Skip(err)
	}
	program, err := os.ReadFile(installed)
	if err != nil {
		t.Skip(err)
	}
	file := filepath.Join(t.TempDir(), "sleep")
	install := func() {
		if err := os.WriteFile(file+".new", program, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.Rename(file+".new", file); err != nil {
			t.Fatal(err)
		}
	}
	install()
	run := exec.Command(file, "30")
	if err := run.Start(); err != nil {
		t.Skip(err)
	}
	defer func() { run.Process.Kill(); run.Wait() }()
	pid, procs := int32(run.Process.Pid), newProcesses()
	procs.refresh()
	before := procs.byPID[pid]
	if before.exe != file {
		t.Fatal(before.exe)
	}
	install()
	procs.refresh()
	if now := procs.byPID[pid]; now.exe != before.exe || now.name != before.name {
		t.Error(now.exe, now.name)
	}
	if late := look(pid); late.exe != before.exe {
		t.Error(late.exe)
	}
}

func TestLiveScan(t *testing.T) {
	procs := newProcesses()
	procs.refresh()
	if len(procs.byPID) == 0 || !procs.alive(int32(os.Getpid()), time.Now()) {
		t.Fatal("this process isn't running")
	}
	var sources []source
	for _, r := range readers() {
		sources = append(sources, &logSource{reader: r})
	}
	scan(append(sources, newClaude(filepath.Join(home(), ".claude"))), procs, time.Now())
}
