package sessions

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// The same made-up sessions as in Sidelong's Tests/SidelongTests/ToolReaderTests.swift.

// only is a reader's one session, with what it keeps apart.
func only(t *testing.T, r reader) transcript {
	t.Helper()
	x := one(t, r)
	if r.complete != nil {
		x = r.complete([]transcript{x})[0]
	}
	return x
}

func TestKiloCode(t *testing.T) {
	read := func(message, part string) transcript {
		root := t.TempDir()
		database(t, filepath.Join(root, "kilo.db"), `
			CREATE TABLE session (id TEXT, parent_id TEXT, title TEXT, directory TEXT, time_updated INTEGER);
			CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT);
			CREATE TABLE part (id TEXT, message_id TEXT, time_created INTEGER, data TEXT);
			INSERT INTO session VALUES ('s1', NULL, 'Paint it', '/home/me/paper-lantern', 2), ('empty', NULL, 'New session - 1', '/home/me/paper-lantern', 3);
			INSERT INTO message VALUES ('m1', 's1', 1767348000000, '{"role":"user"}'), ('m2', 's1', 1767348001000, '`+message+`');
			INSERT INTO part VALUES ('p1', 'm1', 1, '{"type":"text","text":"Paint the lantern"}'), ('p2', 'm2', 3, '`+part+`');`)
		return only(t, kilo(root))
	}
	x := read(`{"role":"assistant"}`, `{"type":"tool","tool":"bash","callID":"c","state":{"status":"running","input":{"command":"make"}}}`)
	expect(t, x, "/home/me/paper-lantern", "Paint it", "Bash: make", &no)
	if x.lastPrompt != "Paint the lantern" {
		t.Fatal(x.lastPrompt)
	}
	asks(t, read(`{"role":"assistant"}`, `{"type":"tool","tool":"question","callID":"q","state":{"status":"running","input":{"questions":[{"question":"Which color?"}]}}}`), answer, "Which color?")
	x = read(`{"role":"assistant","finish":"stop","time":{"completed":1767348002000}}`, `{"type":"text","text":"It is red."}`)
	if !x.isOver() || x.lastReply != "It is red." || x.failure != "" {
		t.Fatalf("%+v", x)
	}
	if x = read(`{"role":"assistant","error":{"name":"APIError","data":{"message":"Out of credits"}}}`, `{}`); x.failure != "Out of credits" {
		t.Fatalf("%+v", x)
	}
	if x = read(`{"role":"assistant","error":{"name":"MessageAbortedError"}}`, `{}`); !x.isOver() || x.failure != "" {
		t.Fatalf("%+v", x)
	}
}

