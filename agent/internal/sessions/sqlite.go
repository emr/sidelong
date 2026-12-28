package sessions

import (
	"database/sql"
	"errors"
	"net/url"
	"path/filepath"
	"strings"
	"time"

	"modernc.org/sqlite"
)

func writeAheadLog(file string) []string { return []string{file + "-wal"} }

// sqliteFile is another program's SQLite database, opened read-only. As in Sidelong's Core/SQLiteFile.swift.
type sqliteFile struct {
	db *sql.DB
	// A query failed for another reason than the database's shape, e.g. because it was locked: what's missing may well be there.
	failed bool
}

// openDatabase opens another program's database read-only. Without a write-ahead log nobody has it open, and reading it as
// a plain file then keeps SQLite from wanting to create one. nil when it can't.
func openDatabase(file string) *sqliteFile {
	path := (&url.URL{Path: filepath.ToSlash(file)}).EscapedPath()
	if filepath.VolumeName(file) != "" {
		path = "/" + path
	}
	mode := "?mode=ro&_pragma=busy_timeout(500)"
	if !exists(file + "-wal") {
		mode += "&immutable=1"
	}
	db, err := sql.Open("sqlite", "file://"+path+mode)
	if err != nil {
		return nil
	}
	return &sqliteFile{db: db}
}

func (f *sqliteFile) close() { f.db.Close() }

// query returns the rows by column name; none when it fails, e.g. because the database has another shape or is locked.
func (f *sqliteFile) query(text string, values ...any) []object {
	rows, err := f.db.Query(text, values...)
	if err != nil {
		f.note(err)
		return nil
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
			f.failed = true
			return nil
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
		f.note(err)
		return nil
	}
	return out
}

func (f *sqliteFile) note(err error) {
	var problem *sqlite.Error
	if !errors.As(err, &problem) || problem.Code()&0xff != 1 { // SQLITE_ERROR
		f.failed = true
	}
}

// among is the end of a condition for these sessions, "IN (?,?)", with their ids. There has to be one.
func among(all []transcript) (text string, ids []any) {
	for _, t := range all {
		ids = append(ids, t.id)
	}
	return "IN (?" + strings.Repeat(",?", len(ids)-1) + ")", ids
}
