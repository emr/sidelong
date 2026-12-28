package sessions

import (
	"os"
	"sort"
	"strings"
	"time"
)

// transcript is what a session's own files say about it. As in Sidelong's Core/Agents/Sources/TranscriptSource.swift.
type transcript struct {
	id, cwd, title        string
	lastPrompt, lastReply string
	lastEvent             string
	turnStarted           time.Time
	lastActivity          time.Time
	turnOver              *bool  // nil when the files don't tell
	failure               string // why the last turn stopped, if with an error
	pending               []pendingTool
	asked                 []question // what has no answer yet
	owner                 owner      // the process that has it open, for a tool that tells
	app, group            string     // the app that runs it, for one outside a terminal, and what that calls its project
}

type pendingTool struct {
	id, summary string
	started     time.Time
}

type owner struct {
	pid   int32
	since time.Time
}

// question is what the agent waits for the user with.
type question struct {
	id, kind string // approval or answer
	text     string // what is to be approved, or the question
	since    time.Time
}

// What a session waits for, as Claude Code calls it.
const approval, answer = "permission prompt", "input needed"

var yes, no = true, false

func (t *transcript) touch(at time.Time) {
	if !at.IsZero() {
		t.lastActivity = at
	}
}

func (t *transcript) prompt(text string, at time.Time) {
	if text != "" {
		t.lastPrompt = clean(text, 200)
	}
	t.lastEvent, t.turnOver, t.turnStarted, t.pending, t.asked = "prompt", &no, at, nil, nil
	t.failure = ""
	t.touch(at)
}

// ask: it waits for the user. `id` is that of the request or of the tool call it's about.
func (t *transcript) ask(id, kind, text string, at time.Time) {
	for _, p := range t.pending {
		if text == "" && p.id == id {
			text = p.summary
		}
	}
	t.asked = append(without(t.asked, id), question{id, kind, clean(text, 160), at})
	t.turnOver = &no
	t.touch(at)
}

func (t *transcript) answered(id string, at time.Time) {
	t.asked = without(t.asked, id)
	t.touch(at)
}

// askedIn is the question in the arguments of the tool that asks the user.
func askedIn(input object) string {
	for _, q := range input.objs("questions") {
		return q.str("question")
	}
	return first(input.str("question"), input.str("message"))
}

func without(all []question, id string) (left []question) {
	for _, q := range all {
		if q.id != id {
			left = append(left, q)
		}
	}
	return left
}

func (t *transcript) reply(text string, at time.Time) {
	t.touch(at)
	if p := lastParagraph(text); p != "" {
		t.lastReply, t.lastEvent = plain(p, 300), "text"
	}
}

func (t *transcript) toolStarted(id, name string, input object, at time.Time) {
	t.pending = append(t.pending, pendingTool{id, callSummary(first(name, "tool"), input), at})
	t.lastEvent, t.turnOver = "tool", &no
	t.touch(at)
}

func (t *transcript) toolFinished(id string, at time.Time) {
	t.pending, t.asked = drop(t.pending, id), without(t.asked, id)
	t.lastEvent = "toolResult"
	t.touch(at)
}

func (t *transcript) endTurn(at time.Time) {
	t.lastEvent, t.turnOver, t.pending, t.asked, t.failure = "turnEnd", &yes, nil, nil, ""
	t.touch(at)
}

// fail ends a turn that stopped with an error.
func (t *transcript) fail(message string, at time.Time) {
	t.endTurn(at)
	t.failure = first(plain(message, 300), "Stopped with an error")
}

func (t transcript) goesOn() bool { return t.turnOver != nil && !*t.turnOver }
func (t transcript) isOver() bool { return t.turnOver != nil && *t.turnOver }

func drop(all []pendingTool, id string) (left []pendingTool) {
	for _, p := range all {
		if p.id != id {
			left = append(left, p)
		}
	}
	return left
}

