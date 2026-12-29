package main

import (
	"os"
	"path/filepath"
	"strings"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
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

// isReplaced tells whether this agent is for one account, and there's one for all of them by now. install.ps1 leaves the other accounts'
// alone, because an administrator shouldn't delete by a path that somebody else can bend. Each one retires itself.
func isReplaced() bool {
	programs, err := windows.KnownFolderPath(windows.FOLDERID_ProgramFiles, 0)
	if err != nil || sharedFolder() != "" {
		return false
	}
	_, err = os.Stat(filepath.Join(programs, "Sidelong agent", "sidelong-agentw.exe"))
	return err == nil
}

// retire takes this agent out of its account's start, and forgets the Mac: if the agent for all accounts is removed one day, this one
// mustn't come back by itself.
func retire() {
	own, err := os.Executable()
	if err != nil {
		return
	}
	key, err := registry.OpenKey(registry.CURRENT_USER, `Software\Microsoft\Windows\CurrentVersion\Run`, registry.QUERY_VALUE|registry.SET_VALUE)
	if err != nil {
		return
	}
	defer key.Close()
	const name = "Sidelong agent"
	// Only the one that starts by itself, not one that somebody tries from another folder.
	if command, _, err := key.GetStringValue(name); err == nil && strings.Contains(strings.ToLower(command), strings.ToLower(own)) {
		key.DeleteValue(name)
		files, _ := filepath.Glob(inFolder("agent.json*")) // also one that it was just saving
		for _, file := range files {
			os.Remove(file)
		}
	}
}