func TestCline(t *testing.T) {
	prompt := `{"role":"user","ts":1767348005000,"content":[{"type":"text","text":"<user_input mode=\"act\">Now the legend</user_input>"}]}`
	call := `,{"role":"assistant","ts":1767348006000,"content":[{"type":"tool_use","id":"c","name":"run_commands","input":{"commands":["make","ls"]}}]}`
	result := `,{"role":"user","ts":1767348007000,"content":[{"type":"tool_result","tool_use_id":"c"}]}`
	lock := "3"
	read := func(status, messages string) transcript {
		root := t.TempDir()
		os.MkdirAll(filepath.Join(root, "data", "db"), 0o755)
		database(t, filepath.Join(root, "data", "db", "sessions.db"), `
			CREATE TABLE sessions (session_id TEXT, pid INTEGER, started_at TEXT, ended_at TEXT, status TEXT, cwd TEXT, workspace_root TEXT,
				parent_session_id TEXT, is_subagent INTEGER, prompt TEXT, metadata_json TEXT, updated_at TEXT, status_lock INTEGER);
			INSERT INTO sessions VALUES ('s1', 4711, '2026-01-02T10:00:00.000Z', NULL, '`+status+`', '/home/me/atlas-web', '', NULL, 0,
				'<user_input mode="act">Fix the map</user_input>', '{"title":"Maps"}', '2026-01-02T10:00:09.000Z', `+lock+`),
				('s3', 1e300, '2026-01-02T10:00:00.000Z', NULL, 'running', '/x', '/x', NULL, 0, 'x', '{}', '2026-01-02T10:00:10.000Z', 0),
				('s2', 4711, '2026-01-02T10:00:00.000Z', '2026-01-02T10:00:00.000Z', 'failed', '/x', '/x', NULL, 0, 'x', '{}', '2026-01-02T10:00:10.000Z', 1);`)
		write(t, root, "data/sessions/s1/s1.messages.json", `{"messages":[`+messages+`]}`)
		write(t, root, "data/sessions/s1/agent_1.messages.json", `{"messages":[{"role":"user","content":"Look for maps"},{"role":"assistant","content":"A helper's"}]}`)
		write(t, root, "data/sessions/s2/s2.messages.json", `{"messages":[{"role":"user","content":"That's over"}]}`)
		r, all := cline(root), []transcript{}
		for _, file := range r.files() {
			found, _ := r.read(file)
			all = append(all, found...)
		}
		if all = r.complete(all); len(all) != 1 {
			t.Fatalf("%+v", all)
		}
		return all[0]
	}
	x := read("running", "")
	if x.lastPrompt != "Fix the map" || x.owner.pid != 4711 || x.owner.since.IsZero() || !x.goesOn() || !x.isSurelyOpen() {
		t.Fatalf("%+v", x)
	}
	lock = "0" // no other process can have it yet
	for _, messages := range []string{"", prompt} {
		if x = read("running", messages); x.isOpen != nil {
			t.Fatalf("%+v", x)
		}
	}
	lock = "3"
	x = read("pending", prompt+call)
	expect(t, x, "/home/me/atlas-web", "Maps", "Bash: make; ls", &no)
	asks(t, x, approval, "Bash: make; ls")
	if x.lastPrompt != "Now the legend" {
		t.Fatal(x.lastPrompt)
	}
	asks(t, read("pending", prompt+strings.Replace(call, `"content":[`, `"content":[{"type":"tool_use","id":"d","name":"read_files","input":{"path":"/x"}},`, 1)), approval, "")
	expect(t, read("running", prompt+call+result), "/home/me/atlas-web", "Maps", "", &no)
	asks(t, read("running", prompt+call+result+`,{"role":"assistant","content":[{"type":"tool_use","id":"q","name":"ask_question","input":{"question":"Which map?"}}]}`), answer, "Which map?")
	expect(t, read("idle", prompt+call+result+`,{"role":"assistant","content":[{"type":"text","text":"Done."}]}`), "/home/me/atlas-web", "Maps", "", &yes)
	if x = read("idle", prompt+call+result); !x.isOver() || x.lastEvent != "interrupted" {
		t.Fatalf("%+v", x)
	}
	if x = read("idle", prompt+`,{"role":"assistant","metadata":{"displayRole":"error"},"content":[{"type":"text","text":"Out of credits"}]}`); x.failure != "Out of credits" {
		t.Fatalf("%+v", x)
	}
}

func TestPi(t *testing.T) {
	read := func(more ...string) transcript {
		root := t.TempDir()
		write(t, root, "--home-me-atlas-web--/2026_s1.jsonl", append([]string{`{"type":"title","title":"Maps","pad":"  "}`,
			`{"type":"session","version":3,"id":"s1","timestamp":"2026-01-02T10:00:00Z","cwd":"/home/me/atlas-web"}`,
			`{"type":"message","timestamp":"2026-01-02T10:00:01Z","message":{"role":"user","content":[{"type":"text","text":"Fix the map"}]}}`}, more...)...)
		return only(t, piFamily("oh-my-pi", root, "omp"))
	}
	says := func(stop, content, more string) string {
		return fmt.Sprintf(`{"type":"message","timestamp":"2026-01-02T10:00:02Z","message":{"role":"assistant","content":[%s],"stopReason":"%s"%s}}`, content, stop, more)
	}
	custom := func(kind string) string {
		return `{"type":"custom","customType":"` + kind + `","data":{"toolCallId":"c","toolName":"bash"},"timestamp":"2026-01-02T10:00:03Z"}`
	}
	result := `{"type":"message","timestamp":"2026-01-02T10:00:04Z","message":{"role":"toolResult","toolCallId":"c"}}`
	call := says("toolUse", `{"type":"toolCall","id":"c","name":"bash","arguments":{"command":"make"}}`, "")
	expect(t, read(call), "/home/me/atlas-web", "Maps", "Bash: make", &no)
	asks(t, read(call, custom("tool_approval_requested")), approval, "Bash: make")
	x := read(call, custom("tool_approval_requested"), custom("tool_approval_resolved"), result)
	asks(t, x, "", "")
	inside := strings.Replace(custom("tool_approval_requested"), `"toolCallId":"c"`, `"toolCallId":"d","parentToolCallId":"c"`, 1)
	asks(t, read(call, inside), approval, "bash")
	asks(t, read(call, inside, result), "", "")
	expect(t, x, "/home/me/atlas-web", "Maps", "", &no)
	asks(t, read(says("toolUse", `{"type":"toolCall","id":"q","name":"ask","arguments":{"questions":[{"question":"Which map?"}]}}`, "")), answer, "Which map?")
	for form, want := range map[string]string{`<form><h2>Maps</h2><p>Which\nmap?</p><select name='map'><option>The river</select></form>`: "Which map?", `<form><input name='map'></form>`: ""} {
		asks(t, read(says("toolUse", `{"type":"toolCall","id":"q","name":"ask","arguments":{"html":"`+form+`"}}`, "")), answer, want)
	}
	expect(t, read(says("stop", `{"type":"text","text":"Done."}`, "")), "/home/me/atlas-web", "Maps", "", &yes)
	if x = read(says("error", "", `,"errorMessage":"Out of credits"`)); x.failure != "Out of credits" {
		t.Fatalf("%+v", x)
	}
}

