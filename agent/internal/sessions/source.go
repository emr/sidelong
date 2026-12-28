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

// logSource finds the sessions of a tool that logs its work but not which sessions are open: a session is, when the tool
// runs in the folder of one of its latest transcripts. As in Sidelong's Core/Agents/Sources/TranscriptSource.swift.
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