// callSummary is toolSummary for tools that name their commands and arguments differently.
func callSummary(name string, input object) string {
	for _, key := range []string{"command", "cmd"} {
		if line := input.str(key); line != "" {
			return toolSummary("Bash", object{"command": line})
		}
		if list, ok := input[key].([]any); ok && len(list) > 0 { // ["bash", "-lc", "npm test"]
			var parts []string
			for _, x := range list {
				s, _ := x.(string)
				parts = append(parts, s)
			}
			line := strings.Join(parts, " ")
			if len(parts) == 3 && strings.HasPrefix(parts[1], "-") {
				line = parts[2]
			}
			return toolSummary("Bash", object{"command": line})
		}
	}
	if list, ok := input["commands"].([]any); ok && len(list) > 0 {
		var all []string
		for _, x := range list {
			if s, _ := x.(string); s != "" {
				all = append(all, s)
			}
		}
		if len(all) > 0 {
			return toolSummary("Bash", object{"command": strings.Join(all, "; ")})
		}
	}
	for _, key := range []string{"file_path", "path", "absolute_path", "filePath", "target_file"} {
		if path := input.str(key); path != "" {
			return name + ": " + base(path)
		}
	}
	return toolSummary(name, input)
}

// reader reads one tool's session files.
type reader struct {
	tool string
	// What its command-line program is called.
	commands []string
	files    func() []string
	// Files next to a session file that hold its newest part.
	companions func(file string) []string
	// The sessions in a file; ok is false when it can't be read right now.
	read func(file string) (found []transcript, ok bool)
	// Optional: the word in its arguments that makes it a server, which runs the sessions of any folder.
	server string
	// It tells which process has a session open (transcript.owner, set by `complete`), whatever that is called.
	tellsProcess bool
	// Optional: adds what the tool keeps apart from the transcripts (newest first). At every look, so it must be quick.
	complete func(all []transcript) []transcript
}

type stamp struct {
	modified time.Time
	size     int64
}

type cached struct {
	stamp stamp
	found []transcript
}

// logSource finds the sessions of a tool that logs its work but not which sessions are open: a session is, when the tool
// runs in the folder of one of its latest transcripts.
type logSource struct {
	reader
	recent []string
	listed time.Time
	cache  map[string]cached
}

func (s *logSource) stamp(file string) (out stamp) {
	files := []string{file}
	if s.companions != nil {
		files = append(files, s.companions(file)...)
	}
	for _, f := range files {
		if info, err := os.Stat(f); err == nil {
			if info.ModTime().After(out.modified) {
				out.modified = info.ModTime()
			}
			out.size += info.Size()
		}
	}
	return out
}

func (s *logSource) scan(procs *processes, now time.Time) []Session {
	running := procs.tools(s.commands, s.server)
	if len(running) == 0 && !s.tellsProcess {
		return nil // costs nothing for tools that aren't in use
	}
	all := s.transcripts(now)
	if s.complete != nil {
		all = s.complete(all)
	}
	for i, t := range all {
		if t.owner.pid != 0 && !procs.alive(t.owner.pid, t.owner.since) {
			all[i].owner = owner{} // it crashed
		}
	}
	return open(s.tool, all, running, now, home())
}

// transcripts returns the latest ones, newest first. The folders are listed every 20 s, the files in use looked at every
// time.
func (s *logSource) transcripts(now time.Time) (all []transcript) {
	if now.Sub(s.listed) > 20*time.Second {
		type file struct {
			path string
			at   time.Time
		}
		var files []file
		for _, f := range s.files() {
			if at := s.stamp(f).modified; now.Sub(at) < 7*24*time.Hour {
				files = append(files, file{f, at})
			}
		}
		sort.Slice(files, func(a, b int) bool { return files[a].at.After(files[b].at) })
		s.recent, s.listed = nil, now
		for _, f := range files[:min(len(files), 20)] {
			s.recent = append(s.recent, f.path)
		}
	}
	fresh := map[string]cached{}
	for _, f := range s.recent {
		stamp := s.stamp(f)
		hit, known := s.cache[f]
		if !known || hit.stamp != stamp {
			if found, ok := s.read(f); ok {
				for i := range found {
					if found[i].lastActivity.IsZero() {
						found[i].lastActivity = stamp.modified
					}
				}
				hit = cached{stamp, found}
			} else if !known {
				continue
			}
		}
		fresh[f] = hit
		all = append(all, hit.found...)
	}
	s.cache = fresh
	sort.SliceStable(all, func(a, b int) bool { return all[a].lastActivity.After(all[b].lastActivity) })
	return all
}

