package sessions

import (
	"database/sql"
	"errors"
	"net/url"
	"path/filepath"
	"time"

	"modernc.org/sqlite"
)

func writeAheadLog(file string) []string { return []string{file + "-wal"} }

// query returns a database's rows by column name; nil and false when it can't be read, e.g. because it's locked. One of another
// shape has none.
func query(db *sql.DB, text string, values ...any) ([]object, bool) {
	isShape := func(err error) bool {
		var problem *sqlite.Error
		return errors.As(err, &problem) && problem.Code()&0xff == 1 // SQLITE_ERROR
	}
	rows, err := db.Query(text, values...)
	if err != nil {
		return nil, isShape(err)
	}
	defer rows.Close()
	names, _ := rows.Columns()
	var out []object
	for rows.Next() {
		cells, into := make([]any, len(names)), make([]any, len(names))
		for i := range cells {
			into[i] = &cells[i]
		}
		if rows.Scan(into...) != nil {
			return nil, false
		}
		o := object{}
		for i, name := range names {
			if b, ok := cells[i].([]byte); ok { // some tools keep JSON text in blobs
				cells[i] = string(b)
			}
			if at, ok := cells[i].(time.Time); ok {
				cells[i] = at.Format(time.RFC3339Nano)
			}
			o[name] = cells[i]
		}
		out = append(out, o)
	}
	if err := rows.Err(); err != nil {
		return nil, isShape(err)
	}
	return out, true
}

// openDatabase opens another program's database read-only. Without a write-ahead log nobody has it open, and reading it as
// a plain file then keeps SQLite from wanting to create one.
func openDatabase(file string) (*sql.DB, error) {
	path := (&url.URL{Path: filepath.ToSlash(file)}).EscapedPath()
	if filepath.VolumeName(file) != "" {
		path = "/" + path
	}
	mode := "?mode=ro&_pragma=busy_timeout(500)"
	if !exists(file + "-wal") {
		mode += "&immutable=1"
	}
	return sql.Open("sqlite", "file://"+path+mode)
}
