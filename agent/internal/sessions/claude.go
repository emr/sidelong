package sessions

import (
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	ps "github.com/shirou/gopsutil/v4/process"
)

// claude reads Claude Code's sessions: ~/.claude/sessions/<pid>.json (terminal, IDE and desktop app alike) plus the end of each one's
// transcript, and then what's new in it. As in Sidelong's Core/Agents/Sources/ClaudeCodeSource.swift.
type claude struct {
	root     string
	paths    map[string]string    // of the transcripts, by session id
	known    map[string]knownTail // what was read of them
	lastGood map[int32]Session    // last readable state (files can be mid-write)
}

type knownTail struct {
	stamp stamp
	file  growingFile
	tail  claudeTail
}

func newClaude(root string) *claude {
	return &claude{root: root, paths: map[string]string{}, known: map[string]knownTail{}, lastGood: map[int32]Session{}}
}

func (c *claude) scan(procs *processes, now time.Time) (out []Session) {
	files, _ := filepath.Glob(filepath.Join(c.root, "sessions", "*.json"))
	good := map[int32]Session{}
	for _, file := range files {
		n, err := strconv.ParseInt(strings.TrimSuffix(filepath.Base(file), ".json"), 10, 32)
		if err != nil {
			continue
		}
		pid := int32(n)
		o := readObject(file)
		if o == nil {
			if last, ok := c.lastGood[pid]; ok && procs.alive(pid, time.Time{}) {
				good[pid] = last
				out = append(out, last)
			}
			continue
		}
		if !procs.alive(pid, o.time("startedAt")) {
			continue // left behind by a session that crashed
		}
		good[pid] = c.session(pid, o, procs.claudeCommands(pid), now)
		out = append(out, good[pid])
	}
	c.lastGood = good
	isGone := func(session string) bool {
		return !slices.ContainsFunc(out, func(s Session) bool { return s.SessionID == session })
	}
	maps.DeleteFunc(c.paths, func(session, _ string) bool { return isGone(session) })
	maps.DeleteFunc(c.known, func(session string, _ knownTail) bool { return isGone(session) })
	return out
}

func (c *claude) session(pid int32, o object, commands []Command, now time.Time) Session {
	s := Session{ID: "claude-code:" + strconv.Itoa(int(pid)), Tool: "claude-code", PID: pid, SessionID: o.str("sessionId"),
		Folder: first(o.str("cwd"), "?"), Name: o.str("name"), Kind: o.str("kind"), Entrypoint: o.str("entrypoint"),
		WaitingFor: o.str("waitingFor"), Needs: o.str("needs"), Commands: commands}
	if o.str("nameSource") == "derived" { // one that it made up from the folder's says nothing
		s.Name = ""
	}
	for _, key := range []string{"startedAt", "updatedAt", "statusUpdatedAt"} {
		if at := o.time(key); !at.IsZero() {
			s.Since = millis(at)
		}
	}
	t := c.tail(s.SessionID, s.Folder, commands)
	for i := range s.Commands {
		s.Commands[i].Description = t.description(s.Commands[i].Command)
	}
	s.Status = t.status(o.str("status"), o.str("tempo"), now)
	s.Title, s.PendingTool, s.Background, s.LastEvent = first(t.named, t.title), t.pendingTool(), t.background, t.lastEvent
	if s.Status == "waiting" {
		s.PendingTool = t.asks()
	}
	s.LastPrompt, s.LastReply, s.LastActivity = t.lastPrompt, t.lastReply, millis(t.lastActivity)
	return s
}

