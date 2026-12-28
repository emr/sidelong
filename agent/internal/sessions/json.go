package sessions

import (
	"bytes"
	"encoding/json"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// object is JSON whose shape other programs decide, read leniently. As in Sidelong's Core/JSON.swift.
type object map[string]any

func (o object) str(key string) string    { s, _ := o[key].(string); return s }
func (o object) obj(key string) object    { m, _ := o[key].(map[string]any); return m }
func (o object) boolean(key string) bool  { b, _ := o[key].(bool); return b }
func (o object) objs(key string) []object { return objects(o[key]) }

// whole is a whole number, such as an id; 0 when it's none or too large.
func (o object) whole(key string) int32 {
	switch n := o[key].(type) {
	case float64:
		if n == float64(int32(n)) {
			return int32(n)
		}
	case int64:
		if n == int64(int32(n)) {
			return int32(n)
		}
	}
	return 0
}
func (o object) time(key string) time.Time { return parseTime(o[key]) }

func objects(v any) (out []object) {
	all, _ := v.([]any)
	for _, x := range all {
		if m, ok := x.(map[string]any); ok {
			out = append(out, m)
		}
	}
	return out
}

func first(all ...string) string {
	for _, s := range all {
		if s != "" {
			return s
		}
	}
	return ""
}

func parseObject(data []byte) object {
	var o object
	if json.Unmarshal(data, &o) != nil {
		return nil
	}
	return o
}

func readObject(path string) object {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	return parseObject(data)
}

// lines calls body for every object line of JSON Lines. With markers, only lines containing one of them are decoded.
func lines(data []byte, body func(object), markers ...string) {
	for len(data) > 0 {
		var line []byte
		line, data, _ = bytes.Cut(data, []byte{'\n'})
		wanted := len(markers) == 0
		for _, m := range markers {
			wanted = wanted || bytes.Contains(line, []byte(m))
		}
		if len(line) > 0 && wanted {
			if o := parseObject(line); o != nil {
				body(o)
			}
		}
	}
}

// ends returns the first `head` and last `tail` bytes of a file, cut to whole lines; all of it when it's small.
func ends(path string, head, tail int64) (start, end []byte, ok bool) {
	f, err := os.Open(path)
	if err != nil {
		return nil, nil, false
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, nil, false
	}
	size := info.Size()
	if size <= head+tail {
		all, err := io.ReadAll(f)
		return all, all, err == nil
	}
	start, end = make([]byte, head), make([]byte, tail)
	if _, err := f.ReadAt(start, 0); err != nil {
		return nil, nil, false
	}
	n, err := f.ReadAt(end, size-tail)
	if err != nil && err != io.EOF {
		return nil, nil, false
	}
	end = end[:n]
	start = start[:max(bytes.LastIndexByte(start, '\n'), 0)]
	_, end, _ = bytes.Cut(end, []byte{'\n'})
	if len(end) == 0 && tail < 16<<20 { // the last line can be longer than that, for example with a picture in it
		return ends(path, head, tail*4)
	}
	return start, end, true
}

// turn returns the last `size` bytes of a log, cut to whole lines, and if no turn begins in them, the last line before in which
// one does.
func turn(path string, size int64, begins func(object) bool, markers ...string) (start object, tail []byte, ok bool) {
	_, tail, ok = ends(path, 0, size)
	find := func(data []byte) (last object) {
		lines(data, func(o object) {
			if begins(o) {
				last = o
			}
		}, markers...)
		return last
	}
	if !ok || find(tail) != nil {
		return nil, tail, ok
	}
	for _, more := range []int64{1 << 20, 4 << 20, 16 << 20} {
		if _, data, _ := ends(path, 0, more); start == nil {
			start = find(data)
		}
	}
	return start, tail, true
}

// parseTime reads ISO 8601 text (without a zone it's UTC), or seconds or milliseconds since 1970.
func parseTime(v any) time.Time {
	switch v := v.(type) {
	case string:
		for _, layout := range []string{time.RFC3339Nano, "2006-01-02T15:04:05.999999999Z0700", "2006-01-02T15:04:05.999999999",
			"2006-01-02 15:04:05.999999999Z07:00", "2006-01-02 15:04:05.999999999"} {
			if t, err := time.Parse(layout, v); err == nil {
				return t
			}
		}
		if n, err := strconv.ParseFloat(v, 64); err == nil {
			return parseTime(n)
		}
	case int64:
		return parseTime(float64(v))
	case float64:
		if v > 1e11 {
			v /= 1000
		}
		if v > 0 && v < 1e11 {
			return time.UnixMilli(int64(v * 1000))
		}
	}
	return time.Time{}
}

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

func home() string { h, _ := os.UserHomeDir(); return h }

// folder is where a tool keeps its files: the folder its environment variable names, else `path` in the home folder.
func folder(variable, path string) string {
	if set := os.Getenv(variable); variable != "" && set != "" {
		return set
	}
	return filepath.Join(home(), filepath.FromSlash(path))
}
func dataFolder(name string) string {
	return filepath.Join(folder("XDG_DATA_HOME", ".local/share"), filepath.FromSlash(name))
}

// walk lists the files below a folder that `include` accepts.
func walk(root string, include func(path string) bool) (found []string) {
	filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err == nil && !d.IsDir() && include(path) {
			found = append(found, path)
		}
		return nil
	})
	return found
}

// uriPath: "file:///home/me/a%20b/" is /home/me/a b, and "file:///c:/work" is c:\work.
func uriPath(text string) string {
	u, err := url.Parse(text)
	if err != nil {
		return ""
	}
	if path := strings.TrimSuffix(u.Path, "/"); path != "" && !strings.HasSuffix(path, ":") {
		u.Path = path
	}
	if len(u.Path) > 2 && u.Path[2] == ':' {
		return filepath.FromSlash(u.Path[1:])
	}
	return u.Path
}

func exists(path string) bool { _, err := os.Stat(path); return err == nil }
