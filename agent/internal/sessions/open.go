package sessions

import (
	"slices"
	"sort"
	"strings"
	"time"
)

type unmatched struct {
	transcript
	by *process
}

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

// matching is what `match` knows so far. Each of its steps finds the process of some of the sessions that are left.
type matching struct {
	tool    string
	running []process
	now     time.Time

	tellsProcess   bool // the tool tells which process has a session open
	tells          bool // or at least which one worked on it last, or whether it's open
	logs           bool // its logs tell who works on a session
	hasServer      bool
	taken, servers map[int32]bool       // the processes whose session the tool tells: terminals, and servers
	left           []unmatched          // the sessions for the steps that follow
	unused         []process            // the terminals without a session of their folder
	isSure         bool                 // no other in their folders has one, so it's known which ones those are
	anywhere, apps time.Time            // since when some run sessions of any folder, and those of an app
	inFolder       map[string]time.Time // since when a server runs those of a folder
	out            []Session
}

// match pairs transcripts (newest first) with the running processes. Where the tool doesn't tell, each process has one
// session in its folder, the latest one it has worked on. Editors and desktop apps run the tool outside any project, for many
// sessions at once: then those used in the last half hour count, and for a day the ones that wait for the user, that their
// server is known to work on, or that the app lists. As in Sidelong's Core/Agents/Sources/OpenSessions.swift.
func match(tool string, all []transcript, running []process, tellsProcess bool, now time.Time, home string) []Session {
	m := matching{tool: tool, running: running, now: now, tellsProcess: tellsProcess, tells: tellsProcess,
		logs:      !tellsProcess && slices.ContainsFunc(all, func(t transcript) bool { return t.runner.pid != 0 }),
		hasServer: slices.ContainsFunc(running, func(p process) bool { return p.kind == server }),
		taken:     map[int32]bool{}, servers: map[int32]bool{}, isSure: true, inFolder: map[string]time.Time{}}
	m.byProcess(all)
	m.inFolders(home)
	m.inOtherFolders()
	m.ofServers()
	return m.out
}

// byProcess takes the sessions whose process the tool tells: the one that has it open, or that worked on it last.
func (m *matching) byProcess(all []transcript) {
	for _, t := range all {
		if t.cwd == "" {
			continue
		}
		// A server isn't the terminal it's in.
		if slices.ContainsFunc(m.running, func(p process) bool { return p.kind != oneSession && t.owner.pid != 0 && p.has(t.owner.pid) }) {
			t.owner, t.runner = owner{}, t.owner
		}
		m.tells = m.tells || t.runner.pid != 0 || t.isOpen != nil
		if t.owner.pid != 0 {
			m.taken[t.owner.pid] = true
			m.out = append(m.out, t.session(m.tool, t.owner.pid, m.now))
			continue
		}
		if t.runner.pid == 0 {
			m.left = append(m.left, unmatched{t, nil})
			continue
		}
		i := slices.IndexFunc(m.running, func(p process) bool { return p.has(t.runner.pid) && p.runs(t.runner.since) })
		if i >= 0 {
			p := m.running[i]
			t.endTurnUnlessSince(p.started)
			if p.kind != oneSession {
				if m.tellsProcess || !t.isNewer() || t.turnStarted.IsZero() || m.now.Sub(t.turnStarted) < lag {
					m.servers[p.pid] = true
					m.left = append(m.left, unmatched{t, &p})
					continue
				}
			} else if !m.taken[p.pid] {
				m.taken[p.pid] = true
				t.app = "" // it was continued in a terminal
				m.out = append(m.out, t.session(m.tool, p.pid, m.now))
				continue
			}
		}
		// That process is gone, or went on to a newer one, or a server no longer works on it.
		if t.isNewer() && !t.isClosed() || i < 0 && t.isSurelyOpen() && t.began().After(t.runner.since) {
			t.runner = owner{} // another one goes on with it and doesn't say so: `codex exec`
			m.left = append(m.left, unmatched{t, nil})
		} else if t.app != "" && (i < 0 || m.running[i].kind != oneSession) { // the app lists it again when it's back
			if t.goesOn() {
				t.stop(time.Time{})
			}
			if i < 0 {
				m.left = append(m.left, unmatched{t, nil})
			} else {
				m.servers[m.running[i].pid] = true
				m.left = append(m.left, unmatched{t, &m.running[i]})
			}
		}
	}
}

