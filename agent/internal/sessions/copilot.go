package sessions

import (
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// copilot, in the terminal, in VS Code and in its own app: ~/.copilot/session-state/<session>/events.jsonl and workspace.yaml.
// While a session is open, there's a file with the process id next to them.
func copilot(root string) reader {
	sessions := filepath.Join(root, "session-state")
	workspace := func(file string) []string { return []string{filepath.Join(filepath.Dir(file), "workspace.yaml")} }
	return reader{tool: "copilot-cli", commands: []string{"copilot"}, companions: workspace, tellsProcess: true,
		files: func() []string { hits, _ := filepath.Glob(filepath.Join(sessions, "*", "events.jsonl")); return hits },
		read: func(file string) ([]transcript, bool) {
			head, tail, ok := ends(file, 64<<10, 256<<10)
			if !ok {
				return nil, true
			}
			t := transcript{id: filepath.Base(filepath.Dir(file))}
			lines(head, func(o object) { t.cwd = first(o.obj("data").obj("context").str("cwd"), t.cwd) }, `"session.start"`)
			yaml, _ := os.ReadFile(workspace(file)[0])
			for _, line := range strings.Split(string(yaml), "\n") {
				key, value, _ := strings.Cut(line, ":")
				switch value = strings.Trim(value, " \"'\r"); {
				case value == "":
				case key == "cwd":
					t.cwd = value
				case key == "name":
					t.title = value
				}
			}
			goesOn := false // the answer that just ended has tool calls, so there will be another one
			// Helpers in the background work on after the answer, and again when the agent writes to them.
			isAnswered := false
			atWork := map[string]bool{} // those at work, with whether their answer goes on
			helped := func(at time.Time, wasStopped bool) {
				t.touch(at)
				switch {
				case !isAnswered:
				case len(atWork) > 0:
					t.turnOver = &no
				case t.isOver():
				case wasStopped:
					t.stop(at)
				default:
					t.endTurn(at)
				}
			}
			lines(tail, func(o object) {
				at, data, kind, helper := o.time("timestamp"), o.obj("data"), o.str("type"), o.str("agentId")
				switch {
				case kind == "permission.requested" || kind == "program.permission_requested":
					// The user's own hook has already decided some.
					if data.boolean("resolvedByHook") {
						return
					}
					what, text := data.obj("permissionRequest"), ""
					if command := what.str("fullCommandText"); command != "" {
						text = "Bash: " + command
					}
					for _, p := range t.pending {
						if text == "" && p.id == what.str("toolCallId") {
							text = p.summary
						}
					}
					t.ask(data.str("requestId"), approval, first(text, what.str("intention")), at)
				case kind == "permission.completed":
					t.answered(data.str("requestId"), at)
				case kind == "subagent.started" && data.str("executionMode") == "background":
					if helper != "" {
						atWork[helper] = true
					}
					t.touch(at)
				case kind == "subagent.completed" || kind == "subagent.failed":
					delete(atWork, helper)
					helped(at, data.boolean("cancelled"))
				case helper != "":
					goesOn, isAtWork := atWork[helper]
					switch kind {
					case "user.message", "assistant.turn_start":
						atWork[helper] = true
					case "assistant.message":
						if isAtWork {
							atWork[helper] = len(data.objs("toolRequests")) > 0
						}
					case "assistant.turn_end":
						if !goesOn {
							delete(atWork, helper)
						}
					case "session.error":
						delete(atWork, helper)
					}
					helped(at, false)
				case kind == "session.resume":
					if !data.boolean("sessionWasActive") {
						clear(atWork) // none outlived the process
					}
				case kind == "user.message":
					if data.str("source") == "" { // skills and other agents write in the user's name
						isAnswered = false
						t.prompt(data.str("content"), at)
					}
				case kind == "assistant.turn_start":
					t.turnOver, goesOn, isAnswered = &no, false, false
					t.touch(at)
				case kind == "assistant.message":
					t.reply(data.str("content"), at)
					goesOn = len(data.objs("toolRequests")) > 0
				case kind == "tool.execution_start":
					id, input := data.str("toolCallId"), data.obj("arguments")
					t.toolStarted(id, data.str("toolName"), input, at)
					switch data.str("toolName") {
					case "ask_user":
						t.ask(id, answer, askedIn(input), at)
					case "exit_plan_mode":
						t.ask(id, approval, "Plan", at)
					}
				case kind == "tool.execution_complete":
					t.toolFinished(data.str("toolCallId"), at)
				case kind == "assistant.turn_end":
					if len(t.pending) > 0 || goesOn || t.isOver() {
						return
					}
					isAnswered = true
					helped(at, false)
				case kind == "session.error":
					isAnswered = false
					t.fail(data.str("message"), at)
					code := data.str("errorCode")
					if data.str("errorType") == "quota" || code == "user_weekly_rate_limited" || code == "user_global_rate_limited" {
						t.lastEvent = "limited"
					}
				case kind == "abort" || kind == "session.shutdown":
					if isAnswered = false; !t.isOver() {
						t.stop(at)
					}
				}
			})
			return []transcript{t}, true
		},
		complete: func(all []transcript) []transcript {
			for i, t := range all {
				locks, _ := filepath.Glob(filepath.Join(sessions, t.id, "inuse.*.lock")) // "inuse.4711.lock"
				for _, lock := range locks {
					pid, err := strconv.ParseInt(strings.Split(filepath.Base(lock), ".")[1], 10, 32)
					info, _ := os.Stat(lock)
					if err == nil && info != nil && info.ModTime().After(all[i].owner.since) {
						all[i].owner = owner{int32(pid), info.ModTime()}
					}
				}
				if all[i].owner.pid == 0 {
					all[i].isOpen = &no
				}
			}
			return all
		}}
}
