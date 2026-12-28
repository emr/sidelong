package sessions

import (
	"os"
	"slices"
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
	asksForGood           bool       // they're still open when the app starts again
	owner                 owner      // the process that has it open, for a tool that tells
	runner                owner      // the process that worked on it last, and when, for a tool that only tells that
	isOpen                *bool      // whether a process has it open; nil when the tool doesn't tell. A killed one can be called open for a while
	isRun                 bool       // it was begun by a single run, such as `codex exec`, not in a terminal's window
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
		// Of a question only the tool's name says nothing.
		if text == "" && p.id == id && (kind == approval || strings.Contains(p.summary, ": ")) {
			text = p.summary
		}
	}
	t.asked = append(without(t.asked, id), question{id, kind, clean(text, 240), at})
	t.turnOver = &no
	t.touch(at)
}

// held is the call that waits for the user when the tool only tells that one does. With several there's no telling: also one that
// asks for more rights can be next in line, or allowed already. Naming another one would have the user approve what they didn't
// read.
func (t *transcript) held() string {
	if len(t.pending) == 1 {
		return t.pending[0].id
	}
	return "several"
}

func (t *transcript) answered(id string, at time.Time) {
	t.asked = without(t.asked, id)
	t.touch(at)
}

// askedIn is the question in the arguments of the tool that asks the user.
func askedIn(input object) string {
	for _, q := range input.objs("questions") {
		return first(q.str("question"), q.str("prompt"))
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
	t.lastEvent, t.turnOver, t.failure = "tool", &no, ""
	t.touch(at)
}

func (t *transcript) toolFinished(id string, at time.Time) {
	t.pending, t.asked = drop(t.pending, id), without(t.asked, id)
	t.lastEvent = "toolResult"
	t.touch(at)
}

// stop ends a turn that the user stopped, or that stopped with what ran it.
func (t *transcript) stop(at time.Time) {
	t.endTurn(at)
	t.lastEvent = "interrupted"
}

func (t *transcript) endTurn(at time.Time) {
	t.lastEvent, t.turnOver, t.pending, t.asked, t.failure = "turnEnd", &yes, nil, nil, ""
	t.touch(at)
}

// fail ends a turn that stopped with an error.
func (t *transcript) fail(message string, at time.Time) {
	t.endTurn(at)
	t.lastEvent = "failed"
	t.failure = first(plain(message, 300), "Stopped with an error")
}

// endTurnUnlessSince: whatever went on before its process started stopped with an earlier one.
func (t *transcript) endTurnUnlessSince(start time.Time) {
	if t.goesOn() && !(t.asksForGood && len(t.asked) > 0) && t.lastActivity.Before(start.Add(-5*time.Second)) {
		t.stop(time.Time{})
	}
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
	for _, key := range []string{"command", "cmd", "CommandLine"} {
		if line := input.str(key); line != "" {
			return toolSummary("Bash", object{"command": line})
		}
		if list, ok := input[key].([]any); ok && len(list) > 0 { // ["bash", "-lc", "npm test"]
			var parts []string
			for _, x := range list {
				s, _ := x.(string)
				parts = append(parts, s)
			}
			line, program := strings.Join(parts, " "), strings.TrimSuffix(strings.ToLower(base(parts[0])), ".exe")
			isShell := slices.Contains([]string{"bash", "sh", "zsh", "fish", "dash", "powershell", "pwsh", "cmd"}, program)
			if len(parts) == 3 && isShell && (strings.HasPrefix(parts[1], "-") || program == "cmd") {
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
	for _, key := range []string{"file_path", "path", "absolute_path", "filePath", "target_file", "AbsolutePath", "TargetFile", "relativeWorkspacePath", "targetFile"} {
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
	// Optional: the words in its arguments that make it a server, which runs the sessions of any folder.
	servers []string
	// Optional: the words that make it a single run, which works on one prompt from start to end.
	runs []string
	// The commands are of an app that runs its sessions, which say so (transcript.app).
	isApp bool
	// It tells which process has a session open (transcript.owner, set by `complete`), whatever that is called.
	tellsProcess bool
	// Optional, of a tool that tells: the processes of its terminals, also before their first prompt.
	terminals func() []int32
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
	running := procs.tools(s.commands, s.servers, s.runs)
	for i := range running {
		if s.isApp {
			running[i].kind = app
		}
	}
	if len(running) == 0 && !s.tellsProcess {
		return nil // costs nothing for tools that aren't in use
	}
	all := s.transcripts(now)
	if s.complete != nil {
		all = s.complete(all)
	}
	var known []transcript
	for _, t := range all {
		if t.owner.pid != 0 {
			if procs.alive(t.owner.pid, t.owner.since) {
				t.endTurnUnlessSince(procs.byPID[t.owner.pid].started)
			} else if t.isOpen != nil && *t.isOpen {
				t.owner = owner{} // the tool says that it's open: another process has it now, or it crashed
			} else {
				continue // it was closed with its process
			}
		} else if s.tellsProcess && t.isClosed() {
			continue
		}
		known = append(known, t)
	}
	if s.terminals != nil {
		running = unlisted(running, s.terminals())
	}
	return open(s.tool, known, running, s.tellsProcess, now, home())
}

// unlisted drops the terminals that the tool tells of: they have the session that it says, or none yet.
func unlisted(running []process, terminals []int32) []process {
	return slices.DeleteFunc(running, func(p process) bool { return p.kind == oneSession && slices.ContainsFunc(terminals, p.has) })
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

func (t transcript) isClosed() bool     { return t.isOpen != nil && !*t.isOpen }
func (t transcript) isSurelyOpen() bool { return t.isOpen != nil && *t.isOpen }

// began is when its last prompt came, as far as that's known.
func (t transcript) began() time.Time {
	if t.turnStarted.IsZero() {
		return t.lastActivity
	}
	return t.turnStarted
}

// isNewer: its last prompt came after its runner last worked on it. That is logged late, so while it still runs, a few seconds
// don't count.
func (t transcript) isNewer() bool { return t.began().After(t.runner.since.Add(5 * time.Second)) }

// turn is when it gets a process of its folder: first what's open, then what may be, then an app's, unless it's known that a
// terminal went on with it. A closed one can be of a terminal with an older version, which doesn't tell.
func (t unmatched) turn() int {
	switch {
	case t.app != "" && t.by == nil:
		return 2
	case t.isSurelyOpen():
		return 0
	case t.app != "":
		return 2
	case t.isOpen != nil:
		return 1
	}
	return 0
}

func earlier(a, b time.Time) time.Time {
	if a.IsZero() || b.Before(a) {
		return b
	}
	return a
}

func samePath(a, b string) bool {
	if len(a) > 1 && a[1] == ':' { // Windows: any case, either slash
		return strings.EqualFold(strings.ReplaceAll(a, "/", `\`), strings.ReplaceAll(b, "/", `\`))
	}
	return a == b
}

type unmatched struct {
	transcript
	by *process
}

// isFree: a terminal can have it. One of an app can be too new to know.
func (t unmatched) isFree(hasServer bool, now time.Time) bool {
	if t.by == nil {
		return t.runner.pid == 0 && !(t.app != "" && t.isSurelyOpen() && hasServer && t.isNewAt(now))
	}
	return t.by.kind == daemon && !t.isClosed()
}

// lag is how late a tool may tell which process works on a session.
const lag = 20 * time.Second

func (t transcript) isNewAt(now time.Time) bool { return now.Sub(t.began()) < lag }

// fits, where the logs tell who works on a session: an open one that no process is known to work on is that of a single run, such
// as `codex exec`, which has no logs. Without one it was killed. It can also be too new to know. No terminal has that of a run
// that's over.
func (t unmatched) fits(logs bool, processes []process, now time.Time) bool {
	if t.isRun && t.by == nil && t.isClosed() {
		return false
	}
	return !logs || t.by != nil || !t.isSurelyOpen() || t.isNewAt(now) ||
		slices.ContainsFunc(processes, func(p process) bool { return p.isRun && !p.started.After(t.began().Add(5*time.Second)) })
}

// open matches transcripts (newest first) with the running processes. Where the tool doesn't tell, each process has one
// session in its folder, the latest one it has worked on. Editors and desktop apps run the tool outside any project, for many
// sessions at once: then those used in the last half hour count, and for a day the ones that wait for the user, that their
// server is known to work on, or that the app lists.
func open(tool string, all []transcript, running []process, tellsProcess bool, now time.Time, home string) (out []Session) {
	var left []unmatched
	taken, servers, tells := map[int32]bool{}, map[int32]bool{}, tellsProcess
	logs := !tellsProcess && slices.ContainsFunc(all, func(t transcript) bool { return t.runner.pid != 0 })
	hasServer := slices.ContainsFunc(running, func(p process) bool { return p.kind == server })
	for _, t := range all {
		if t.cwd == "" {
			continue
		}
		// A server isn't the terminal it's in.
		if slices.ContainsFunc(running, func(p process) bool { return p.kind != oneSession && t.owner.pid != 0 && p.has(t.owner.pid) }) {
			t.owner, t.runner = owner{}, t.owner
		}
		tells = tells || t.runner.pid != 0 || t.isOpen != nil
		if t.owner.pid != 0 {
			taken[t.owner.pid] = true
			out = append(out, t.session(tool, t.owner.pid, now))
			continue
		}
		if t.runner.pid == 0 {
			left = append(left, unmatched{t, nil})
			continue
		}
		i := slices.IndexFunc(running, func(p process) bool { return p.has(t.runner.pid) && p.runs(t.runner.since) })
		if i >= 0 {
			p := running[i]
			t.endTurnUnlessSince(p.started)
			if p.kind != oneSession {
				if tellsProcess || !t.isNewer() || t.turnStarted.IsZero() || now.Sub(t.turnStarted) < lag {
					servers[p.pid] = true
					left = append(left, unmatched{t, &p})
					continue
				}
			} else if !taken[p.pid] {
				taken[p.pid] = true
				t.app = "" // it was continued in a terminal
				out = append(out, t.session(tool, p.pid, now))
				continue
			}
		}
		// That process is gone, or went on to a newer one, or a server no longer works on it.
		if t.isNewer() && !t.isClosed() || i < 0 && t.isSurelyOpen() && t.began().After(t.runner.since) {
			t.runner = owner{} // another one goes on with it and doesn't say so: `codex exec`
			left = append(left, unmatched{t, nil})
		} else if t.app != "" && (i < 0 || running[i].kind != oneSession) { // the app lists it again when it's back
			if t.goesOn() {
				t.stop(time.Time{})
			}
			if i < 0 {
				left = append(left, unmatched{t, nil})
			} else {
				servers[running[i].pid] = true
				left = append(left, unmatched{t, &running[i]})
			}
		}
	}
	byFolder := map[string][]process{}
	var folders []string
	for _, p := range running {
		if p.kind == app || p.kind == daemon && tells || servers[p.pid] || taken[p.pid] || slices.ContainsFunc(p.programs, func(pid int32) bool { return taken[pid] }) {
			continue
		}
		if byFolder[p.cwd] == nil {
			folders = append(folders, p.cwd)
		}
		byFolder[p.cwd] = append(byFolder[p.cwd], p)
	}
	sort.Strings(folders)
	var anywhere, apps time.Time       // since when some run sessions of any folder, and those of an app
	inFolder := map[string]time.Time{} // since when a server runs those of a folder
	var unused []process               // the terminals without a session of their folder
	isSure := true
	for _, cwd := range folders {
		procs := byFolder[cwd]
		var since time.Time
		var terminals []process
		for _, p := range procs {
			since = earlier(since, p.started)
			if p.kind == oneSession {
				terminals = append(terminals, p)
			}
		}
		used := map[string]bool{}
		for turn := range 3 {
			for _, t := range left {
				most := len(procs)
				if t.isClosed() {
					most = len(terminals)
				}
				if len(used) >= most || t.turn() != turn || !t.isFree(hasServer, now) || !samePath(t.cwd, cwd) || t.lastActivity.Before(since.Add(-5*time.Second)) ||
					!t.fits(logs, procs, now) {
					continue
				}
				used[t.id] = true
				t.app = ""
				pid := int32(0)
				if len(procs) == 1 { // with several in one folder there's no telling which process is whose
					pid = procs[0].pid
				}
				out = append(out, t.session(tool, pid, now))
			}
		}
		left = slices.DeleteFunc(left, func(t unmatched) bool { return used[t.id] })
		if len(terminals) > len(used) {
			unused = append(unused, terminals[len(used):]...)
			isSure = isSure && len(used) == 0
		}
		if tellsProcess {
			continue
		}
		isTop := cwd == "/" || samePath(cwd, home) || strings.HasSuffix(strings.ToLower(cwd), `\system32`)
		for _, p := range procs {
			if p.kind != oneSession {
				if inFolder[cwd] = earlier(inFolder[cwd], p.started); isTop {
					apps = earlier(apps, p.started)
				}
			}
			if isTop && (p.kind != oneSession || len(used) < len(procs)) {
				anywhere = earlier(anywhere, p.started)
			}
		}
	}
	// A terminal can have a session of another folder open. A tool that tells which process began it calls it open for longer: then
	// only a prompt since that is gone shows that another one has it.
	var since time.Time
	for _, p := range unused {
		since = earlier(since, p.started)
	}
	free := len(unused)
	left = slices.DeleteFunc(left, func(t unmatched) bool {
		at := t.lastActivity
		if tellsProcess {
			at = t.began()
		}
		if free == 0 || !t.isSurelyOpen() || !t.isFree(hasServer, now) || t.app != "" && t.by == nil || tellsProcess && t.by != nil ||
			at.Before(since.Add(-5*time.Second)) || !t.fits(logs, unused, now) {
			return false
		}
		free--
		t.app = ""
		pid := int32(0)
		if len(unused) == 1 && isSure {
			pid = unused[0].pid
		}
		out = append(out, t.session(tool, pid, now))
		return true
	})
	// Another program's server can be taken for that of an app, until it has a session.
	for _, p := range running {
		if p.kind == app {
			apps = earlier(apps, p.started)
		}
	}
	for _, t := range left {
		if t.app != "" && t.by != nil {
			apps = earlier(apps, t.by.started)
		}
	}
	for _, t := range left {
		started, pid := anywhere, int32(0)
		switch {
		case t.by != nil:
			started = t.by.started
			if t.by.kind == server {
				pid = t.by.pid
			}
		case t.app != "":
			started = apps
		default:
			for cwd, since := range inFolder {
				if samePath(t.cwd, cwd) {
					started = earlier(started, since)
				}
			}
		}
		if started.IsZero() && t.by == nil {
			continue
		}
		t.endTurnUnlessSince(started)
		// What's done in an editor counts for a while, also when it shows another one meanwhile.
		if t.isClosed() && t.app == "" && (t.by == nil || t.by.kind != server) && !t.goesOn() {
			continue
		}
		most := 30 * time.Minute
		if t.app != "" || len(t.asked) > 0 || t.by != nil && len(t.pending) > 0 {
			most = 24 * time.Hour
		}
		if now.Sub(t.lastActivity) < most {
			out = append(out, t.session(tool, pid, now))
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
	s := Session{ID: tool + ":" + t.id, Tool: tool, PID: pid, SessionID: t.id, Folder: t.cwd, Title: clean(t.title, 120), Entrypoint: t.app, Group: t.group,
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
