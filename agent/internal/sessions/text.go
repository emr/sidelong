package sessions

import (
	"regexp"
	"strings"
	"unicode/utf8"
)

// clean makes one line of at most `most` characters.
func clean(s string, most int) string {
	var parts []string
	for _, l := range strings.FieldsFunc(s, func(r rune) bool { return r == '\n' || r == '\r' || r == 0x2028 || r == 0x2029 }) {
		if l = strings.TrimSpace(l); l != "" {
			parts = append(parts, l)
		}
	}
	s = strings.Join(parts, " ")
	if utf8.RuneCountInString(s) > most {
		return string([]rune(s)[:most-1]) + "…"
	}
	return s
}

var markdown = regexp.MustCompile("\\*\\*|`|(?m)^#{1,6} ")

func plain(s string, most int) string { return clean(markdown.ReplaceAllString(s, ""), most) }

// lastWords is the last paragraph of a reply on one line, "" when it has no words.
func lastWords(reply string) string { return plain(lastParagraph(reply), 300) }

// lastParagraph is where a question or the outcome usually is.
func lastParagraph(s string) string {
	last := ""
	for _, p := range strings.Split(s, "\n\n") {
		if strings.TrimSpace(p) != "" {
			last = p
		}
	}
	return last
}

// base is the last part of a path of any system.
func base(path string) string {
	path = strings.TrimRight(path, `/\`)
	return path[strings.LastIndexAny(path, `/\`)+1:]
}

// toolSummary is "Bash: Build the app" or "Edit: main.go". As in Sidelong's Core/AgentText.swift.
func toolSummary(name string, input object) string {
	short := name
	switch {
	case name == "AskUserQuestion":
		short = "Question"
	case name == "Agent" || name == "Task":
		short = "Subagent"
	case strings.HasPrefix(name, "mcp__"):
		short = name[strings.LastIndex(name, "__")+2:]
	}
	detail := ""
	switch name {
	case "Bash":
		detail = first(input.str("description"), input.str("command"))
	case "AskUserQuestion":
		if q := input.objs("questions"); len(q) > 0 {
			detail = q[0].str("question")
		}
	case "Read", "Edit", "Write", "NotebookEdit":
		detail = base(input.str("file_path"))
	default:
		for _, key := range []string{"description", "command", "file_path", "pattern", "url", "query", "prompt", "to"} {
			detail = first(detail, input.str(key))
		}
	}
	if detail == "" {
		return short
	}
	return short + ": " + clean(detail, 200)
}
