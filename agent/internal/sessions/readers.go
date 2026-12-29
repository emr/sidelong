package sessions

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// The tools whose sessions can be read, as in Sidelong's Core/Agents/AgentSources.swift. Each has its reader there too, in
// Core/Agents/Sources: when a tool's files change shape, change both.
func readers() []reader {
	return []reader{
		codex(folder("CODEX_HOME", ".codex")), gemini(folder("", ".gemini/tmp")), qwen(folder("", ".qwen/projects")),
		copilot(folder("COPILOT_HOME", ".copilot")), grok(folder("GROK_HOME", ".grok")), droid(folder("", ".factory/sessions")),
		amp(dataFolder("amp/threads")), kimi(folder("KIMI_CODE_HOME", ".kimi-code")),
		openCode(dataFolder("opencode")), kilo(dataFolder("kilo")), goose(gooseFolder()), cline(folder("CLINE_DIR", ".cline")),
		piFamily("pi", filepath.Join(folder("PI_CODING_AGENT_DIR", ".pi/agent"), "sessions"), "pi", "pi-coding-agent"),
		piFamily("oh-my-pi", folder("", ".omp/agent/sessions"), "omp"),
		piFamily("auggie", folder("", ".augment/sessions-v2"), "auggie", "auggie-v2"),
		devin(devinFolder()), vibe(folder("VIBE_HOME", ".vibe")), antigravity(folder("", ".gemini/antigravity-cli")),
		cursor(cursorFolder(), folder("", ".grok/agent-host-daemon"), folder("", ".cursor-agents"), folder("", ".molten-glass")),
	}
}

// Installed lists the AI tools of this user, by Sidelong's names for them.
func Installed() []string {
	local, roaming := os.Getenv("LOCALAPPDATA"), os.Getenv("APPDATA")
	at := func(root string, path string) string {
		if root == "" {
			return ""
		}
		return filepath.Join(root, path)
	}
	h := home()
	known := []struct {
		name  string
		paths []string
	}{
		{"Claude Code", []string{at(folder("CLAUDE_CONFIG_DIR", ".claude"), "projects")}},
		{"Claude Desktop", []string{at(roaming, "Claude"), at(local, "AnthropicClaude"), at(h, ".config/Claude")}},
		{"Codex", []string{at(folder("CODEX_HOME", ".codex"), "sessions")}},
		{"Gemini CLI", []string{at(h, ".gemini/tmp")}},
		{"Copilot", []string{at(folder("COPILOT_HOME", ".copilot"), "session-state")}},
		{"Cursor", []string{at(roaming, "Cursor"), at(h, ".config/Cursor")}},
		{"OpenCode", []string{dataFolder("opencode")}},
		{"Grok Build", []string{at(folder("GROK_HOME", ".grok"), "sessions"), at(folder("GROK_HOME", ".grok"), "agent-host")}},
		{"Qwen Code", []string{at(h, ".qwen/projects")}},
		{"Amp", []string{dataFolder("amp")}},
		{"Droid", []string{at(h, ".factory/sessions")}},
		{"Goose", []string{gooseFolder()}},
		{"Kimi Code", []string{folder("KIMI_CODE_HOME", ".kimi-code")}},
		{"Kilo Code", []string{dataFolder("kilo")}},
		{"Cline", []string{at(folder("CLINE_DIR", ".cline"), "data")}},
		{"Pi", []string{folder("PI_CODING_AGENT_DIR", ".pi/agent")}},
		{"Oh My Pi", []string{at(h, ".omp/agent")}},
		{"Auggie", []string{at(h, ".augment/sessions-v2")}},
		{"Devin", []string{devinFolder()}},
		{"Mistral Vibe", []string{at(folder("VIBE_HOME", ".vibe"), "logs")}},
		{"Antigravity", []string{at(h, ".gemini/antigravity-cli")}},
		{"Multica", []string{at(h, ".multica")}},
		{"Orca", []string{at(roaming, "Orca"), at(roaming, "orca"), at(h, ".config/Orca"), at(h, ".config/orca"), at(h, ".orca")}},
	}
	found := []string{}
	for _, k := range known {
		if slices.ContainsFunc(k.paths, func(p string) bool { return p != "" && exists(p) }) {
			found = append(found, k.name)
		}
	}
	return found
}

// gemini: ~/.gemini/tmp/<project>/chats/session-*.jsonl. A message is written again when it changes.
func gemini(root string) reader {
	return reader{tool: "gemini-cli", commands: []string{"gemini"},
		files: func() []string {
			return walk(root, func(p string) bool {
				return filepath.Ext(p) == ".jsonl" && filepath.Base(filepath.Dir(p)) == "chats"
			})
		},
		read: func(file string) ([]transcript, bool) {
			head, tail, ok := ends(file, 64<<10, 512<<10)
			if !ok {
				return nil, false
			}
			t := transcript{}
			lines(head, func(o object) { t.id = first(t.id, o.str("sessionId")) }, `"sessionId"`)
			t.id = first(t.id, filepath.Base(file))
			project, _ := os.ReadFile(filepath.Join(filepath.Dir(filepath.Dir(file)), ".project_root"))
			t.cwd = strings.TrimSpace(string(project))
			lines(tail, func(o object) {
				at, text := o.time("timestamp"), words(o["content"])
				switch o.str("type") {
				case "user":
					t.prompt(text, at)
				case "gemini":
					t.reply(text, at)
					calls := o.objs("toolCalls")
					for _, c := range calls {
						t.toolFinished(c.str("id"), at)
						if s := c.str("status"); s != "success" && s != "error" && s != "cancelled" {
							t.toolStarted(c.str("id"), c.str("name"), c.obj("args"), at)
						}
					}
					// An answer without tool calls is the last one.
					if len(calls) == 0 && text != "" {
						t.endTurn(at)
					}
				}
			})
			return []transcript{t}, true
		}}
}

