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

// open matches transcripts (newest first) with the running processes. Where the tool doesn't tell, each process has one
// session in its folder, the latest one it has worked on. Editors and desktop apps run the tool outside any project, for many
// sessions at once: then those used in the last half hour count, and for a day the ones that wait for the user, that their
// server is known to work on, or that the app lists. As in Sidelong's Core/Agents/Sources/OpenSessions.swift.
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