func TestDevin(t *testing.T) {
	root := t.TempDir()
	database(t, filepath.Join(root, "sessions.db"), `
		CREATE TABLE sessions (id TEXT, working_directory TEXT, title TEXT, last_activity_at INTEGER, main_chain_id INTEGER, hidden INTEGER);
		CREATE TABLE message_nodes (session_id TEXT, node_id INTEGER, parent_node_id INTEGER, chat_message TEXT, created_at INTEGER);
		INSERT INTO sessions VALUES ('s1', '/home/me/atlas-web', 'Maps', 1767348009, 4, 0), ('s2', '/x', 'x', 1767348009, 1, 1);
		INSERT INTO message_nodes VALUES
			('s1', 1, NULL, '{"role":"user","content":"Fix the map","metadata":{"is_user_input":true}}', 1767348000),
			('s1', 2, 1, '{"role":"assistant","content":"An earlier answer"}', 1767348001),
			('s1', 3, 1, '{"role":"assistant","content":"","tool_calls":[{"id":"c","name":"exec","arguments":{"command":"make"}}]}', 1767348002),
			('s1', 4, 3, '{"role":"tool","tool_call_id":"c","content":"ok"}', 1767348003),
			('s1', 5, NULL, '{"role":"assistant","content":"A helper''s"}', 1767348004);`)
	x := only(t, devin(root))
	expect(t, x, "/home/me/atlas-web", "Maps", "", &no)
	if x.lastPrompt != "Fix the map" || x.lastReply != "" || x.lastActivity.Unix() != 1767348009 {
		t.Fatalf("%+v", x)
	}
}

