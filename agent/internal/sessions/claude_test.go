package sessions

import (
	"os"
	"strings"
	"testing"
	"time"
)

// What Claude Code's files say about its sessions, with made-up ones. As in Sidelong's Tests/SidelongTests/ClaudeCodeSourceTests.swift.

func claudeLine(role, blocks, more string) string {
	return `{"type":"` + role + `","timestamp":"2026-01-02T10:00:00.250Z"` + more + `,"message":{"role":"` + role + `","content":[` + blocks + `]}}`
}
func claudeText(words string) string { return `{"type":"text","text":"` + words + `"}` }
func claudeUse(id, name, input string) string {
	return `{"type":"tool_use","id":"` + id + `","name":"` + name + `","input":` + input + `}`
}
func claudeResult(id string) string { return `{"type":"tool_result","tool_use_id":"` + id + `","content":"ok"}` }
func claudeTailOf(lines ...string) claudeTail { return parseClaude([]byte(strings.Join(lines, "\n"))) }

func claudeSetup(t *testing.T) (root string, procs *processes, scan func() []Session) {
	root = t.TempDir()
	procs = newProcesses()
	procs.byPID[7] = process{pid: 7, started: time.UnixMilli(0)}
	c := newClaude(root)
	return root, procs, func() []Session { return c.scan(procs, time.Now()) }
}

func TestClaudeCodesLastPrompt(t *testing.T) {
	end := `{"type":"last-prompt","leafUuid":"x","sessionId":"s"}`
	if got := claudeTailOf(`{"type":"user","message":{"content":"Water the plants\nand the lawn"}}`, end).lastPrompt; got != "Water the plants and the lawn" {
		t.Error(got)
	}
	picture := `{"type":"image","source":{}},` + claudeText("Like this one") + "," + claudeText("<ide_opened_file>x</ide_opened_file>")
	x := claudeTailOf(claudeLine("assistant", claudeUse("a", "Bash", `{"command":"make"}`), ""), claudeLine("user", picture, ""), end)
	if x.lastPrompt != "Like this one" || x.lastEvent != "prompt" || x.asks() != "" {
		t.Errorf("%+v", x)
	}
	for _, other := range []string{claudeLine("user", claudeText("A reminder"), `,"isMeta":true`), claudeLine("user", claudeText("In short"), `,"isCompactSummary":true`),
		claudeLine("user", claudeText("<task-notification>"), ""), claudeLine("user", claudeText("[Request interrupted by user]"), ""),
		claudeLine("user", claudeText("A helper's"), `,"isSidechain":true`), claudeLine("user", claudeResult("a"), "")} {
		if got := claudeTailOf(claudeLine("user", claudeText("Weed"), ""), other).lastPrompt; got != "Weed" {
			t.Error(other, got)
		}
	}
	if got := claudeTailOf(claudeLine("assistant", claudeText(`## Outcome\n\n**Done.** See `+"`garden.go`"), "")).lastReply; got != "Done. See garden.go" {
		t.Error(got)
	}
}

func TestClaudeCodesOwnNameComesFirst(t *testing.T) {
	root, _, scan := claudeSetup(t)
	write(t, root, "sessions/7.json", `{"pid":7,"sessionId":"s","cwd":"/tmp/garden","status":"busy","name":"garden-3f","nameSource":"derived"}`)
	if got := scan(); len(got) != 1 || got[0].Name != "" {
		t.Fatalf("made up from the folder's: %+v", got)
	}
	title, named := `{"type":"ai-title","aiTitle":"Water the plants"}`, `{"type":"custom-title","customTitle":"Summer"}`
	for _, c := range []struct {
		want  string
		lines []string
	}{{"Water the plants", []string{title}}, {"Summer", []string{title, named, title}}, {"Water the plants", []string{title, named, title, `{"type":"custom-title","customTitle":""}`}}} {
		write(t, root, "projects/-tmp-garden/s.jsonl", strings.Join(c.lines, "\n")+"\n")
		if got := scan()[0].Title; got != c.want {
			t.Errorf("%s, not %s", got, c.want)
		}
	}
}