// inFolders gives the processes in a folder its latest sessions.
func (m *matching) inFolders(home string) {
	byFolder := map[string][]process{}
	var folders []string
	for _, p := range m.running {
		if p.kind == app || p.kind == daemon && m.tells || m.servers[p.pid] || m.taken[p.pid] || slices.ContainsFunc(p.programs, func(pid int32) bool { return m.taken[pid] }) {
			continue
		}
		if byFolder[p.cwd] == nil {
			folders = append(folders, p.cwd)
		}
		byFolder[p.cwd] = append(byFolder[p.cwd], p)
	}
	sort.Strings(folders)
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
			for _, t := range m.left {
				most := len(procs)
				if t.isClosed() {
					most = len(terminals)
				}
				if len(used) >= most || t.turn() != turn || !t.isFree(m.hasServer, m.now) || !samePath(t.cwd, cwd) || t.lastActivity.Before(since.Add(-5*time.Second)) ||
					!t.fits(m.logs, procs, m.now) {
					continue
				}
				used[t.id] = true
				t.app = ""
				pid := int32(0)
				if len(procs) == 1 { // with several in one folder there's no telling which process is whose
					pid = procs[0].pid
				}
				m.out = append(m.out, t.session(m.tool, pid, m.now))
			}
		}
		m.left = slices.DeleteFunc(m.left, func(t unmatched) bool { return used[t.id] })
		if len(terminals) > len(used) {
			m.unused = append(m.unused, terminals[len(used):]...)
			m.isSure = m.isSure && len(used) == 0
		}
		if m.tellsProcess {
			continue
		}
		isTop := cwd == "/" || samePath(cwd, home) || strings.HasSuffix(strings.ToLower(cwd), `\system32`)
		for _, p := range procs {
			if p.kind != oneSession {
				if m.inFolder[cwd] = earlier(m.inFolder[cwd], p.started); isTop {
					m.apps = earlier(m.apps, p.started)
				}
			}
			if isTop && (p.kind != oneSession || len(used) < len(procs)) {
				m.anywhere = earlier(m.anywhere, p.started)
			}
		}
	}
}

// inOtherFolders: a terminal can have a session of another folder open. A tool that tells which process began it calls it open
// for longer: then only a prompt since that is gone shows that another one has it.
func (m *matching) inOtherFolders() {
	var since time.Time
	for _, p := range m.unused {
		since = earlier(since, p.started)
	}
	free := len(m.unused)
	m.left = slices.DeleteFunc(m.left, func(t unmatched) bool {
		at := t.lastActivity
		if m.tellsProcess {
			at = t.began()
		}
		if free == 0 || !t.isSurelyOpen() || !t.isFree(m.hasServer, m.now) || t.app != "" && t.by == nil || m.tellsProcess && t.by != nil ||
			at.Before(since.Add(-5*time.Second)) || !t.fits(m.logs, m.unused, m.now) {
			return false
		}
		free--
		t.app = ""
		pid := int32(0)
		if len(m.unused) == 1 && m.isSure {
			pid = m.unused[0].pid
		}
		m.out = append(m.out, t.session(m.tool, pid, m.now))
		return true
	})
}

// ofServers takes the sessions that a server or an app has, of any folder.
func (m *matching) ofServers() {
	// Another program's server can be taken for that of an app, until it has a session.
	for _, p := range m.running {
		if p.kind == app {
			m.apps = earlier(m.apps, p.started)
		}
	}
	for _, t := range m.left {
		if t.app != "" && t.by != nil {
			m.apps = earlier(m.apps, t.by.started)
		}
	}
	for _, t := range m.left {
		started, pid := m.anywhere, int32(0)
		switch {
		case t.by != nil:
			started = t.by.started
			if t.by.kind == server {
				pid = t.by.pid
			}
		case t.app != "":
			started = m.apps
		default:
			for cwd, since := range m.inFolder {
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
		if m.now.Sub(t.lastActivity) < most {
			m.out = append(m.out, t.session(m.tool, pid, m.now))
		}
	}
}
