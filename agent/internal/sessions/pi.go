package sessions

import (
	"html"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

// piFamily: Pi and the tools made from it write the same files: <root>/<folder>/<time>_<session>.jsonl. Those of subagents
// are in folders further down.
func piFamily(tool, root string, commands ...string) reader {
	return reader{tool: tool, commands: commands,
		files: func() []string { hits, _ := filepath.Glob(filepath.Join(root, "*", "*.jsonl")); return hits },
		read: func(file string) ([]transcript, bool) {
			head, tail, ok := ends(file, 64<<10, 256<<10)
			if !ok {
				return nil, true
			}
			var header object
			title := ""
			lines(head, func(o object) {
				switch o.str("type") {
				case "session":
					if header == nil {
						header = o
					}
				case "title":
					title = o.str("title")
				}
			}, `"session"`, `"title"`)
			if header == nil {
				return nil, true
			}
			t := transcript{id: first(header.str("id"), filepath.Base(file)), cwd: header.str("cwd"), title: first(title, header.str("title"))}
			inside := map[string][]string{} // the calls that a call made; only that one has a result after a crash
			lines(tail, func(o object) {
				at, data := o.time("timestamp"), o.obj("data")
				switch o.str("type") + "/" + o.str("customType") {
				case "message/":
					message := o.obj("message")
					t.addPi(message, at)
					if message.str("role") == "toolResult" {
						for _, call := range inside[message.str("toolCallId")] {
							t.answered(call, at)
						}
					}
				case "session_info/":
					t.title = first(o.str("name"), t.title)
				case "custom/tool_approval_requested":
					call, text := data.str("toolCallId"), data.str("toolName")
					if parent := data.str("parentToolCallId"); parent != "" {
						inside[parent] = append(inside[parent], call)
					}
					if slices.ContainsFunc(t.pending, func(p pendingTool) bool { return p.id == call }) {
						text = ""
					}
					t.ask(call, approval, text, at)
				case "custom/tool_approval_resolved":
					t.answered(data.str("toolCallId"), at)
				case "custom/session_exit":
					if !t.isOver() {
						t.stop(at)
					}
				}
			})
			return []transcript{t}, true
		}}
}

var formField, formText, anyTag = regexp.MustCompile(`(?i)<(?:input|select|textarea|card)\b`), regexp.MustCompile(`(?is)<(legend|p|h[1-6])\b[^>]*>(.*?)</(?:legend|p|h[1-6])>`),
	regexp.MustCompile(`<[^>]*>`)

// formQuestion is the first question of an HTML form, which is what Oh My Pi's agents ask with: the title of a group, or what's
// right before the first field.
func formQuestion(form string) (found string) {
	if at := formField.FindStringIndex(form); at != nil {
		form = form[:at[0]]
	}
	isTitle := false
	for _, hit := range formText.FindAllStringSubmatch(form, -1) {
		if legend := strings.EqualFold(hit[1], "legend"); legend || !isTitle {
			found, isTitle = hit[2], legend
		}
	}
	return strings.Join(strings.Fields(html.UnescapeString(anyTag.ReplaceAllString(found, " "))), " ")
}

func (t *transcript) addPi(m object, at time.Time) {
	text := words(m["content"])
	switch m.str("role") {
	case "user":
		t.prompt(text, at)
	case "toolResult":
		t.toolFinished(m.str("toolCallId"), at)
	case "assistant":
		t.reply(text, at)
		switch m.str("stopReason") {
		case "error":
			t.fail(m.str("errorMessage"), at)
			return
		case "stop", "length":
			t.endTurn(at)
			return
		case "aborted":
			t.stop(at)
			return
		}
		t.turnOver = &no
		for _, call := range m.objs("content") {
			if call.str("type") != "toolCall" {
				continue
			}
			id, name, input := call.str("id"), call.str("name"), call.obj("arguments")
			t.toolStarted(id, name, input, at)
			switch name {
			case "ask", "ask-user", "ask_user", "ask_user_question", "question":
				t.ask(id, answer, first(formQuestion(input.str("html")), askedIn(input)), at)
			}
		}
	}
}