func TestMistralVibe(t *testing.T) {
	entry := func(body string) string {
		return `{"type":"projection_delta","payload":{"delta":[{"op":"append_entry","entry":{"updatedAt":1767348005000,` + body + `}}]}}`
	}
	effect := func(status, name, input string) string {
		return entry(fmt.Sprintf(`"id":"e","type":"effect","state":{"status":"%s"},"detail":{"toolName":"%s","input":%s}`, status, name, input))
	}
	var second []string
	read := func(status string, journal ...string) transcript {
		root := t.TempDir()
		write(t, root, "logs/session/unified/s1/journal/0000000000000002.jsonl", second...)
		write(t, root, "logs/session/unified/s1/listing-summary.json",
			`{"entry":{"session":{"id":"s1","title":"Maps","status":`+status+`,"updatedAt":1767348009000},"metadata":{"cwd":"/home/me/atlas-web","parent_session_id":null}}}`)
		write(t, root, "logs/session/unified/s1/journal/0000000000000001.jsonl", journal...)
		write(t, root, "logs/session/active/s1.lock.json", `{"process_id":4711,"acquired_at":"2026-01-02T10:00:00Z"}`)
		return only(t, vibe(root))
	}
	running := `{"type":"running"}`
	prompt := entry(`"id":"u","type":"message","role":"user","content":[{"type":"text","text":"Fix the map"}]`)
	request := `{"type":"callback_registered","payload":{"callback_id":"a","kind":"approval","routing":{"createdAt":1767348006000,"detail":{"effect":{"toolName":"file_system.bash","input":{"command":"make"}}}}}}`
	x := read(running, prompt, effect("running", "file_system.bash", `{"command":"make"}`), request)
	expect(t, x, "/home/me/atlas-web", "Maps", "Bash: make", &no)
	asks(t, x, approval, "Bash: make")
	if x.owner.pid != 4711 || x.lastPrompt != "Fix the map" {
		t.Fatalf("%+v", x)
	}
	x = read(running, prompt, effect("running", "file_system.bash", "{}"), request, `{"type":"callback_resolved","payload":{"callback_id":"a"}}`, effect("completed", "file_system.bash", "{}"))
	asks(t, x, "", "")
	expect(t, x, "/home/me/atlas-web", "Maps", "", &no)
	asks(t, read(running, prompt, effect("running", "ui.ask_user_question", `{"questions":[{"question":"Which map?"}]}`)), answer, "Which map?")
	if x = read(`{"type":"failed","message":"Out of credits\nMore"}`, prompt); x.failure != "Out of credits" {
		t.Fatalf("%+v", x)
	}
	turn := func(status string) string {
		return `{"type":"projection_delta","payload":{"delta":[{"op":"set_envelope","state":{"latestTurn":{"id":"t","status":"` + status + `"}}}]}}`
	}
	idle := `{"type":"idle"}`
	if x = read(idle, turn("interrupted"), prompt, turn("in_progress")); !x.goesOn() { // the entry comes a second later
		t.Fatalf("%+v", x)
	}
	if x = read(`{"type":"failed","message":"Out of credits"}`, turn("failed"), prompt, turn("in_progress")); !x.goesOn() {
		t.Fatalf("%+v", x)
	}
	if x = read(idle, prompt, turn("in_progress"), turn("completed")); x.lastEvent != "turnEnd" {
		t.Fatalf("%+v", x)
	}
	if x = read(idle, prompt, turn("in_progress"), turn("interrupted"), effect("cancelled", "file_system.bash", "{}")); !x.isOver() || x.lastEvent != "interrupted" {
		t.Fatalf("%+v", x)
	}
	// A turn can be longer than what is read of it.
	step := entry(`"id":"f","type":"effect","state":{"status":"completed","output":"` + strings.Repeat("a", 200_000) + `"}`)
	if x = read(running, prompt, effect("running", "file_system.bash", "{}"), step, step, step, step); x.lastPrompt != "Fix the map" || len(x.pending) != 0 || !x.goesOn() {
		t.Fatalf("%+v", x)
	}
	next := strings.NewReplacer("Fix the map", "And the river", "1767348005000", "1767348007000").Replace(prompt)
	if x = read(running, prompt, step, step, next, step, step); x.lastPrompt != "And the river" || x.turnStarted.UnixMilli() != 1767348007000 {
		t.Fatalf("%+v", x)
	}
	// It can go on in a second file.
	asking, answered := effect("running", "ui.ask_user_question", `{"questions":[{"question":"Which map?"}]}`), effect("completed", "ui.ask_user_question", "{}")
	for _, rest := range [][]string{nil, {answered}, {answered, step, step, step}} {
		second = rest
		if x = read(running, prompt, asking); x.lastPrompt != "Fix the map" || (len(x.asked) > 0) != (rest == nil) {
			t.Fatalf("%+v", x)
		}
	}
}

