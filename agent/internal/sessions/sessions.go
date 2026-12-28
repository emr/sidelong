// Package sessions finds the AI coding tools on this computer and what their sessions are doing.
//
// It reads what the tools log in this user's home folder and sends one-line summaries: no transcripts, no command output.
// Sidelong decodes them in Core/Workspace/AgentMessages.swift.
package sessions

import (
	"reflect"
	"sort"
	"time"
)

type Session struct {
	ID           string    `json:"id"`
	Tool         string    `json:"tool"`
	PID          int32     `json:"pid,omitempty"`
	SessionID    string    `json:"sessionId,omitempty"`
	Folder       string    `json:"cwd"`
	Name         string    `json:"name,omitempty"`
	Title        string    `json:"title,omitempty"`
	Kind         string    `json:"kind,omitempty"`
	Entrypoint   string    `json:"entrypoint,omitempty"`
	Group        string    `json:"group,omitempty"`     // its project, as the app that runs it calls it
	Ancestors    []string  `json:"ancestors,omitempty"` // programs it descends from, nearest first
	Nested       bool      `json:"isNested,omitempty"`  // another session started it
	Status       string    `json:"status"`              // waiting, busy, shell or idle
	Since        int64     `json:"since,omitempty"`     // times are milliseconds since 1970
	WaitingFor   string    `json:"waitingFor,omitempty"`
	Needs        string    `json:"needs,omitempty"`
	PendingTool  string    `json:"pendingTool,omitempty"`
	Failure      string    `json:"failure,omitempty"` // why it stopped, if with an error
	Background   string    `json:"background,omitempty"`
	LastEvent    string    `json:"lastEvent,omitempty"`
	LastPrompt   string    `json:"lastPrompt,omitempty"`
	LastReply    string    `json:"lastReply,omitempty"`
	LastActivity int64     `json:"lastActivity,omitempty"`
	Commands     []Command `json:"commands,omitempty"`
}

// Command is a shell command the session is running right now.
type Command struct {
	PID         int32  `json:"pid"`
	Command     string `json:"command"`
	Description string `json:"description,omitempty"`
	Started     int64  `json:"started"`
}

func millis(t time.Time) int64 {
	if t.IsZero() {
		return 0
	}
	return t.UnixMilli()
}

type source interface {
	scan(procs *processes, now time.Time) []Session
}

// Run scans every 3 s while a session is at work and every 10 s otherwise, and calls `changed` with what it found when
// that's something else than before.
func Run(changed func(sessions []Session, tools []string)) {
	sources := []source{newClaude(folder("CLAUDE_CONFIG_DIR", ".claude"))}
	for _, r := range readers() {
		sources = append(sources, &logSource{reader: r})
	}
	procs := newProcesses()
	var last []Session
	var tools []string
	var looked time.Time
	for first := true; ; first = false {
		procs.refresh()
		found := scan(sources, procs, time.Now())
		before := tools
		if time.Since(looked) > 5*time.Minute {
			tools, looked = Installed(), time.Now()
		}
		if first || !reflect.DeepEqual(found, last) || !reflect.DeepEqual(tools, before) {
			last = found
			changed(found, tools)
		}
		wait := 10 * time.Second
		for _, s := range found {
			if s.Status != "idle" {
				wait = 3 * time.Second
			}
		}
		time.Sleep(wait)
	}
}

func scan(sources []source, procs *processes, now time.Time) []Session {
	found := []Session{}
	for _, s := range sources {
		found = append(found, s.scan(procs, now)...)
	}
	pids := map[int32]bool{}
	for _, s := range found {
		pids[s.PID] = s.PID != 0
	}
	for i := range found {
		if found[i].PID != 0 {
			found[i].Ancestors, found[i].Nested = procs.ancestors(found[i].PID, pids)
		}
	}
	sort.SliceStable(found, func(a, b int) bool { return found[a].ID < found[b].ID })
	return found
}
