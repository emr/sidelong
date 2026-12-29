package sessions

import (
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// grok: ~/.grok/sessions/<escaped folder>/<session>/updates.jsonl, events.jsonl for the approvals, and summary.json.
// ~/.grok/active_sessions.json has those open in terminals with their processes. Version 2 has its sessions in ~/.grok/agent-host.
func grok(root string) reader {
	isHost := hasExt(".sqlite")
	companions := func(file string) []string {
		if isHost(file) {
			return hostCompanions(file)
		}
		return []string{filepath.Join(filepath.Dir(file), "events.jsonl"), filepath.Join(filepath.Dir(file), "summary.json")}
	}
	list := func() []object {
		data, _ := os.ReadFile(filepath.Join(root, "active_sessions.json"))
		var open any
		json.Unmarshal(data, &open)
		return objects(open)
	}
	log := grokLog{latest: map[string]grokLine{}}
	// An editor's `grok agent stdio` has all of its threads. `grok agent leader` runs those of the terminals.
	return reader{tool: "grok", commands: []string{"grok"}, servers: []string{"agent"}, companions: companions, tellsProcess: true,
		files: func() []string {
			return append(walk(filepath.Join(root, "sessions"), hasName("updates.jsonl")), hostFiles(filepath.Join(root, "agent-host"))...)
		},
		read: func(file string) ([]transcript, bool) {
			if isHost(file) {
				return readHost(file)
			}
			dir, next := filepath.Dir(file), companions(file)
			summary, isWhole := about(next[1])
			_, tail, ok := ends(file, 0, 256<<10)
			if !ok || !isWhole {
				return nil, false
			}
			escaped, _ := url.PathUnescape(filepath.Base(filepath.Dir(dir)))
			t := transcript{id: first(summary.obj("info").str("id"), filepath.Base(dir)),
				cwd: first(summary.obj("info").str("cwd"), escaped), title: first(summary.str("generated_title"), summary.str("session_summary"))}
			text, speaker := "", "" // messages come in chunks
			lines(tail, func(o object) {
				u := o.obj("params").obj("update")
				kind, at := u.str("sessionUpdate"), o.time("timestamp")
				if kind == "" {
					return
				}
				if kind != speaker {
					text = ""
				}
				speaker = kind
				text += u.obj("content").str("text")
				switch kind {
				case "user_message_chunk":
					t.prompt(text, at)
				case "agent_message_chunk":
					t.reply(text, at)
					t.turnOver = &no
				case "agent_thought_chunk":
					t.lastEvent, t.turnOver = "thinking", &no
					t.touch(at)
				case "tool_call":
					id, input := u.str("toolCallId"), u.obj("rawInput")
					t.toolStarted(id, u.str("title"), input, at)
					switch first(u.obj("_meta").obj("x.ai/tool").str("name"), u.str("title")) {
					case "ask_user_question":
						t.askQuestion(id, input, at)
					case "exit_plan_mode":
						t.ask(id, approval, "Plan", at)
					}
				case "tool_call_update":
					if s := u.str("status"); s == "completed" || s == "failed" {
						t.toolFinished(u.str("toolCallId"), at)
					}
				case "turn_completed":
					switch u.str("stop_reason") {
					case "error":
						t.fail(u.str("agent_result"), at)
					case "cancelled":
						t.stop(at)
					default:
						t.endTurn(at)
					}
				}
			})
			since := grokApproval(next[0])
			if n := len(t.pending); t.goesOn() && len(t.asked) == 0 && !since.IsZero() {
				id := ""
				if n > 0 { // it writes down a call right before it asks for it, and the next one after the answer
					id = t.pending[n-1].id
				}
				t.ask(id, approval, "", since)
			}
			return []transcript{t}, true
		},
		// Every terminal is in the list. A `grok -p` or an editor's `grok agent` isn't.
		terminals: func() (found []int32) {
			for _, o := range list() {
				found = append(found, o.whole("pid"))
			}
			return found
		},
		complete: func(all []transcript) []transcript {
			for _, o := range list() {
				for i := range all {
					if pid := o.whole("pid"); pid > 0 && all[i].id == o.str("session_id") {
						all[i].owner = owner{pid, o.time("opened_at")}
					}
				}
			}
			if len(all) > 0 {
				log.read(filepath.Join(root, "logs", "unified.jsonl"))
			}
			for i, t := range all {
				if last, ok := log.latest[t.id]; ok && t.owner.pid == 0 && !exists(filepath.Join(root, "agent-host", "sessions", t.id)) {
					if all[i].runner = last.by; last.isEnd {
						all[i].isOpen = &no
					}
				}
			}
			return all
		}}
}

// grokApproval is since when an approval is open, going by a session's events.jsonl. The requests have no id, but come one after
// the other.
func grokApproval(file string) (since time.Time) {
	_, latest, _ := ends(file, 0, 32<<10)
	lines(latest, func(o object) {
		if since = (time.Time{}); o.str("type") == "permission_requested" {
			since = o.time("ts")
		}
	}, `"permission_re`, `"turn_`)
	return since
}

// grokLog is Grok's own log. Each line has the process that wrote it and, if it's about one, the session.
type grokLog struct {
	stamp  stamp
	latest map[string]grokLine // the last line of each session
}

type grokLine struct {
	by    owner
	isEnd bool
}

func (l *grokLog) read(file string) {
	info, err := os.Stat(file)
	if err != nil || l.stamp == (stamp{info.ModTime(), info.Size()}) {
		return
	}
	// Only what's new, with a line that may have been half written.
	most := int64(1 << 20)
	if l.stamp.size > 0 && info.Size() >= l.stamp.size {
		most = min(most, info.Size()-l.stamp.size+8<<10)
	}
	l.stamp = stamp{info.ModTime(), info.Size()}
	_, tail, _ := ends(file, 0, most)
	lines(tail, func(o object) {
		if id, pid := o.str("sid"), o.whole("pid"); id != "" && pid > 0 {
			l.latest[id] = grokLine{owner{pid, o.time("ts")}, strings.HasPrefix(o.str("msg"), "session_end")}
		}
	}, `"sid"`)
}