// qwen: ~/.qwen/projects/<escaped folder>/chats/*.jsonl.
func qwen(root string) reader {
	return reader{tool: "qwen-code", commands: []string{"qwen", "qwen-code", "qwen-aot"},
		files: func() []string {
			return walk(root, func(p string) bool {
				return filepath.Ext(p) == ".jsonl" && strings.Contains(filepath.ToSlash(p), "/chats/")
			})
		},
		read: func(file string) ([]transcript, bool) {
			_, tail, ok := ends(file, 0, 512<<10)
			if !ok {
				return nil, false
			}
			t := transcript{id: strings.TrimSuffix(filepath.Base(file), ".jsonl")}
			lines(tail, func(o object) {
				t.cwd = first(o.str("cwd"), t.cwd)
				at, parts, text := o.time("timestamp"), o.obj("message").objs("parts"), ""
				for _, p := range parts {
					if !p.boolean("thought") {
						text += p.str("text")
					}
				}
				switch o.str("type") {
				case "user":
					if text != "" {
						t.prompt(text, at)
					}
				case "tool_result":
					for _, p := range parts {
						t.toolFinished(p.obj("functionResponse").str("id"), at)
					}
				case "assistant":
					t.reply(text, at)
					calls := false
					for _, p := range parts {
						if c := p.obj("functionCall"); c != nil {
							calls = true
							t.toolStarted(c.str("id"), c.str("name"), c.obj("args"), at)
						}
					}
					if !calls && text != "" {
						t.endTurn(at)
					}
				}
			})
			return []transcript{t}, true
		}}
}

// droid: ~/.factory/sessions/<escaped folder>/<session>.jsonl.
func droid(root string) reader {
	return reader{tool: "droid", commands: []string{"droid"},
		files: func() []string { return walk(root, hasExt(".jsonl")) },
		read: func(file string) ([]transcript, bool) {
			head, tail, ok := ends(file, 64<<10, 256<<10)
			if !ok {
				return nil, false
			}
			t := transcript{id: strings.TrimSuffix(filepath.Base(file), ".jsonl")}
			lines(head, func(o object) { t.cwd, t.title = first(o.str("cwd"), t.cwd), o.str("title") }, `"session_start"`)
			lines(tail, func(o object) {
				m, at := o.obj("message"), o.time("timestamp")
				if m == nil {
					return
				}
				text, calls := words(m["content"]), false
				for _, b := range m.objs("content") {
					switch b.str("type") {
					case "tool_result":
						if m.str("role") != "assistant" {
							t.toolFinished(b.str("tool_use_id"), at)
						}
					case "tool_use":
						calls = calls || m.str("role") == "assistant"
					}
				}
				if m.str("role") != "assistant" {
					if text != "" && !strings.HasPrefix(text, "<") {
						t.prompt(text, at)
					}
					return
				}
				t.reply(text, at)
				for _, b := range m.objs("content") {
					if b.str("type") == "tool_use" {
						t.toolStarted(b.str("id"), b.str("name"), b.obj("input"), at)
					}
				}
				if !calls && text != "" {
					t.endTurn(at)
				}
			}, `"message"`)
			return []transcript{t}, true
		}}
}

// amp: ~/.local/share/amp/threads/*.json.
func amp(root string) reader {
	return reader{tool: "amp", commands: []string{"amp"},
		files: func() []string { return walk(root, hasExt(".json")) },
		read: func(file string) ([]transcript, bool) {
			thread := readObject(file)
			if thread == nil {
				return nil, false // it's being written
			}
			t := transcript{id: first(thread.str("id"), filepath.Base(file)), title: thread.str("title")}
			if trees := thread.obj("env").obj("initial").objs("trees"); len(trees) > 0 {
				t.cwd = uriPath(trees[0].str("uri"))
			}
			all := thread.objs("messages")
			for _, m := range all[max(0, len(all)-10):] {
				text, at := words(m["content"]), m.time("timestamp")
				if at.IsZero() {
					at = m.obj("usage").time("timestamp")
				}
				if m.str("role") != "assistant" {
					if text != "" {
						t.prompt(text, at)
					}
					continue
				}
				t.reply(text, at)
				switch m.obj("state").str("stopReason") {
				case "tool_use":
					t.turnOver = &no
				case "":
				default:
					t.endTurn(at)
				}
			}
			return []transcript{t}, true
		}}
}

