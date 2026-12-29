package sessions

import (
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// Which of a tool's files are read, and when again. As in Sidelong's Tests/SidelongTests/TranscriptSourceTests.swift.

// wordFiles is a tool whose files have one word: "over" and "asks" are sessions, "helper" is none, and "half" is still being written.
func wordFiles(root string, reads *[]string) *logSource {
	return &logSource{reader: reader{tool: "codex", files: func() []string { return walk(root, hasExt(".log")) },
		read: func(file string) ([]transcript, bool) {
			id := strings.TrimSuffix(filepath.Base(file), ".log")
			*reads = append(*reads, id)
			t := transcript{id: id}
			t.prompt("Go", time.Time{})
			switch data, _ := os.ReadFile(file); string(data) {
			case "over":
				t.endTurn(time.Time{})
			case "asks":
				t.ask("a", answer, "Which map?", time.Time{})
			case "helper":
				return nil, true
			default:
				return nil, false
			}
			return []transcript{t}, true
		}}}
}

func TestAWaitingSessionStaysWhateverOthersDo(t *testing.T) {
	root, now, reads := t.TempDir(), time.Now(), []string{}
	file := func(id, word string, ago float64) {
		at := now.Add(-time.Duration(ago * float64(time.Second)))
		os.Chtimes(write(t, root, id+".log", word), at, at)
	}
	ids := func(s *logSource, processes int, after float64) map[string]bool {
		found := map[string]bool{}
		for _, x := range s.transcripts(processes, now.Add(time.Duration(after*float64(time.Second)))) {
			found[x.id] = true
		}
		return found
	}
	source := wordFiles(root, &reads)
	file("waits", "asks", 1000)
	for i := range 19 {
		file("old"+strconv.Itoa(i), "over", 900-float64(i))
	}
	if got := ids(source, 0, 0); len(got) != 20 {
		t.Fatal(got)
	}
	for i := range 30 {
		file("helper"+strconv.Itoa(i), "helper", 100-float64(i))
	}
	for i := range 5 {
		file("new"+strconv.Itoa(i), "over", 200-float64(i))
	}
	if got := ids(source, 0, 10); len(got) != 20 {
		t.Fatal("the folder isn't listed that often", got)
	}
	later := ids(source, 0, 30)
	if len(later) != 21 || !later["waits"] || !later["new4"] || !later["old18"] || later["old0"] {
		t.Fatal(later)
	}
	file("waits", "over", 999)
	if !ids(source, 0, 60)["waits"] {
		t.Fatal("it was still at work")
	}
	if got := ids(source, 0, 61); got["waits"] || len(got) != 20 {
		t.Fatal("once it's over, it's like the others", got)
	}
	if got := ids(wordFiles(root, &reads), 5, 0); len(got) != 25 {
		t.Fatal("each running process can have one", len(got))
	}
	if got := ids(source, 0, 8*86400); len(got) != 0 {
		t.Fatal("all are too old", got)
	}
}

func TestAFileIsReadAgainWhenItChanges(t *testing.T) {
	root, now, reads := t.TempDir(), time.Now(), []string{}
	source := wordFiles(root, &reads)
	file := func(id, word string, ago time.Duration) { os.Chtimes(write(t, root, id+".log", word), now.Add(-ago), now.Add(-ago)) }
	look := func(after time.Duration) string {
		reads = nil
		source.transcripts(0, now.Add(after))
		return strings.Join(reads, " ")
	}
	file("a", "over", 10*time.Second)
	file("b", "helper", 5*time.Second)
	for _, c := range []struct {
		after time.Duration
		want  string
	}{{0, "b a"}, {5 * time.Second, ""}, {30 * time.Second, ""}} {
		if got := look(c.after); got != c.want {
			t.Fatalf("%v: %q", c.after, got)
		}
	}
	file("a", "half", 3*time.Second)
	if got := look(35 * time.Second); got != "a" {
		t.Fatal(got)
	}
	if got := source.transcripts(0, now.Add(36*time.Second)); len(got) != 1 || !got[0].isOver() {
		t.Fatal("what was read before stays", got)
	}
	file("b", "asks", 2*time.Second)
	if got := look(38 * time.Second); got != "b a" && got != "a b" {
		t.Fatal("a helper's file can become a session's", got)
	}
}

// The service sends the title of a session after the log's last line, and another program writes it down.
func TestATitleThatComesLater(t *testing.T) {
	root, now := t.TempDir(), time.Now()
	kimiDir, grokDir := "sessions/wd/s1/", "sessions/%2Ftmp%2Fgarden/s2/"
	write(t, root, kimiDir+"agents/main/wire.jsonl", `{"type":"turn.prompt","time":`+strconv.FormatInt(now.UnixMilli(), 10)+`,"turnId":1,"input":[{"type":"text","text":"Go"}]}`)
	write(t, root, grokDir+"updates.jsonl", `{"timestamp":`+strconv.FormatInt(now.Unix(), 10)+`,"params":{"update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"Go"}}}}`)
	for _, c := range []struct {
		r     reader
		file  string
		state func(string) string
	}{
		{kimi(root), kimiDir + "state.json", func(s string) string { return `{"workDir":"/tmp/garden","title":"` + s + `"}` }},
		{grok(root), grokDir + "summary.json", func(s string) string { return `{"info":{"id":"s2","cwd":"/tmp/garden"},"generated_title":"` + s + `"}` }},
	} {
		source, step := &logSource{reader: c.r}, 0
		title := func() string {
			step++
			found := source.transcripts(0, now.Add(time.Duration(step)*time.Second))
			if len(found) != 1 || found[0].cwd != "/tmp/garden" {
				t.Fatalf("%+v", found)
			}
			return found[0].title
		}
		for _, w := range []struct{ text, want string }{{c.state("Go"), "Go"}, {c.state("Water the plants"), "Water the plants"},
			{c.state("Weed")[:len(c.state("Weed"))-9], "Water the plants"}, {c.state("Weed"), "Weed"}} {
			write(t, root, c.file, w.text)
			if got := title(); got != w.want {
				t.Errorf("%s: %s, not %s", c.r.tool, got, w.want)
			}
		}
	}
}
