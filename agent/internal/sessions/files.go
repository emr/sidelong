package sessions

import (
	"net/url"
	"os"
	"path/filepath"
	"strings"
)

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

func hasExt(ext string) func(string) bool {
	return func(p string) bool { return filepath.Ext(p) == ext }
}
func hasName(name string) func(string) bool {
	return func(p string) bool { return filepath.Base(p) == name }
}

// glob lists the files whose path has this pattern, for reader.files.
func glob(parts ...string) func() []string {
	return func() []string { hits, _ := filepath.Glob(filepath.Join(parts...)); return hits }
}
