package sessions

import (
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"time"

	ps "github.com/shirou/gopsutil/v4/process"
)

type process struct {
	pid, parent int32
	name        string // what it's called: for a script, the script's name rather than that of node or python
	exe         string
	started     time.Time
	isUnsure    bool // its arguments couldn't be read, as it's just starting or ending: it may be called otherwise
	// Only filled in by tools():
	cwd      string
	kind     kind
	isRun    bool    // it works on one prompt and ends, such as `codex exec`
	programs []int32 // the programs it started, if it's their launcher
}

// kind: a process in a terminal has one session. A server has those of the app that started it, of any folder, and a daemon
// those of whatever connects to it, such as the tool in a terminal. An app has the ones that say they're of it.
type kind int

const (
	oneSession kind = iota
	server
	daemon
	app
)

func (p process) has(pid int32) bool { return p.pid == pid || slices.Contains(p.programs, pid) }

// processes is a snapshot of the running programs. What's known of a process is kept while it runs.
type processes struct {
	byPID map[int32]process
}

func newProcesses() *processes { return &processes{byPID: map[int32]process{}} }

func (p *processes) refresh() {
	pids, err := ps.Pids()
	if err != nil {
		return
	}
	fresh := make(map[int32]process, len(pids))
	for _, pid := range pids {
		known, ok := p.byPID[pid]
		if !ok || known.isUnsure || known.isReplaced() {
			known = look(pid)
		} else if runtime.GOOS != "windows" && known.parent != 1 {
			// An orphan gets another parent.
			if parent, err := (&ps.Process{Pid: pid}).Ppid(); err == nil {
				known.parent = parent
			}
		}
		fresh[pid] = known
	}
	p.byPID = fresh
}

// isReplaced: another program runs under the number. On Linux a shell becomes the program that it's told to `exec`, and Windows
// soon gives the number of one that ended to the next.
func (p process) isReplaced() bool {
	h := &ps.Process{Pid: p.pid}
	if runtime.GOOS == "windows" {
		at, err := h.CreateTime()
		return err == nil && !time.UnixMilli(at).Equal(p.started)
	}
	exe, err := executable(h)
	return err == nil && exe != p.exe
}

// executable: on Linux it says so when a newer version has taken the file's place.
func executable(h *ps.Process) (string, error) {
	exe, err := h.Exe()
	return strings.TrimSuffix(exe, " (deleted)"), err
}

func look(pid int32) process {
	h := &ps.Process{Pid: pid}
	out := process{pid: pid}
	out.parent, _ = h.Ppid()
	out.exe, _ = executable(h)
	out.name, _ = h.Name()
	if out.name == "MainThread" { // what newer versions of Node call themselves on Linux, also inside a program of its own
		out.name = base(out.exe)
	}
	if at, err := h.CreateTime(); err == nil {
		out.started = time.UnixMilli(at)
	}
	name := strings.ToLower(strings.TrimSuffix(strings.ToLower(out.name), ".exe"))
	if interpreter(name) {
		arguments, err := h.CmdlineSlice()
		if out.isUnsure = err != nil || len(arguments) == 0; !out.isUnsure {
			name = scriptName(name, arguments)
		}
	}
	out.name = name
	return out
}

func interpreter(name string) bool {
	return name == "node" || strings.HasPrefix(name, "node-") || name == "bun" || name == "deno" || strings.HasPrefix(name, "python")
}