func TestGrokAsksAndFails(t *testing.T) {
	read := func(event string, updates ...string) transcript {
		root := t.TempDir()
		for i, u := range updates {
			updates[i] = `{"timestamp":1767348000,"params":{"update":{` + u + `}}}`
		}
		write(t, root, "sessions/x/s1/summary.json", `{"info":{"id":"s1","cwd":"/home/me/atlas-web"}}`)
		write(t, root, "sessions/x/s1/updates.jsonl", updates...)
		write(t, root, "sessions/x/s1/events.jsonl", `{"ts":"2026-01-02T10:00:01Z","type":"permission_requested"}`, `{"ts":"2026-01-02T10:00:03Z","type":"`+event+`"}`)
		write(t, root, "active_sessions.json", `[{"session_id":"s1","pid":4711,"opened_at":"2026-01-02T09:00:00.123456789Z"}]`)
		return only(t, grok(root))
	}
	call := `"sessionUpdate":"tool_call","toolCallId":"c","title":"run_terminal_command","rawInput":{"command":"make"}`
	x := read("permission_requested", call)
	asks(t, x, approval, "Bash: make")
	if x.owner.pid != 4711 || x.owner.since.IsZero() || x.isOpen != nil {
		t.Fatalf("%+v", x)
	}
	// It was closed, is one of `grok -p`, or an older version doesn't tell.
	root := t.TempDir()
	for _, list := range []string{"", "[]", `[{"session_id":"new","pid":4711}]`} {
		write(t, root, "active_sessions.json", list)
		if all := grok(root).complete([]transcript{{id: "s1"}}); all[0].owner.pid != 0 || all[0].isClosed() {
			t.Fatalf("%+v", all[0])
		}
	}
	// Which one it is, its log tells.
	line := func(session string, pid, second int, message string) string {
		return fmt.Sprintf(`{"ts":"2026-01-02T10:00:0%dZ","src":"shell","pid":%d,"sid":"%s","msg":"%s"}`, second, pid, session, message)
	}
	r, log := grok(root), slices.Repeat([]string{line("s3", 4, 1, "x")}, 200) // more than is read of it once more
	log = append(log, line("s1", 5, 1, "x"), line("s2", 6, 2, "x"), `{"ts":"2026-01-02T10:00:03Z","pid":7,"msg":"startup complete"}`)
	known := func() transcript {
		write(t, root, "logs/unified.jsonl", log...)
		return r.complete([]transcript{{id: "s1"}})[0]
	}
	if x := known(); x.runner.pid != 5 || x.runner.since.Second() != 1 || x.isOpen != nil {
		t.Fatalf("%+v", x)
	}
	log = append(log, line("s1", 8, 4, "x"))
	if x := known(); x.runner.pid != 8 || x.isOpen != nil { // another one went on with it
		t.Fatalf("%+v", x)
	}
	log = append(log, line("s1", 8, 5, "session_end.timings"))
	if x := known(); !x.isClosed() {
		t.Fatalf("%+v", x)
	}
	log = []string{line("s1", 9, 6, "x")}
	if x := known(); x.runner.pid != 9 || x.isOpen != nil { // a new file
		t.Fatalf("%+v", x)
	}
	write(t, root, "agent-host/sessions/s1/meta.json", "{}")
	if x := known(); x.runner.pid != 0 { // version 2 runs it in the background
		t.Fatalf("%+v", x)
	}
	if got := grok(root).terminals(); !slices.Equal(got, []int32{4711}) {
		t.Fatal(got)
	}
	asks(t, read("permission_resolved", call), "", "")
	asks(t, read("permission_requested", strings.Replace(strings.Replace(call, `"c"`, `"s"`, 1), "make", "sleep 9", 1), call), approval, "Bash: make") // it's written down when it asks
	asks(t, read("permission_requested", `"sessionUpdate":"user_message_chunk","content":{"text":"Go"}`), approval, "")
	asks(t, read("turn_started", `"sessionUpdate":"tool_call","toolCallId":"q","title":"Ask","_meta":{"x.ai/tool":{"name":"ask_user_question"}},"rawInput":{"questions":[{"question":"Which map?"}]}`), answer, "Which map?")
	if x = read("permission_requested", `"sessionUpdate":"turn_completed","stop_reason":"error","agent_result":"Out of credits"`); x.failure != "Out of credits" || len(x.asked) != 0 {
		t.Fatalf("%+v", x)
	}
	if x = read("turn_started", `"sessionUpdate":"turn_completed","stop_reason":"cancelled"`); !x.isOver() || x.lastEvent != "interrupted" {
		t.Fatalf("%+v", x)
	}
}

