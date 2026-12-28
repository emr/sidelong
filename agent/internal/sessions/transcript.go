package sessions

import (
	"slices"
	"strings"
	"time"
)

// transcript is what a session's own files say about it. As in Sidelong's Core/Agents/Sources/Transcript.swift.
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

// askQuestion: it waits for the answer to the question in these arguments of a tool.
func (t *transcript) askQuestion(id string, input object, at time.Time) {
	t.ask(id, answer, askedIn(input), at)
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

// callSummary is toolSummary for tools that name their commands and arguments differently. It and askedIn are as in Sidelong's
// Core/Agents/Sources/ToolArguments.swift.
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

// words is a message's text: plain, or the text blocks in a list of blocks.
func words(content any) string {
	if s, ok := content.(string); ok {
		return s
	}
	var parts []string
	for _, b := range objects(content) {
		switch kind := b.str("type"); kind {
		case "", "text", "Text", "input_text", "output_text":
			if s := b.str("text"); s != "" && (kind != "" || b["type"] == nil) {
				parts = append(parts, s)
			}
		}
	}
	return strings.Join(parts, "\n\n")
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