// scriptName: "/usr/bin/gemini" is "gemini", ".../node_modules/@acme/tool/dist/index.js" is "tool". Oh My Pi's package is called
// as Pi's is.
func scriptName(program string, arguments []string) string {
	if len(arguments) == 0 {
		return program
	}
	// A program that gives its process a title overwrites its arguments with it: "kimi-code" instead of "node …".
	if title := strings.TrimSuffix(strings.ToLower(base(arguments[0])), ".exe"); !interpreter(title) {
		return title
	}
	for _, a := range arguments[1:] {
		if a == "" || strings.HasPrefix(a, "-") {
			continue
		}
		parts := strings.FieldsFunc(a, func(r rune) bool { return r == '/' || r == '\\' })
		generic := []string{"index", "main", "cli", "cli-entry", "dist", "bin", "bundle", "build", "lib", "npm-loader", "__main__"}
		for len(parts) > 0 {
			last := parts[len(parts)-1]
			switch ext := filepath.Ext(last); ext {
			case ".js", ".mjs", ".cjs", ".py", ".ts":
				last = strings.TrimSuffix(last, ext)
			}
			if last == "pi-coding-agent" && slices.Contains(parts, "@oh-my-pi") {
				return "omp"
			}
			if !slices.Contains(generic, last) || len(parts) == 1 {
				return strings.ToLower(last)
			}
			parts = parts[:len(parts)-1]
		}
	}
	return program
}

// alive: the process exists and started no later than the session did, so a reused pid doesn't count.
func (p *processes) alive(pid int32, started time.Time) bool {
	found, ok := p.byPID[pid]
	return ok && found.runs(started)
}

func (p process) runs(session time.Time) bool {
	return session.IsZero() || p.started.IsZero() || !p.started.After(session.Add(5*time.Second))
}

// tools returns the processes of the tool whose command is called one of `names`. A launcher and the program it starts
// count once. One with an argument of `servers` is a server, one with an argument of `runs` a single run.
func (p *processes) tools(names, servers, runs []string) (found []process) {
	hits, isRun := map[int32]bool{}, map[int32]bool{} // the first says whether it's a server
	for pid, x := range p.byPID {
		if slices.Contains(names, x.name) {
			hits[pid] = false
			if len(servers)+len(runs) > 0 {
				arguments, _ := (&ps.Process{Pid: pid}).CmdlineSlice()
				if len(arguments) > 0 && base(arguments[0]) == "codex-linux-sandbox" { // Codex, for a command that it runs
					delete(hits, pid)
					continue
				}
				hits[pid] = slices.ContainsFunc(arguments, func(a string) bool { return slices.Contains(servers, a) })
				isRun[pid] = slices.ContainsFunc(arguments, func(a string) bool { return slices.Contains(runs, a) })
			}
		}
	}
	found = p.grouped(hits, func(pid int32) string {
		cwd, _ := (&ps.Process{Pid: pid}).Cwd()
		return trimFolder(cwd)
	})
	for i := range found {
		found[i].isRun = isRun[found[i].pid]
	}
	return found
}

func (p *processes) grouped(hits map[int32]bool, folder func(int32) string) (found []process) {
	for pid, serves := range hits {
		x := p.byPID[pid]
		by, started := hits[x.parent]
		if started && by == serves {
			continue // of a launcher
		}
		// Other users' processes don't tell their folder.
		if x.cwd = folder(pid); x.cwd == "" {
			continue
		}
		if serves {
			x.kind = server
			if started || p.isOrphan(x) { // the first one in a terminal starts the daemon
				x.kind = daemon
			}
		}
		for other, too := range hits {
			if p.byPID[other].parent == pid && too == serves {
				x.programs = append(x.programs, other)
			}
		}
		found = append(found, x)
	}
	slices.SortFunc(found, func(a, b process) int { return int(a.pid - b.pid) })
	return found
}

// isOrphan: what started it is gone. On Linux systemd then takes its place, and on Windows maybe a newer process with the
// same number.
func (p *processes) isOrphan(x process) bool {
	parent, ok := p.byPID[x.parent]
	return !ok || x.parent <= 1 || parent.name == "systemd" || parent.started.After(x.started)
}

// trimFolder drops the backslash that Windows adds: "C:\work\" is "C:\work".
func trimFolder(path string) string {
	if len(path) > 3 {
		return strings.TrimRight(path, `\`)
	}
	return path
}

func (p *processes) ancestors(pid int32, stop map[int32]bool) (found []string, stopped bool) {
	for at := p.byPID[pid].parent; at > 1 && len(found) < 32; {
		if stop[at] {
			return found, true
		}
		x, ok := p.byPID[at]
		if !ok || x.parent == at {
			break
		}
		found = append(found, first(x.exe, x.name))
		at = x.parent
	}
	return found, false
}
