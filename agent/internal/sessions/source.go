package sessions

import (
	"os"
	"slices"
	"sort"
	"time"
)

// reader reads one tool's session files. As in Sidelong's Core/Agents/Sources/TranscriptReader.swift.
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

// isAtWork: one of them is in the middle of its work, or waits for the user.
func (c cached) isAtWork() bool {
	return slices.ContainsFunc(c.found, func(t transcript) bool { return t.goesOn() || len(t.pending)+len(t.asked) > 0 })
}

// logSource finds the sessions of a tool that logs its work but not which sessions are open: a session is, when the tool
// runs in the folder of one of its latest transcripts. As in Sidelong's Core/Agents/Sources/TranscriptSource.swift.
type logSource struct {
	reader
	recent []string // the files of the last week, newest first
	listed time.Time
	cache  map[string]cached
	others map[string]stamp // files without a session of the user, such as those of subagents. They're read again when they change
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
	all := s.transcripts(len(running), now)
	if s.complete != nil {
		all = s.complete(all)
	}
	var known []transcript
	for _, t := range all {
		if t.owner.pid != 0 {
			if procs.alive(t.owner.pid, t.owner.since) {
				t.endTurnUnlessSince(procs.byPID[t.owner.pid].started)
			} else if t.isSurelyOpen() {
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
	return match(s.tool, known, running, s.tellsProcess, now, home())
}

// unlisted drops the terminals that the tool tells of: they have the session that it says, or none yet.
func unlisted(running []process, terminals []int32) []process {
	return slices.DeleteFunc(running, func(p process) bool { return p.kind == oneSession && slices.ContainsFunc(terminals, p.has) })
}

// transcripts returns the latest ones, newest first: those of the 20 newest files and one more for each process, and older ones as
// long as they're at work, because a session that waits for the user writes nothing, however many others do. The folders are listed
// every 20 s, the files in use looked at every time.
func (s *logSource) transcripts(processes int, now time.Time) (all []transcript) {
	if now.Sub(s.listed).Abs() > 20*time.Second {
		s.list(now)
	}
	used, reads := map[string]cached{}, 0
	look := func(file string) {
		at := s.stamp(file)
		if s.others[file] == at || !isRecent(at, now) {
			return
		}
		known, ok := s.cache[file]
		if known.stamp != at && reads < 60 {
			reads++
			if found, isReadable := s.read(file); isReadable { // what was read before stays while it can't be read
				if len(found) == 0 {
					s.others[file] = at
					return
				}
				for i := range found {
					if found[i].lastActivity.IsZero() {
						found[i].lastActivity = at.modified
					}
				}
				known, ok = cached{at, found}, true
			}
		}
		if ok {
			used[file] = known
			all = append(all, known.found...)
		}
	}
	for i, file := range s.recent {
		if len(used) >= 20+processes {
			break
		}
		if _, isOther := s.others[file]; i < 20 || !isOther { // there can be hundreds without a session
			look(file)
		}
	}
	for file, known := range s.cache {
		if _, ok := used[file]; !ok && known.isAtWork() && len(used) < 60+processes {
			look(file)
		}
	}
	s.cache = used
	sort.SliceStable(all, func(a, b int) bool { return all[a].lastActivity.After(all[b].lastActivity) })
	return all
}

func (s *logSource) list(now time.Time) {
	stamps, others := map[string]stamp{}, map[string]stamp{}
	s.recent, s.listed = nil, now
	for _, file := range s.files() {
		if at := s.stamp(file); isRecent(at, now) {
			if stamps[file] = at; s.others[file] == at {
				others[file] = at
			}
			s.recent = append(s.recent, file)
		}
	}
	s.others = others
	sort.SliceStable(s.recent, func(a, b int) bool { return stamps[s.recent[a]].modified.After(stamps[s.recent[b]].modified) })
}

func isRecent(at stamp, now time.Time) bool { return now.Sub(at.modified) < 7*24*time.Hour }
