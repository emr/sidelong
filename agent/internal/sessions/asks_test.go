package sessions

import (
	"bufio"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// What waits for the user, and what failed.

func asks(t *testing.T, got transcript, kind, text string) {
	t.Helper()
	if kind == "" && len(got.asked) == 0 {
		return
	}
	if len(got.asked) != 1 || got.asked[0].kind != kind || got.asked[0].text != text {
		t.Fatalf("%+v", got.asked)
	}
}

func TestCodexAsksAndFails(t *testing.T) {
	root := t.TempDir()
	path := "sessions/2026/01/02/rollout-a.jsonl"
	asking := []string{
		`{"timestamp":"2026-01-02T10:00:00Z","type":"session_meta","payload":{"id":"a","cwd":"/home/me/atlas-web","originator":"Codex Desktop"}}`,
		`{"timestamp":"2026-01-02T10:00:01Z","type":"event_msg","payload":{"type":"task_started"}}`,
		`{"timestamp":"2026-01-02T10:00:05Z","type":"response_item","payload":{"type":"function_call","name":"request_user_input","call_id":"q","arguments":"{\"questions\":[{\"question\":\"Which map?\"}]}"}}`,
	}
	write(t, root, path, asking...)
	got := one(t, codex(root))
	asks(t, got, answer, "Which map?")
	if got.app != chatGPT {
		t.Fatal(got.app)
	}
	write(t, root, path, append(asking,
		`{"timestamp":"2026-01-02T10:00:06Z","type":"event_msg","payload":{"type":"task_complete","error":{"message":"{\"error\":{\"message\":\"Out of credits\"}}","codex_error_info":"usage_limit_exceeded"}}}`)...)
	if got = one(t, codex(root)); got.lastEvent != "limited" || got.failure != "Out of credits" || len(got.asked) != 0 {
		t.Fatalf("%+v", got)
	}
	database(t, filepath.Join(root, "state_4.sqlite"), `CREATE TABLE threads (id TEXT, title TEXT); INSERT INTO threads VALUES ('a', 'Old');`)
	database(t, filepath.Join(root, "state_12.sqlite"), `
		CREATE TABLE projects (id TEXT, name TEXT); INSERT INTO projects VALUES ('p', 'Maps');
		CREATE TABLE threads (id TEXT, title TEXT, name TEXT, project_id TEXT); INSERT INTO threads VALUES ('a', 'Fix the map', NULL, 'p');`)
	all := codex(root).complete([]transcript{got, got})
	if len(all) != 1 || all[0].title != "Fix the map" || all[0].group != "Maps" {
		t.Fatalf("%+v", all)
	}
}

// A server like Codex's, for one connection.
func TestCodexServer(t *testing.T) {
	root := t.TempDir()
	database(t, filepath.Join(root, "logs_1.sqlite"), `
		CREATE TABLE logs (id INTEGER PRIMARY KEY, ts INTEGER, ts_nanos INTEGER, thread_id TEXT, process_uuid TEXT);
		INSERT INTO logs VALUES (1, 1, 0, 'a', 'pid:8:x'), (2, 2, 0, 'a', 'pid:7:x'), (3, 1, 0, 'b', 'pid:7:x'), (4, 1, 0, 'c', 'pid:8:x'),
			(5, 1, 0, 'gone', 'pid:7:x'), (6, 1, 0, 'odd', 'x');`)
	write(t, root, "app-server-daemon/daemon.pid", `{"pid":7}`)
	short, err := os.MkdirTemp("", "s") // a socket's path can't be long
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(short)
	listener, err := net.Listen("unix", filepath.Join(short, "x"))
	if err != nil {
		t.Skip(err)
	}
	defer listener.Close()
	os.MkdirAll(filepath.Join(root, "app-server-control"), 0o755)
	if err := os.Symlink(filepath.Join(short, "x"), filepath.Join(root, "app-server-control", "app-server-control.sock")); err != nil {
		t.Skip(err)
	}
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		in := bufio.NewReader(conn)
		if request, err := http.ReadRequest(in); err != nil || request.Header.Get("Origin") != "" {
			return
		}
		fmt.Fprint(conn, "HTTP/1.1 101 Switching Protocols\r\n\r\n")
		for {
			message, err := unmask(in)
			if err != nil {
				return
			}
			status := object{"type": "active", "activeFlags": []string{"waitingOnApproval"}}
			switch message.obj("params").str("threadId") {
			case "b":
				status["activeFlags"] = []string{}
			case "gone":
				status = object{"type": "notLoaded"}
			}
			if message["id"] != nil {
				text, _ := json.Marshal(object{"id": message["id"], "result": object{"thread": object{"status": status}}})
				conn.Write(append(binary.BigEndian.AppendUint16([]byte{0x81, 126}, uint16(len(text))), text...))
			}
		}
	}()
	var all []transcript
	for _, id := range []string{"a", "b", "c", "gone", "odd"} {
		x := transcript{id: id}
		x.prompt("Go", time.Unix(1, 0))
		x.toolStarted("call", "shell", object{"command": "make"}, time.Unix(3, 0))
		all = append(all, x)
	}
	got := ""
	for _, x := range codex(root).complete(all) {
		got += fmt.Sprint(x.id, x.runner.pid, x.runner.since.Unix() == 2, len(x.asked), x.isOver(), " ")
	}
	if got != "a7 true 1 false b7 false 0 false c8 false 0 false gone7 false 0 true odd0 false 0 false " {
		t.Fatal(got)
	}
}