func (c *claude) transcript(session, cwd string) string {
	if session == "" || strings.ContainsAny(session, `/\`) {
		return ""
	}
	if p := c.paths[session]; p != "" && exists(p) {
		return p
	}
	// Transcripts are kept under the working directory with every other character turned into "-".
	escaped := strings.Map(func(r rune) rune {
		if r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' {
			return r
		}
		return '-'
	}, cwd)
	path := filepath.Join(c.root, "projects", escaped, session+".jsonl")
	if !exists(path) {
		hits, _ := filepath.Glob(filepath.Join(c.root, "projects", "*", session+".jsonl"))
		if len(hits) == 0 {
			return ""
		}
		path = hits[0]
	}
	c.paths[session] = path
	return path
}

// tail is what the transcript says, as before while it can't be read.
func (c *claude) tail(session, cwd string, running []Command) claudeTail {
	path := c.transcript(session, cwd)
	info, err := os.Stat(path)
	if path == "" || err != nil {
		return claudeTail{}
	}
	now, known := stamp{info.ModTime(), info.Size()}, c.known[session]
	if known.stamp == now {
		return known.tail
	}
	if added, ok := known.file.more(path); ok {
		known.tail.read(added)
	} else if tail, file, ok := claudeEnd(path); ok {
		tail.keep(known.tail)
		known.tail, known.file = tail, file
	} else {
		return known.tail
	}
	known.stamp = now
	known.tail.forgetCommands(running)
	c.known[session] = known
	return known.tail
}

// claudeEnd reads the end of a transcript, as far back as it takes to find a message, up to about 8 MB: one with a picture is long.
func claudeEnd(path string) (t claudeTail, file growingFile, ok bool) {
	for window := int64(128 << 10); ; window *= 4 {
		_, data, from, ok := endsFrom(path, 0, window)
		if !ok {
			return t, file, false
		}
		if t = parseClaude(data); t.lastEvent != "" || from == 0 || window >= 8<<20 {
			file.note(data, from)
			return t, file, true
		}
	}
}

// claudeTail is what the end of a transcript says: the last event, the tool calls still running, and the latest title, prompt and
// reply. `named` is what the user called it.
type claudeTail struct {
	title, named, lastPrompt, background string
	lastEvent, lastReply                 string
	lastActivity                         time.Time
	pending                              []pendingTool // tool calls that haven't returned
	commands                             []Command     // what the agent said its shell commands do, the latest last
}

func parseClaude(data []byte) (t claudeTail) {
	t.read(data)
	return t
}

func (t claudeTail) pendingTool() string {
	if n := len(t.pending); n > 0 {
		return t.pending[n-1].summary
	}
	return ""
}

// asks is what it wants to do, if it waits for the user. It asks about one after the other. Subagents run without asking, for as
// long as the others wait.
func (t claudeTail) asks() string {
	for _, p := range t.pending {
		if !strings.HasPrefix(p.summary, "Subagent") {
			return p.summary
		}
	}
	if len(t.pending) > 0 {
		return t.pending[0].summary
	}
	return ""
}

func (t claudeTail) description(command string) string {
	i := slices.IndexFunc(t.commands, func(c Command) bool { return c.Command == command })
	if i < 0 {
		return ""
	}
	return t.commands[i].Description
}

// forgetCommands drops old ones that no longer run. The latest can be read before the command starts.
func (t *claudeTail) forgetCommands(running []Command) {
	old := len(t.commands) - 50
	if old <= 0 {
		return
	}
	var kept []Command
	for i, c := range t.commands {
		if i >= old || slices.ContainsFunc(running, func(r Command) bool { return r.Command == c.Command }) {
			kept = append(kept, c)
		}
	}
	t.commands = kept
}

// keep: the title and last prompt are written now and then, and long commands may have been started before the end of another file
// begins.
func (t *claudeTail) keep(before claudeTail) {
	t.title, t.named, t.lastPrompt = first(t.title, before.title), first(t.named, before.named), first(t.lastPrompt, before.lastPrompt)
	var kept []Command
	for _, c := range before.commands {
		if t.description(c.Command) == "" {
			kept = append(kept, c)
		}
	}
	t.commands = append(kept, t.commands...)
}

// status: `word` is what it says it's doing, `tempo` comes from its own turn classifier (background agents), which knows better. A word
// that isn't known here must not pass for the end of the work: then the transcript tells.
func (t claudeTail) status(word, tempo string, now time.Time) string {
	quiet := now.Sub(t.lastActivity)
	switch word {
	case "waiting", "busy", "shell", "idle":
	default:
		word = "idle"
		switch t.lastEvent {
		case "prompt", "thinking", "tool", "toolResult":
			if quiet < 10*time.Minute {
				word = "busy"
			}
		case "text":
			if quiet < time.Minute {
				word = "busy"
			}
		}
	}
	if word == "idle" && tempo == "blocked" {
		return "waiting"
	}
	return word
}

// read goes on with these lines.
func (t *claudeTail) read(data []byte) {
	lines(data, t.add, `"user"`, `"assistant"`, `"system"`, `-title"`, `"last-prompt"`)
}

func (t *claudeTail) add(o object) {
	switch o.str("type") {
	case "ai-title":
		t.title = first(o.str("aiTitle"), t.title)
	case "custom-title":
		t.named = o.str("customTitle")
	case "last-prompt":
		t.lastPrompt = first(clean(o.str("lastPrompt"), 200), t.lastPrompt)
	case "system":
		switch o.str("subtype") {
		case "turn_duration":
			// It doesn't say how the turn ended.
			if e := t.lastEvent; e != "failed" && e != "limited" && e != "interrupted" {
				t.lastEvent = "turnEnd"
			}
			t.pending = nil
		case "compact_boundary":
			t.lastEvent, t.pending = "turnEnd", nil
		}
	case "user":
		t.addUser(o)
	case "assistant":
		t.addAssistant(o)
	}
}

func (t *claudeTail) addUser(o object) {
	if o.boolean("isSidechain") {
		return
	}
	if at := o.time("timestamp"); !at.IsZero() {
		t.lastActivity = at
	}
	content := o.obj("message")["content"]
	all := []string{}
	if text, ok := content.(string); ok {
		all = append(all, text)
	}
	for _, b := range objects(content) {
		if b.str("type") == "tool_result" {
			t.pending, t.lastEvent = drop(t.pending, b.str("tool_use_id")), "toolResult"
		}
		all = append(all, b.str("text"))
	}
	// Real prompts only: no meta lines, compaction summaries, command echoes or task notifications.
	all = slices.DeleteFunc(all, func(text string) bool { return text == "" || strings.HasPrefix(text, "<") })
	switch {
	case len(all) == 0:
	case strings.HasPrefix(all[0], "[Request interrupted"):
		t.lastEvent, t.pending = "interrupted", nil
	case !o.boolean("isMeta") && !o.boolean("isCompactSummary"):
		t.lastPrompt, t.lastEvent, t.pending = clean(strings.Join(all, "\n"), 200), "prompt", nil
	}
}

func (t *claudeTail) addAssistant(o object) {
	if o.boolean("isSidechain") {
		return
	}
	if at := o.time("timestamp"); !at.IsZero() {
		t.lastActivity = at
	}
	for _, b := range o.obj("message").objs("content") {
		switch b.str("type") {
		case "thinking", "redacted_thinking":
			t.lastEvent = "thinking"
		case "text":
			if words := lastWords(b.str("text")); words != "" {
				t.lastReply, t.lastEvent = words, "text"
			}
		case "tool_use":
			input := b.obj("input")
			summary := toolSummary(first(b.str("name"), "tool"), input)
			if id := b.str("id"); id != "" {
				t.pending = append(t.pending, pendingTool{id: id, summary: summary})
			}
			if input.boolean("run_in_background") {
				t.background = summary
			}
			if command, words := clean(input.str("command"), 160), input.str("description"); command != "" && words != "" {
				t.commands = append(slices.DeleteFunc(t.commands, func(c Command) bool { return c.Command == command }),
					Command{Command: command, Description: clean(words, 200)})
			}
			t.lastEvent = "tool"
		}
	}
	if o.boolean("isApiErrorMessage") {
		t.lastEvent = "failed"
		// The service can also ask for a break that has nothing to do with the plan.
		if o.str("error") == "rate_limit" && !strings.HasPrefix(t.lastReply, "API Error") {
			t.lastEvent = "limited"
		}
	}
}

var shells = []string{"bash", "zsh", "sh"}

// claudeCommands: Claude Code runs each Bash call as a direct child `bash -c "source <shell snapshot> … eval '<command>' …"`.
func (p *processes) claudeCommands(pid int32) (found []Command) {
	for _, x := range p.byPID {
		if x.parent != pid || !slices.Contains(shells, x.name) {
			continue
		}
		arguments, _ := (&ps.Process{Pid: x.pid}).CmdlineSlice()
		if len(arguments) == 0 || !strings.Contains(arguments[len(arguments)-1], "shell-snapshots") {
			continue
		}
		command := first(clean(evalCommand(arguments[len(arguments)-1]), 160), "shell command")
		found = append(found, Command{PID: x.pid, Command: command, Started: millis(x.started)})
	}
	slices.SortFunc(found, func(a, b Command) int {
		if a.Started != b.Started {
			return int(b.Started - a.Started)
		}
		return int(b.PID - a.PID)
	})
	return found
}

var evalPattern = regexp.MustCompile(`(?s)eval '((?:[^']|'"'"'|'\\'')*)'`)

// evalCommand is the text inside `eval '…'`, with single quotes unescaped.
func evalCommand(script string) string {
	m := evalPattern.FindStringSubmatch(script)
	if m == nil {
		return ""
	}
	return strings.NewReplacer(`'"'"'`, "'", `'\''`, "'").Replace(m[1])
}