// The forms that Oh My Pi's agents ask with.
func TestFormQuestion(t *testing.T) {
	radio := `<label><input type="radio" name="a"> The river</label>`
	for form, want := range map[string]string{
		`<fieldset><legend>Which <b>map</b> &amp; color?</legend>` + radio + `</fieldset><p>And how?</p><input name="b">`:        "Which map & color?",
		`<p>Both maps are done.</p><label>What should the third be called? <input type="text" name="n"></label>`:                 "What should the third be called?",
		`<p>Both maps are done.</p><fieldset><legend><p>Which one?</p></legend>` + radio + `</fieldset>`:                         "Which one?",
		`<fieldset><legend>Findings</legend><p>Both maps are slow.</p></fieldset><p>Which map first?</p>` + radio:                "Which map first?",
		`<fieldset><legend>Storage</legend><p>Which store should I use?</p>` + radio + `</fieldset>`:                             "Which store should I use?",
		`<p>Which one?</p><fieldset>` + radio + `</fieldset>`:                                                                    "Which one?",
		`<p>Which one?</p><p><img src="a.png"></p><p>&nbsp;</p>` + radio:                                                         "Which one?",
		`<p>Which one?</p><ul><li>The river is slow</li></ul><pre>a < b</pre>` + radio:                                           "Which one?",
		`<h2>Maps</h2><ol><li>Which one?<br>` + radio + `</li></ol>`:                                                             "Which one?",
		`<fieldset><legend>Which map?</legend><p>What I found:</p><ul><li>The river is slow</li></ul>` + radio + `</fieldset>`:   "Which map?",
		`<fieldset><legend>Which map?</legend><p>In map.swift:</p><pre>a < b</pre>` + radio + `</fieldset>`:                      "Which map?",
		`<fieldset><legend>Maps</legend><p>Now:</p><img src="a.png"><p>Which one?</p><ul><li>` + radio + `</li></ul></fieldset>`: "Which one?",
		`<p>Two questions.</p><ol><li><p>Which map?</p><ul><li>` + radio + `</li></ul></li></ol>`:                                "Which map?",
		`<p>Both maps are done.</p><label>Which first?</label>` + radio:                                                          "Which first?",
		`<p>Both maps are done.</p><label for="a">Which first?</label><br>` + radio:                                              "Which first?",
		`<p>Which one?</p><label for="r">The river</label><input type="radio" name="a" id="r">`:                                  "Which one?",
		`<fieldset><legend>Maps</legend><p>Which one?</p><table><tr><td>` + radio + `</td></tr></table></fieldset>`:              "Which one?",
		`<p>Both maps are done.</p><label for="g">Which first?</label><div id="g">` + radio + `</div>`:                           "Which first?",
		`<fieldset><legend>Maps</legend><p>Which one?</p><label><svg></svg><input type="radio" name="a"></label></fieldset>`:     "Which one?",
		`<p>What I changed:</p><ul><li>The river</li></ul><label><input type="checkbox" name="push"> Push it?</label>`:           "Push it?",
		`<p>Both maps are done.</p><label><input type="checkbox" name="push"> Push it?</label>`:                                  "Both maps are done.",
		`<label><input type="checkbox" name="push"> Push it?</label>`:                                                            "Push it?",
		`Which map? ` + radio: "Which map?",
		`<input type="hidden" name="v" value="1"><p>Which map?</p>` + radio:                                   "Which map?",
		`<label for="n">A name</label><p>Up to 20 letters</p><input id="n" name="n">`:                         "A name",
		`<label>Notes <textarea name="n">None so far</textarea></label>`:                                      "Notes",
		`<!-- <p>No > yes</p> --><style>p { color: red }</style><p title="a > b">Is a < b?</p>` + radio:       "Is a < b?",
		`<p>Use O&#x27;Reilly &mdash; or &#8220;x&#8221;?</p><select name="a"></select>`:                      "Use O'Reilly — or “x”?",
		`<p>Which findings should I fix?</p><booldeck><card name="a"><p>A slow map</p></card></booldeck>`:     "Which findings should I fix?",
		`<booldeck><card name="a"><p>A slow map</p></card><card name="b"><p>A blue one</p></card></booldeck>`: "A slow map",
		`<p>Both maps are done.</p>`: "Both maps are done.",
		`<input name="map">`:         "", "": "", "<p": "", "<!--": "", "</label></select></p>": "",
	} {
		if got := formQuestion("<form>" + form); got != want {
			t.Errorf("%s: %s", form, got)
		}
	}
}
