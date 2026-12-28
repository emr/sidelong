package sessions

import (
	"bytes"
	"io"
	"os"
	"slices"
)

// turnLog reads the end of a tool's logs, and what the current turn began with, however long ago. That is looked for once; then
// only what's new is read, because logs grow at their end.
type turnLog struct {
	markers      []string // in every line that begins or ends a turn
	begins, ends func(object) bool
	known        map[string]knownTurn
}

type knownTurn struct {
	size, read int64
	lines      []object
}

// end returns the lines that say where a turn began or ended, from the start of the current one up to the file's last 256 KB,
// and those; all of it when it's small.
func (l *turnLog) end(file string) (before []object, tail []byte, isWhole, ok bool) {
	_, tail, from, ok := endsFrom(file, 0, 256<<10)
	if !ok {
		return nil, nil, false, false
	}
	size := from + int64(len(tail))
	log, isKnown := l.known[file]
	if !isKnown || log.size > size {
		log = knownTurn{read: from, lines: l.search(file, from)}
	}
	if log.read < from {
		if data, ok := part(file, log.read, from); ok {
			log.read, log.lines = from, l.current(append(slices.Clip(log.lines), l.turns(data)...))
		}
	}
	log.size = size
	if l.known == nil {
		l.known = map[string]knownTurn{}
	}
	l.known[file] = log
	return log.lines, tail, from == 0, true
}

// search goes from the end back, in ever larger pieces.
func (l *turnLog) search(file string, end int64) (found []object) {
	for piece := int64(1 << 20); end > 0 && piece <= 64<<20 && !slices.ContainsFunc(found, l.begins); piece *= 4 {
		from := max(0, end-piece)
		data, ok := part(file, from, end)
		if !ok {
			break
		}
		if from > 0 { // a line that's cut belongs to the next piece
			if start := bytes.IndexByte(data, '\n') + 1; start > 0 {
				data = data[start:]
			} else {
				data = nil
			}
		}
		found = l.current(append(l.turns(data), found...))
		end -= int64(len(data))
	}
	return found
}

func (l *turnLog) turns(data []byte) (found []object) {
	lines(data, func(o object) {
		if l.begins(o) || l.ends != nil && l.ends(o) {
			found = append(found, o)
		}
	}, l.markers...)
	return found
}

func (l *turnLog) current(found []object) []object {
	for i := len(found) - 1; i >= 0; i-- {
		if l.begins(found[i]) {
			return found[i:]
		}
	}
	return found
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
