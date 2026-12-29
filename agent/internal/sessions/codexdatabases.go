package sessions

import (
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

// codexDatabases: Codex's databases have a number: "state_5.sqlite". It goes up when their shape changes. The newest one comes
// first. The user can keep them in another folder, with a setting or an environment variable, and the logs in one of their own.
func codexDatabases(root, name string) (found []string) {
	settings := codexSettings(root)
	folders := []string{first(settings["sqlite_home"], os.Getenv("CODEX_SQLITE_HOME"), root)}
	if logs := settings["log_dir"]; name == "logs" && logs != "" {
		folders = append(folders, logs)
	}
	number := func(file string) int {
		n, err := strconv.Atoi(strings.TrimSuffix(strings.TrimPrefix(filepath.Base(file), name+"_"), ".sqlite"))
		if err != nil {
			return -1
		}
		return n
	}
	for _, folder := range folders {
		if rest, ok := strings.CutPrefix(folder, "~"); ok {
			folder = filepath.Join(home(), rest)
		} else if !filepath.IsAbs(folder) {
			folder = filepath.Join(root, folder)
		}
		files, _ := filepath.Glob(filepath.Join(folder, name+"_*.sqlite"))
		found = append(found, files...)
	}
	found = slices.DeleteFunc(found, func(file string) bool { return number(file) < 0 })
	slices.SortStableFunc(found, func(a, b string) int { return number(b) - number(a) })
	return found
}

var codexSetting = regexp.MustCompile(`^\s*(\w+)\s*=\s*(?:"([^"]+)"|'([^']+)')`)

// codexSettings are those with a text in config.toml, before its tables.
func codexSettings(root string) map[string]string {
	text, _ := os.ReadFile(filepath.Join(root, "config.toml"))
	found := map[string]string{}
	for line := range strings.Lines(string(text)) {
		if strings.HasPrefix(strings.TrimSpace(line), "[") {
			break
		}
		if hit := codexSetting.FindStringSubmatch(line); hit != nil {
			found[hit[1]] = first(strings.ReplaceAll(hit[2], `\\`, `\`), hit[3])
		}
	}
	return found
}

// codexRunners adds the process that wrote each session's latest log line, and when. Older versions don't log that. The one
// inside an app can be of another version than the one in the terminal, with a database of its own. While a database can't be
// read, what it said last stays.
func codexRunners(root string, all []transcript, last *lastAnswers[owner]) {
	if len(all) == 0 {
		return
	}
	found, isComplete := map[string]owner{}, true
	for _, file := range codexDatabases(root, "logs") {
		db := openDatabase(file)
		if db == nil {
			isComplete = false
			continue
		}
		addRunners(db, all, found)
		isComplete = isComplete && !db.failed
		db.close()
	}
	if last != nil {
		found = last.filled(found, isComplete)
	}
	for i := range all {
		if runner, ok := found[all[i].id]; ok {
			all[i].runner = runner
		}
	}
}

func addRunners(db *sqliteFile, all []transcript, found map[string]owner) {
	for _, t := range all {
		rows := db.query("SELECT process_uuid AS process, ts FROM logs WHERE thread_id = ? ORDER BY ts DESC, ts_nanos DESC, id DESC LIMIT 1", t.id)
		if db.failed {
			return
		}
		if len(rows) == 0 {
			continue
		}
		// "pid:4711:<a random id>"
		if parts := strings.Split(rows[0].str("process"), ":"); len(parts) == 3 {
			pid, err := strconv.ParseInt(parts[1], 10, 32)
			if at := rows[0].time("ts"); err == nil && at.After(found[t.id].since) {
				found[t.id] = owner{int32(pid), at}
			}
		}
	}
}