func TestWhereCodexsDatabasesAre(t *testing.T) {
	root := t.TempDir()
	t.Setenv("HOME", filepath.Join(root, "home"))
	t.Setenv("USERPROFILE", filepath.Join(root, "home"))
	t.Setenv("CODEX_SQLITE_HOME", "")
	for settings, want := range map[string]string{
		"": root, `sqlite_home = "db"`: filepath.Join(root, "db"), `sqlite_home='~/db' # here`: filepath.Join(home(), "db"), "[profiles.x]\nsqlite_home = \"db\"": root,
		"model = \"x\"\nsqlite_home = \"" + strings.ReplaceAll(filepath.Join(root, "x"), `\`, `\\`) + "\"\r\n[features]": filepath.Join(root, "x"),
	} {
		write(t, root, "config.toml", settings)
		write(t, want, "logs_2.sqlite", "")
		if got := codexDatabases(root, "logs"); len(got) != 1 || filepath.Dir(got[0]) != want {
			t.Errorf("%s: %s", settings, got)
		}
		os.Remove(filepath.Join(want, "logs_2.sqlite"))
	}
	t.Setenv("CODEX_SQLITE_HOME", filepath.Join(root, "y"))
	for _, file := range []string{"y/logs_1.sqlite", "db/logs_2.sqlite", "mine/logs_3.sqlite", "mine/logs_x.sqlite", "mine/state_4.sqlite"} {
		write(t, root, file, "")
	}
	for settings, want := range map[string][]string{"": {"y/logs_1.sqlite"}, `sqlite_home = "db"`: {"db/logs_2.sqlite"}, `log_dir = "mine"`: {"mine/logs_3.sqlite", "y/logs_1.sqlite"}} {
		write(t, root, "config.toml", settings)
		for i := range want {
			want[i] = filepath.Join(root, want[i])
		}
		if got := codexDatabases(root, "logs"); !slices.Equal(got, want) {
			t.Error(settings, got)
		}
	}
	if got := codexDatabases(root, "state"); len(got) != 0 {
		t.Error("only the logs are there", got)
	}
}

// An app can have another version of Codex than the terminal, with logs of its own.
func TestTwoVersionsOfCodex(t *testing.T) {
	root := t.TempDir()
	t.Setenv("CODEX_SQLITE_HOME", "")
	for file, rows := range map[string]string{"logs_2.sqlite": "(1, 2, 0, 'a', 'pid:41:x'), (2, 2, 0, 'b', 'pid:41:x')", "logs_3.sqlite": "(1, 1, 0, 'a', 'pid:5:x'), (2, 9, 0, 'b', 'pid:5:x')"} {
		database(t, filepath.Join(root, file), "CREATE TABLE logs (id INTEGER PRIMARY KEY, ts INTEGER, ts_nanos INTEGER, thread_id TEXT, process_uuid TEXT); INSERT INTO logs VALUES "+rows)
	}
	all := []transcript{{id: "a"}, {id: "b"}}
	if codexRunners(root, all, nil); all[0].runner.pid != 41 || all[1].runner.pid != 5 {
		t.Fatalf("%+v", all)
	}
}

// Some tools only tell that a call waits, not which.
func TestWhichCallIsHeld(t *testing.T) {
	x := transcript{id: "a"}
	for _, want := range []string{"", "Bash: rm -r maps", ""} {
		held := x
		held.ask(held.held(), approval, "", time.Time{})
		asks(t, held, approval, want)
		x.toolStarted("", "shell", object{"command": []any{"rm", "-r", "maps"}}, time.Time{}) // one that has no id
	}
	if got := callSummary("shell", object{"command": []any{"/bin/bash", "-lc", "npm test"}}); got != "Bash: npm test" {
		t.Fatal(got)
	}
}

func TestWhatCodexHasOpen(t *testing.T) {
	root := t.TempDir()
	isOpen := func() *bool { return codex(root).complete([]transcript{{id: "a"}})[0].isOpen }
	if isOpen() != nil {
		t.Fatal("older versions don't tell")
	}
	write(t, root, "thread-writer-locks/b.lock", "")
	if x := isOpen(); x == nil || *x {
		t.Fatal("it has no lock")
	}
	write(t, root, "thread-writer-locks/a.lock", "")
	if x := isOpen(); x == nil || !*x {
		t.Fatal("it has a lock")
	}
}

func unmask(in *bufio.Reader) (object, error) {
	head, err := in.Peek(4)
	if err != nil {
		return nil, err
	}
	length, skip := int(head[1]&0x7F), 2
	if length == 126 {
		length, skip = int(binary.BigEndian.Uint16(head[2:])), 4
	}
	in.Discard(skip)
	frame := make([]byte, 4+length)
	for n := 0; n < len(frame); {
		more, err := in.Read(frame[n:])
		if err != nil {
			return nil, err
		}
		n += more
	}
	for i := range frame[4:] {
		frame[4+i] ^= frame[i%4]
	}
	return parseObject(frame[4:]), nil
}

func TestCopilotAsks(t *testing.T) {
	root := t.TempDir()
	events := []string{
		`{"type":"user.message","timestamp":"2026-01-02T10:00:00Z","data":{"content":"Add a bird"}}`,
		`{"type":"assistant.turn_start","timestamp":"2026-01-02T10:00:01Z"}`,
		`{"type":"assistant.message","timestamp":"2026-01-02T10:00:02Z","data":{"content":"","toolRequests":[{"toolCallId":"c"}]}}`,
		`{"type":"tool.execution_start","timestamp":"2026-01-02T10:00:02Z","data":{"toolCallId":"c","toolName":"bash","arguments":{"command":"make"}}}`,
		`{"type":"permission.requested","timestamp":"2026-01-02T10:00:03Z","data":{"requestId":"r","permissionRequest":{"toolCallId":"c"}}}`,
	}
	read := func(more ...string) transcript {
		write(t, root, "session-state/s1/events.jsonl", append(events, more...)...)
		return one(t, copilot(root))
	}
	asks(t, read(), approval, "Bash: make")
	done := []string{`{"type":"permission.completed","timestamp":"2026-01-02T10:00:04Z","data":{"requestId":"r"}}`,
		`{"type":"tool.execution_complete","timestamp":"2026-01-02T10:00:05Z","data":{"toolCallId":"c"}}`,
		`{"type":"assistant.turn_end","timestamp":"2026-01-02T10:00:05Z"}`}
	got := read(done...)
	asks(t, got, "", "")
	if !got.goesOn() {
		t.Fatal("a step is the end of a turn")
	}
	got = read(append(done, `{"type":"session.error","timestamp":"2026-01-02T10:00:06Z","data":{"message":"Out of credits"}}`)...)
	if !got.isOver() || got.failure != "Out of credits" || got.lastEvent != "failed" {
		t.Fatalf("%+v", got)
	}
	if got = read(`{"type":"abort"}`, `{"type":"assistant.turn_end"}`); got.lastEvent != "interrupted" {
		t.Fatalf("%+v", got)
	}
	if got = read(`{"type":"session.error","data":{"errorType":"rate_limit","errorCode":"user_weekly_rate_limited","message":"Next week"}}`); got.lastEvent != "limited" {
		t.Fatalf("%+v", got)
	}
	// A helper in the background goes on after the turn.
	helped := append(done, `{"type":"subagent.started","agentId":"h","timestamp":"2026-01-02T10:00:06Z","data":{"executionMode":"background"}}`,
		`{"type":"assistant.message","timestamp":"2026-01-02T10:00:07Z","data":{"content":"I'll tell you when it's done."}}`,
		`{"type":"assistant.turn_end","timestamp":"2026-01-02T10:00:07Z"}`,
		`{"type":"assistant.message","agentId":"h","timestamp":"2026-01-02T10:00:08Z","data":{"toolRequests":[{"toolCallId":"d"}]}}`,
		`{"type":"assistant.turn_end","agentId":"h","timestamp":"2026-01-02T10:00:08Z"}`)
	if got = read(helped...); !got.goesOn() || got.lastActivity.Second() != 8 {
		t.Fatalf("%+v", got)
	}
	stopped := `{"type":"subagent.completed","agentId":"h","timestamp":"2026-01-02T10:00:09Z","data":{"cancelled":true}}`
	if got = read(append(helped, stopped)...); got.lastEvent != "interrupted" {
		t.Fatalf("%+v", got)
	}
	// After a crash, nothing says that it's done.
	if got = read(append(helped, `{"type":"session.resume"}`, `{"type":"assistant.turn_start"}`, `{"type":"assistant.turn_end"}`)...); got.lastEvent != "turnEnd" {
		t.Fatalf("%+v", got)
	}
	helped = append(helped, `{"type":"subagent.completed","agentId":"h","timestamp":"2026-01-02T10:00:09Z"}`)
	if got = read(helped...); got.lastEvent != "turnEnd" || got.lastActivity.Second() != 9 {
		t.Fatalf("%+v", got)
	}
	if got = read(append(helped, `{"type":"assistant.turn_start","timestamp":"2026-01-02T10:00:10Z"}`)...); !got.goesOn() {
		t.Fatal("it tells what the helper did")
	}
	// It works on when the agent writes to it, and says only with its answer that it's done.
	more := append(helped, `{"type":"user.message","agentId":"h","data":{"source":"agent-s1"}}`, `{"type":"assistant.turn_start","agentId":"h"}`)
	if got = read(more...); !got.goesOn() {
		t.Fatal("the helper is at work again")
	}
	if got = read(append(more, `{"type":"assistant.message","agentId":"h","data":{"content":"Found it."}}`, `{"type":"assistant.turn_end","agentId":"h"}`)...); !got.isOver() {
		t.Fatalf("%+v", got)
	}
	// One that the agent waited for can go on in the background, which only its next answer tells.
	inFront := append(slices.Clone(done), `{"type":"subagent.started","agentId":"h","data":{"executionMode":"sync"}}`, `{"type":"assistant.turn_start","agentId":"h"}`,
		`{"type":"assistant.message","data":{"content":"I'll tell you when it's done."}}`)
	if a, b := read(append(inFront, `{"type":"assistant.turn_end"}`)...), read(append(inFront, stopped, `{"type":"assistant.turn_end"}`)...); !a.goesOn() || !b.isOver() {
		t.Fatalf("%+v %+v", a, b)
	}
	if all := copilot(root).complete([]transcript{got}); all[0].owner.pid != 0 || !all[0].isClosed() {
		t.Fatalf("%+v", all[0])
	}
	write(t, root, "session-state/s1/inuse.4711.lock", "4711")
	if all := copilot(root).complete([]transcript{got}); all[0].owner.pid != 4711 || all[0].isOpen != nil {
		t.Fatalf("%+v", all[0].owner)
	}
}

func TestKimiAsks(t *testing.T) {
	root := t.TempDir()
	wire := "sessions/wd/s1/agents/main/wire.jsonl"
	asking := []string{`{"type":"turn.prompt","time":1767348000000,"turnId":1,"input":[{"type":"text","text":"Go"}]}`,
		`{"type":"interaction.request","time":1767348001000,"id":"i","kind":"approval","request":{"toolName":"Bash","action":"Running: make","display":{"kind":"command","command":"make","cwd":"/x","description":"Build it"}}}`}
	write(t, root, wire, asking...)
	asks(t, one(t, kimi(root)), approval, "Bash: make")
	for display, want := range map[string]string{`{"kind":"file_io","operation":"edit","path":"/x/river.svg"}`: "Tool: river.svg", `{"kind":"url_fetch","url":"https://example.com/map"}`: "Tool: https://example.com/map",
		`{"kind":"generic","summary":"Approve Tool","detail":{"query":"rivers"}}`: "Tool: rivers"} {
		write(t, root, wire, `{"type":"interaction.request","time":1767348001000,"id":"i","kind":"approval","request":{"toolName":"Tool","display":`+display+`}}`)
		asks(t, one(t, kimi(root)), approval, want)
	}
	write(t, root, wire, append(asking, `{"type":"interaction.resolved","time":1767348002000,"id":"i"}`)...)
	asks(t, one(t, kimi(root)), "", "")
	for line, want := range map[string]string{`"completed"`: "turnEnd", `"cancelled"`: "interrupted", `"failed","error":{"message":"Overloaded"}`: "failed"} {
		write(t, root, wire, append(asking, `{"type":"turn.ended","time":1767348002000,"turnId":1,"reason":`+line+`}`)...)
		if got := one(t, kimi(root)); got.lastEvent != want || got.failure != map[bool]string{true: "Overloaded"}[want == "failed"] {
			t.Fatalf("%s: %+v", line, got)
		}
	}
}

func TestWhatIsSent(t *testing.T) {
	now := time.Now()
	x := transcript{id: "a", cwd: "/home/me/a"}
	x.prompt("Go", now.Add(-time.Minute))
	x.ask("r", approval, "Bash: make", now.Add(-time.Second))
	if s := x.session("codex", 0, now); s.Status != "busy" {
		t.Fatalf("what a rule approves right away is shown as a question: %+v", s)
	}
	if s := x.session("codex", 0, now.Add(2*time.Second)); s.Status != "waiting" || s.WaitingFor != approval || s.PendingTool != "Bash: make" {
		t.Fatalf("%+v", s)
	}
	x.title = strings.Repeat("map\n", 1000)
	if s := x.session("codex", 0, now); len(s.Title) > 130 || strings.Contains(s.Title, "\n") {
		t.Fatal(s.Title)
	}
	x.fail("Overloaded", now)
	if x.toolStarted("c", "shell", nil, now); x.failure != "" {
		t.Fatal("it went on")
	}
	x.fail("", now)
	if s := x.session("codex", 0, now); s.Status != "busy" {
		t.Fatalf("it may try again: %+v", s)
	}
	if s := x.session("codex", 0, now.Add(20*time.Second)); s.Status != "idle" || s.Failure == "" {
		t.Fatalf("%+v", s)
	}
	// A server runs the sessions of any folder, and the process that a tool names has priority.
	other, told := transcript{id: "b", cwd: "/home/me/b"}, transcript{id: "c", cwd: "/home/me/c", owner: owner{pid: 9}}
	other.touch(now.Add(-time.Hour))
	other.app = chatGPT
	told.touch(now)
	found := match("codex", []transcript{told, x, other}, []process{{pid: 7, cwd: "/", started: now.Add(-2 * time.Hour), kind: server}}, false, now, "/home/me")
	if len(found) != 3 || found[0].PID != 9 || found[1].PID != 0 || found[2].Entrypoint != chatGPT {
		t.Fatalf("%+v", found)
	}
}
