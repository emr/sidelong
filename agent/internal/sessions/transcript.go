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
	turnOver              *bool // nil when the files don't tell
	pending               []pendingTool
}

type pendingTool struct{ id, summary string }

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
	t.lastEvent, t.turnOver, t.turnStarted, t.pending = "prompt", &no, at, nil
	t.touch(at)
}

func (t *transcript) reply(text string, at time.Time) {
	t.touch(at)
	if p := lastParagraph(text); p != "" {
		t.lastReply, t.lastEvent = plain(p, 300), "text"
	}
}

func (t *transcript) toolStarted(id, name string, input object, at time.Time) {
	t.pending = append(t.pending, pendingTool{id, callSummary(first(name, "tool"), input)})
	t.lastEvent, t.turnOver = "tool", &no
	t.touch(at)
}

func (t *transcript) toolFinished(id string, at time.Time) {
	t.pending = drop(t.pending, id)
	t.lastEvent = "toolResult"
	t.touch(at)
}

func (t *transcript) endTurn(at time.Time) {
	t.lastEvent, t.turnOver, t.pending = "turnEnd", &yes, nil
	t.touch(at)
}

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
	running := procs.tools(s.commands)
	if len(running) == 0 {
		return nil // costs nothing for tools that aren't in use
	}
	return open(s.tool, s.transcripts(now), running, now, home())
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

// open matches transcripts (newest first) with the running processes: each process has one session in its folder, the
// latest one it has worked on. Editors and desktop apps run the tool outside any project, for many sessions at once; then
// the ones used in the last half hour count.
func open(tool string, all []transcript, running []process, now time.Time, home string) (out []Session) {
	byFolder := map[string][]process{}
	var folders []string
	anywhere := false
	for _, p := range running {
		if byFolder[p.cwd] == nil {
			folders = append(folders, p.cwd)
		}
		byFolder[p.cwd] = append(byFolder[p.cwd], p)
		anywhere = anywhere || p.cwd == "/" || samePath(p.cwd, home) || strings.HasSuffix(strings.ToLower(p.cwd), `\system32`)
	}
	sort.Strings(folders)
	used := map[string]bool{}
	for _, cwd := range folders {
		procs := byFolder[cwd]
		since := procs[0].started
		for _, p := range procs {
			if p.started.Before(since) {
				since = p.started
			}
		}
		n := 0
		for _, t := range all {
			if n == len(procs) || t.cwd == "" || used[t.id] || !samePath(t.cwd, cwd) || t.lastActivity.Before(since.Add(-5*time.Second)) {
				continue
			}
			n++
			used[t.id] = true
			pid := int32(0)
			if len(procs) == 1 { // with several in one folder there's no telling which process is whose
				pid = procs[0].pid
			}
			out = append(out, t.session(tool, pid, now))
		}
	}
	if anywhere {
		for _, t := range all {
			if t.cwd != "" && !used[t.id] && now.Sub(t.lastActivity) < 30*time.Minute {
				out = append(out, t.session(tool, 0, now))
			}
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
		busy = false
	default:
		// Still going, unless it was stopped without a note: an agent rarely says nothing for ten minutes.
		busy = busy || quiet < 10*time.Minute
	}
	s := Session{ID: tool + ":" + t.id, Tool: tool, PID: pid, SessionID: t.id, Folder: t.cwd, Title: t.title, Status: "idle",
		Since: millis(t.lastActivity), LastEvent: t.lastEvent, LastPrompt: t.lastPrompt, LastReply: t.lastReply,
		LastActivity: millis(t.lastActivity)}
	if busy {
		s.Status = "busy"
		if !t.turnStarted.IsZero() {
			s.Since = millis(t.turnStarted)
		}
		if n := len(t.pending); n > 0 {
			s.PendingTool = t.pending[n-1].summary
		}
	}
	return s
}