func samePath(a, b string) bool {
	if len(a) > 1 && a[1] == ':' { // Windows: any case, either slash
		return strings.EqualFold(strings.ReplaceAll(a, "/", `\`), strings.ReplaceAll(b, "/", `\`))
	}
	return a == b
}

// anywhere is the folder of a process that runs sessions of any project.
const anywhere = "/"

// open matches transcripts (newest first) with the running processes, where the tool doesn't tell: each process has one
// session in its folder, the latest one it has worked on. Editors and desktop apps run the tool outside any project, for many
// sessions at once; then the ones used in the last half hour count, and for a day those that wait for an answer or that the
// app lists.
func open(tool string, all []transcript, running []process, now time.Time, home string) (out []Session) {
	used := map[string]bool{}
	for _, t := range all {
		if t.owner.pid != 0 && t.cwd != "" && !used[t.id] {
			used[t.id] = true
			out = append(out, t.session(tool, t.owner.pid, now))
		}
	}
	byFolder := map[string][]process{}
	var folders []string
	var server time.Time // when the first of those that run them anywhere was started
	for _, p := range running {
		if p.cwd != anywhere && byFolder[p.cwd] == nil {
			folders = append(folders, p.cwd)
		}
		byFolder[p.cwd] = append(byFolder[p.cwd], p)
		if p.cwd == anywhere || samePath(p.cwd, home) || strings.HasSuffix(strings.ToLower(p.cwd), `\system32`) {
			if server.IsZero() || p.started.Before(server) {
				server = p.started
			}
		}
	}
	sort.Strings(folders)
	for _, cwd := range folders {
		procs := byFolder[cwd]
		since, left := procs[0].started, len(procs)
		for _, p := range procs {
			if p.started.Before(since) {
				since = p.started
			}
		}
		for _, t := range all {
			if t.owner.pid != 0 && samePath(t.cwd, cwd) {
				left--
			}
		}
		for _, ofApp := range []bool{false, true} {
			for _, t := range all {
				if left <= 0 || (t.app != "") != ofApp || t.cwd == "" || used[t.id] || !samePath(t.cwd, cwd) || t.lastActivity.Before(since.Add(-5*time.Second)) {
					continue
				}
				left--
				used[t.id] = true
				t.app = "" // it was continued in a terminal
				pid := int32(0)
				if len(procs) == 1 { // with several in one folder there's no telling which process is whose
					pid = procs[0].pid
				}
				out = append(out, t.session(tool, pid, now))
			}
		}
	}
	if server.IsZero() {
		return out
	}
	for _, t := range all {
		if t.cwd == "" || used[t.id] {
			continue
		}
		used[t.id] = true
		if t.lastActivity.Before(server.Add(-5*time.Second)) && t.goesOn() {
			t.endTurn(time.Time{}) // it stopped with what ran it
		}
		most := 30 * time.Minute
		if t.app != "" || len(t.asked) > 0 {
			most = 24 * time.Hour
		}
		if now.Sub(t.lastActivity) < most {
			out = append(out, t.session(tool, 0, now))
		}
	}
	return out
}

func (t transcript) session(tool string, pid int32, now time.Time) Session {
	quiet := now.Sub(t.lastActivity)
	busy := len(t.pending) > 0
	switch {
	case t.turnOver == nil:
		busy = busy || quiet < time.Minute
	case *t.turnOver:
		// Some tools try again by themselves after an error.
		busy = t.failure != "" && quiet < 15*time.Second
	default:
		// Still going, unless it was stopped without a note: an agent rarely says nothing for ten minutes.
		busy = busy || quiet < 10*time.Minute
	}
	s := Session{ID: tool + ":" + t.id, Tool: tool, PID: pid, SessionID: t.id, Folder: t.cwd, Title: t.title, Entrypoint: t.app, Group: t.group,
		Status: "idle", Since: millis(t.lastActivity), LastEvent: t.lastEvent, LastPrompt: t.lastPrompt, LastReply: t.lastReply,
		LastActivity: millis(t.lastActivity)}
	for _, q := range t.asked {
		// Some tools log a request also when it's approved right away, by a rule.
		if now.Sub(q.since) < 2*time.Second {
			continue
		}
		s.Status, s.WaitingFor, s.PendingTool = "waiting", q.kind, q.text
		if !q.since.IsZero() {
			s.Since = millis(q.since)
		}
		return s
	}
	if busy {
		s.Status = "busy"
		if !t.turnStarted.IsZero() {
			s.Since = millis(t.turnStarted)
		}
		if n := len(t.pending); n > 0 {
			s.PendingTool = t.pending[n-1].summary
		}
	} else {
		s.Failure = t.failure
	}
	return s
}