// It's read from its end once, and then only what's new.
func TestAClaudeCodeTranscriptThatGrows(t *testing.T) {
	root, procs, scan := claudeSetup(t)
	write(t, root, "sessions/7.json", `{"pid":7,"sessionId":"s","cwd":"/tmp/garden","status":"busy"}`)
	transcript := func(lines []string, end string) { write(t, root, "projects/-tmp-garden/s.jsonl", strings.Join(lines, "\n")+end) }
	pending := func() string { return scan()[0].PendingTool }
	lines := []string{claudeLine("user", claudeText("Weed"), ""), claudeLine("assistant", claudeUse("a", "Task", `{"description":"Look around"}`), "")}
	transcript(lines, "\n")
	if got := pending(); got != "Subagent: Look around" {
		t.Fatal(got)
	}
	more := claudeLine("assistant", claudeUse("b", "Bash", `{"command":"make","description":"Dig"}`), "")
	transcript(append(lines, more[:60]), "") // still being written
	if got := pending(); got != "Subagent: Look around" {
		t.Fatal(got)
	}
	lines = append(lines, more)
	transcript(lines, "\n")
	if got := pending(); got != "Bash: Dig" {
		t.Fatal(got)
	}
	// More of the helper's work than is ever read from the end.
	helper := claudeLine("assistant", claudeText(strings.Repeat("x", 100_000)), `,"isSidechain":true`)
	for range 110 {
		lines = append(lines, helper)
	}
	transcript(lines, "\n")
	if got := pending(); got != "Bash: Dig" {
		t.Fatal(got)
	}
	if got := newClaude(root).scan(procs, time.Now())[0].PendingTool; got != "" {
		t.Fatal("it's too far back", got)
	}
	// Another file in its place.
	transcript([]string{claudeLine("user", claudeText("Rest"), "")}, "\n")
	if got := scan()[0]; got.LastPrompt != "Rest" || got.PendingTool != "" {
		t.Fatalf("%+v", got)
	}
	os.Remove(root + "/sessions/7.json")
	if got := scan(); len(got) != 0 {
		t.Fatal(got)
	}
}

func TestClaudeCodesCommandsAreForgotten(t *testing.T) {
	ran := func(n string) string {
		return claudeLine("assistant", claudeUse(n, "Bash", `{"command":"make `+n+`","description":"Step `+n+`"}`), "")
	}
	x := claudeTailOf(ran("first"))
	for i := range 60 {
		x.read([]byte(ran(strings.Repeat("i", i+1))))
	}
	x.forgetCommands([]Command{{Command: "make first"}})
	if x.description("make first") != "Step first" || x.description("make i") != "" || x.description("make "+strings.Repeat("i", 60)) == "" {
		t.Fatalf("%+v", x.commands)
	}
}

// A word that a later version may bring isn't the end of the work.
func TestAClaudeCodeStatusThatIsntKnown(t *testing.T) {
	at := time.Date(2026, 1, 2, 10, 0, 0, 0, time.UTC)
	calling := claudeTailOf(claudeLine("assistant", claudeUse("a", "Bash", `{"command":"make"}`), ""))
	replied := claudeTailOf(claudeLine("assistant", claudeText("Done."), ""))
	over := claudeTailOf(claudeLine("assistant", claudeText("Done."), ""), `{"type":"system","subtype":"turn_duration"}`)
	for _, word := range []string{"waiting", "busy", "shell", "idle"} {
		if got := calling.status(word, "", at); got != word {
			t.Error(word, got)
		}
	}
	if calling.status("idle", "blocked", at) != "waiting" {
		t.Error("blocked")
	}
	for _, word := range []string{"compacting", ""} {
		for _, c := range []struct {
			tail  claudeTail
			after time.Duration
			want  string
		}{{calling, 5 * time.Second, "busy"}, {calling, 700 * time.Second, "idle"}, {replied, 5 * time.Second, "busy"},
			{replied, 70 * time.Second, "idle"}, {over, 5 * time.Second, "idle"}, {claudeTail{}, 5 * time.Second, "idle"}} {
			if got := c.tail.status(word, "", at.Add(c.after)); got != c.want {
				t.Errorf("%q after %v: %s", word, c.after, got)
			}
		}
	}
}
