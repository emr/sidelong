package main

import (
	"os"
	"path/filepath"
	"strings"

	"golang.org/x/sys/windows"
)

// sharedFolder is where an agent that's installed for all accounts keeps its config; "" for one that's installed for this account alone.
// It goes by where this program is, which only an administrator can change: anyone can make a folder in ProgramData.
func sharedFolder() string {
	programs, err := windows.KnownFolderPath(windows.FOLDERID_ProgramFiles, 0)
	own, err2 := os.Executable()
	data, err3 := windows.KnownFolderPath(windows.FOLDERID_ProgramData, 0)
	if err != nil || err2 != nil || err3 != nil || !strings.HasPrefix(strings.ToLower(own), strings.ToLower(programs)+`\`) {
		return ""
	}
	return filepath.Join(data, "sidelong-agent")
}
