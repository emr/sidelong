package sessions

import (
	"bytes"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	ps "github.com/shirou/gopsutil/v4/process"
)

// claude reads Claude Code's sessions: ~/.claude/sessions/<pid>.json (terminal, IDE and desktop app alike) plus the tail
// of each one's transcript. As in Sidelong's Core/Agents/Sources/ClaudeCodeSource.swift.
type claude struct {
	root     string
	tails    map[string]cachedTail // by transcript path
	paths    map[string]string     // transcript path by session id
	lastGood map[int32]Session     // last readable state (files can be mid-write)
}

type claudeTail struct {
	title, lastPrompt, pendingTool, background string
	asks                                       string // what it wants to do, if it waits for the user
	lastEvent, lastReply                       string
	lastActivity                               time.Time
	descriptions                               map[string]string // of Bash commands, to label running processes
}

type cachedTail struct {
	stamp stamp
	tail  claudeTail
}

func newClaude(root string) *claude {
	return &claude{root: root, tails: map[string]cachedTail{}, paths: map[string]string{}, lastGood: map[int32]Session{}}
}

func (c *claude) scan(procs *processes, _ time.Time) (out []Session) {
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
		good[pid] = c.session(pid, o, procs.claudeCommands(pid))
		out = append(out, good[pid])
	}
	c.lastGood = good
	return out
}

func (c *claude) session(pid int32, o object, commands []Command) Session {
	s := Session{ID: "claude-code:" + strconv.Itoa(int(pid)), Tool: "claude-code", PID: pid, SessionID: o.str("sessionId"),
		Folder: first(o.str("cwd"), "?"), Name: o.str("name"), Kind: o.str("kind"), Entrypoint: o.str("entrypoint"),
		Status: "idle", WaitingFor: o.str("waitingFor"), Needs: o.str("needs"), Commands: commands}
	switch status := o.str("status"); status {
	case "waiting", "busy", "shell":
		s.Status = status
	}
	// Claude Code's own turn classifier (background agents) knows better.
	if s.Status == "idle" && o.str("tempo") == "blocked" {
		s.Status = "waiting"
	}
	for _, key := range []string{"startedAt", "updatedAt", "statusUpdatedAt"} {
		if at := o.time(key); !at.IsZero() {
			s.Since = millis(at)
		}
	}
	t := c.tail(s.SessionID, s.Folder)
	for i := range s.Commands {
		s.Commands[i].Description = t.descriptions[s.Commands[i].Command]
	}
	s.Title, s.PendingTool, s.Background, s.LastEvent = t.title, t.pendingTool, t.background, t.lastEvent
	if s.Status == "waiting" {
		s.PendingTool = t.asks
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

func (c *claude) tail(session, cwd string) claudeTail {
	path := c.transcript(session, cwd)
	info, err := os.Stat(path)
	if path == "" || err != nil {
		return claudeTail{}
	}
	now := stamp{info.ModTime(), info.Size()}
	before := c.tails[path]
	if before.stamp == now {
		return before.tail
	}
	var t claudeTail
	for window := int64(128 << 10); ; window *= 4 {
		_, data, ok := ends(path, 0, window)
		if !ok {
			return before.tail
		}
		t = parseClaude(data)
		if t.lastEvent != "" || window >= info.Size() || window >= 8<<20 { // a message with a picture is long
			break
		}
	}
	// The title and last prompt are written now and then; keep the last ones seen if they fell out of the tail. Long
	// commands may have been started before it too.
	t.title, t.lastPrompt = first(t.title, before.tail.title), first(t.lastPrompt, before.tail.lastPrompt)
	for command, text := range before.tail.descriptions {
		if t.descriptions[command] == "" {
			t.descriptions[command] = text
		}
	}
	c.tails[path] = cachedTail{now, t}
	return t
}

func parseClaude(data []byte) claudeTail {
	t := claudeTail{descriptions: map[string]string{}}
	var pending []pendingTool
	for len(data) > 0 {
		var line []byte
		line, data, _ = bytes.Cut(data, []byte{'\n'})
		if len(line) == 0 || bytes.Contains(line, []byte(`"data-flow-records"`)) {
			continue
		}
		o := parseObject(line)
		kind := o.str("type")
		switch kind {
		case "ai-title":
			t.title = first(o.str("aiTitle"), t.title)
		case "last-prompt":
			t.lastPrompt = first(clean(o.str("lastPrompt"), 200), t.lastPrompt)
		case "system":
			switch o.str("subtype") {
			case "turn_duration":
				// It doesn't say how the turn ended.
				if e := t.lastEvent; e != "failed" && e != "limited" && e != "interrupted" {
					t.lastEvent = "turnEnd"
				}
				pending = nil
			case "compact_boundary":
				t.lastEvent, pending = "turnEnd", nil
			}
		case "user", "assistant":
			if o.boolean("isSidechain") {
				continue
			}
			if at := o.time("timestamp"); !at.IsZero() {
				t.lastActivity = at
			}
			content := o.obj("message")["content"]
			if text, ok := content.(string); ok && kind == "user" {
				// Real prompts only: no meta lines, compaction summaries, command echoes or task notifications.
				if !o.boolean("isMeta") && !o.boolean("isCompactSummary") && !strings.HasPrefix(text, "<") {
					t.lastEvent, pending = "prompt", nil
				}
				continue
			}
			for _, b := range objects(content) {
				switch kind + "/" + b.str("type") {
				case "user/tool_result":
					pending = drop(pending, b.str("tool_use_id"))
					t.lastEvent = "toolResult"
				case "user/text":
					if text := b.str("text"); strings.HasPrefix(text, "[Request interrupted") {
						t.lastEvent, pending = "interrupted", nil
					} else if !o.boolean("isMeta") && !strings.HasPrefix(text, "<") {
						t.lastEvent = "prompt"
					}
				case "assistant/thinking", "assistant/redacted_thinking":
					t.lastEvent = "thinking"
				case "assistant/text":
					if text := b.str("text"); text != "" {
						t.lastReply, t.lastEvent = clean(first(lastParagraph(text), text), 300), "text"
					}
				case "assistant/tool_use":
					input := b.obj("input")
					summary := toolSummary(first(b.str("name"), "tool"), input)
					if id := b.str("id"); id != "" {
						pending = append(pending, pendingTool{id: id, summary: summary})
					}
					if input.boolean("run_in_background") {
						t.background = summary
					}
					if command, d := input.str("command"), input.str("description"); command != "" && d != "" {
						t.descriptions[clean(command, 160)] = clean(d, 200)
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
	}
	if n := len(pending); n > 0 {
		t.pendingTool, t.asks = pending[n-1].summary, pending[0].summary
		// It asks about one after the other. Subagents run without asking, for as long as the others wait.
		for _, p := range pending {
			if !strings.HasPrefix(p.summary, "Subagent") {
				t.asks = p.summary
				break
			}
		}
	}
	return t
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