// kimi: ~/.kimi-code/sessions/<folder>/<session>/agents/main/wire.jsonl and state.json. Older versions don't log the end of
// a turn; then a session counts as running while its log grows.
func kimi(root string) reader {
	wire := turnLog{markers: []string{`"turn.prompt"`, `"turn.ended"`}, begins: func(o object) bool { return o.str("type") == "turn.prompt" },
		ends: func(o object) bool { return o.str("type") == "turn.ended" }}
	session := func(file string) string { return filepath.Dir(filepath.Dir(filepath.Dir(file))) }
	// The title comes from the service, after the log's last line.
	state := func(file string) []string { return []string{filepath.Join(session(file), "state.json")} }
	return reader{tool: "kimi-code", commands: []string{"kimi", "kimi-code"}, companions: state,
		files: func() []string {
			return walk(filepath.Join(root, "sessions"), func(p string) bool {
				return filepath.Base(p) == "wire.jsonl" && filepath.Base(filepath.Dir(p)) == "main"
			})
		},
		read: func(file string) ([]transcript, bool) {
			before, tail, _, ok := wire.end(file)
			if !ok {
				return nil, false
			}
			state, ok := about(state(file)[0])
			if !ok {
				return nil, false
			}
			t := transcript{id: filepath.Base(session(file)), cwd: first(state.str("workDir"), state.str("cwd")), title: state.str("title")}
			logsEnds := false
			read := func(o object) {
				at := o.time("time")
				switch kind := o.str("type"); {
				case kind == "turn.prompt" || kind == "turn.steer":
					t.prompt(words(o["input"]), at)
					logsEnds = logsEnds || o["turnId"] != nil
				case kind == "turn.ended":
					logsEnds = true
					switch o.str("reason") {
					case "failed":
						t.fail(o.obj("error").str("message"), at)
					case "cancelled":
						t.stop(at)
					default:
						t.endTurn(at)
					}
				case kind == "turn.cancel" && o.str("target") != "queued":
					t.stop(at)
				case kind == "interaction.request" && o.str("kind") == "approval":
					request := o.obj("request")
					// What it shows the user: a command, a path, an address, or for other tools' own calls all of their input.
					input := request.obj("display")
					if input == nil {
						input = request.obj("input")
					} else if detail := input.obj("detail"); detail != nil {
						input = detail
					}
					t.ask(o.str("id"), approval, callSummary(first(request.str("toolName"), "tool"), input), at)
				case kind == "interaction.request" && o.str("kind") == "question":
					t.askQuestion(o.str("id"), o.obj("request"), at)
				case kind == "interaction.resolved":
					t.answered(o.str("id"), at)
				default:
					t.touch(at)
				}
			}
			for _, o := range before {
				read(o)
			}
			lines(tail, read)
			if !logsEnds {
				t.turnOver = nil
			}
			return []transcript{t}, true
		}}
}

func gooseFolder() string {
	if app := os.Getenv("APPDATA"); app != "" {
		return filepath.Join(app, "Block", "goose", "data", "sessions")
	}
	return dataFolder("goose/sessions")
}

// goose: ~/.local/share/goose/sessions/sessions.db.
func goose(root string) reader {
	return reader{tool: "goose", commands: []string{"goose", "goosed"}, companions: writeAheadLog,
		files: glob(root, "sessions.db"),
		read: func(file string) (found []transcript, ok bool) {
			db := openDatabase(file)
			if db == nil {
				return nil, false
			}
			defer db.close()
			all := db.query("SELECT * FROM sessions ORDER BY updated_at DESC LIMIT 60")
			// Those that it delegated something to are part of another one. Older versions don't have them.
			all = slices.DeleteFunc(all, func(s object) bool { return s.str("session_type") == "sub_agent" })
			for _, s := range all[:min(20, len(all))] {
				t := transcript{id: s.str("id"), cwd: s.str("working_dir"), title: first(s.str("description"), s.str("name"))}
				messages := db.query(`SELECT role, content_json, created_timestamp FROM messages WHERE session_id = ?
					ORDER BY created_timestamp DESC, id DESC LIMIT 10`, t.id)
				for i := len(messages) - 1; i >= 0; i-- {
					m := messages[i]
					var content any
					json.Unmarshal([]byte(m.str("content_json")), &content)
					text, at := words(content), m.time("created_timestamp")
					calls, results := false, false
					if m.str("role") == "assistant" {
						t.reply(text, at)
					}
					for _, b := range objects(content) {
						switch b.str("type") {
						case "toolRequest":
							if m.str("role") == "assistant" {
								value := b.obj("toolCall").obj("value")
								name := value.str("name")
								if i := strings.LastIndex(name, "__"); i >= 0 {
									name = name[i+2:]
								}
								calls = true
								t.toolStarted(b.str("id"), name, value.obj("arguments"), at)
							}
						case "toolResponse":
							results = true
							t.toolFinished(b.str("id"), at)
						}
					}
					if m.str("role") == "assistant" {
						if !calls && text != "" {
							t.endTurn(at)
						}
					} else if !results {
						t.prompt(text, at)
					}
				}
				found = append(found, t)
			}
			return found, !db.failed
		}}
}
