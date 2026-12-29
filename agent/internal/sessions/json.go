package sessions

import (
	"bytes"
	"encoding/json"
	"io"
	"os"
	"strconv"
	"time"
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
	start, end, _, ok = endsFrom(path, head, tail)
	return start, end, ok
}

// endsFrom also says where the end begins.
func endsFrom(path string, head, tail int64) (start, end []byte, from int64, ok bool) {
	f, err := os.Open(path)
	if err != nil {
		return nil, nil, 0, false
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, nil, 0, false
	}
	size := info.Size()
	if size <= head+tail {
		all, err := io.ReadAll(f)
		return all, all, 0, err == nil
	}
	start, end = make([]byte, head), make([]byte, tail)
	if _, err := f.ReadAt(start, 0); err != nil {
		return nil, nil, 0, false
	}
	n, err := f.ReadAt(end, size-tail)
	if err != nil && err != io.EOF {
		return nil, nil, 0, false
	}
	end = end[:n]
	start = start[:max(bytes.LastIndexByte(start, '\n'), 0)]
	_, end, _ = bytes.Cut(end, []byte{'\n'})
	if len(end) == 0 && tail < 16<<20 { // the last line can be longer than that, for example with a picture in it
		return endsFrom(path, head, tail*4)
	}
	return start, end, size - tail + int64(n-len(end)), true
}

// growingFile goes on reading a file that grows by whole lines, such as a log, where it stopped. As in Sidelong's Core/JSON.swift.
type growingFile struct {
	end  int64  // of the last whole line that was read
	mark []byte // the bytes before that: with others there it's another file
}

// note says that these lines were read, from `start` on.
func (g *growingFile) note(lines []byte, start int64) {
	if n := bytes.LastIndexByte(lines, '\n') + 1; n > 0 {
		g.end, g.mark = start+int64(n), bytes.Clone(lines[max(0, n-64):n])
	}
}

// more is what's new in it. It's false when nothing was read before, or another file has taken its place.
func (g *growingFile) more(path string) ([]byte, bool) {
	f, err := os.Open(path)
	if g.end == 0 || err != nil {
		return nil, false
	}
	defer f.Close()
	from := g.end - int64(len(g.mark))
	if _, err := f.Seek(from, io.SeekStart); err != nil {
		return nil, false
	}
	data, err := io.ReadAll(f)
	if err != nil || !bytes.HasPrefix(data, g.mark) {
		return nil, false
	}
	added := data[len(g.mark):]
	g.note(data, from)
	return added, true
}

// about is what a file next to a transcript says: nothing when there's none. ok is false while it's being written.
func about(path string) (o object, ok bool) {
	o = readObject(path)
	return o, o != nil || !exists(path)
}

func part(file string, from, to int64) ([]byte, bool) {
	f, err := os.Open(file)
	if err != nil {
		return nil, false
	}
	defer f.Close()
	data := make([]byte, to-from)
	n, err := f.ReadAt(data, from)
	return data[:n], err == nil || err == io.EOF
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
