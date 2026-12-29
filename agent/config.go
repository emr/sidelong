package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/emr/sidelong/agent/internal/link"
)

// config is what the agent remembers, in a file that only this user can read. If it's installed for all accounts of a Windows computer,
// they share one, because the computer has one place in the workspace.
type config struct {
	Private []byte `json:"private"`
	Public  []byte `json:"public"`
	// The Mac it's paired with; nil before that.
	Mac *pairedMac `json:"mac,omitempty"`
	// Listens: the Mac's firewall lets nothing in, so it connects to this computer.
	Listens bool `json:"listens,omitempty"`
	// Rules are the Mac's last ones, for when it's asleep.
	Rules rules `json:"rules"`
}

type pairedMac struct {
	Key     []byte `json:"key"`
	Name    string `json:"name"`
	Address string `json:"address"` // where it was last
}

var configMu sync.Mutex

func configFile() string {
	if folder := sharedFolder(); folder != "" {
		return filepath.Join(folder, "agent.json")
	}
	return inFolder("agent.json")
}

func inFolder(name string) string {
	dir, err := os.UserConfigDir()
	if err != nil {
		dir = "."
	}
	return filepath.Join(dir, "sidelong-agent", name)
}

// logFile keeps the last few thousand lines that the agent logged. In the background on Windows nobody else does.
type logFile struct {
	path string
	most int64
	file *os.File
	size int64
}

func (l *logFile) Write(line []byte) (int, error) {
	if l.file != nil && l.size > l.most {
		l.file.Close()
		l.file = nil
		os.Rename(l.path, l.path+".old")
	}
	if l.file == nil {
		os.MkdirAll(filepath.Dir(l.path), 0o700)
		f, err := os.OpenFile(l.path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
		if err != nil {
			return 0, err
		}
		l.file, l.size = f, 0
		if i, err := f.Stat(); err == nil {
			l.size = i.Size()
		}
	}
	n, err := l.file.Write(line)
	l.size += int64(n)
	return n, err
}

// loadConfig reads the file, or starts one with a new key.
func loadConfig() (*config, error) {
	var data []byte
	err := patiently(func() (err error) {
		data, err = os.ReadFile(configFile())
		return err
	})
	if errors.Is(err, os.ErrNotExist) {
		key, err := link.NewKey()
		if err != nil {
			return nil, err
		}
		c := &config{Private: key.Private, Public: key.Public}
		return c, c.save()
	}
	if err != nil {
		return nil, err
	}
	c := &config{}
	if err := json.Unmarshal(data, c); err != nil {
		return nil, fmt.Errorf("can't read %s (delete it to start over): %w", configFile(), err)
	}
	return c, nil
}

func (c *config) save() error {
	configMu.Lock()
	defer configMu.Unlock()
	data, err := json.MarshalIndent(c, "", "  ")
	if err != nil {
		return err
	}
	file := configFile()
	if sharedFolder() == "" {
		if err := os.MkdirAll(filepath.Dir(file), 0o700); err != nil {
			return err
		}
	} else if _, err := os.Stat(filepath.Dir(file)); err != nil {
		// Only the installer makes that one, with the rights that all accounts need.
		return fmt.Errorf("%w: install the agent again", err)
	}
	// Under a name of its own, because the agents of several accounts can save at once.
	f, err := os.CreateTemp(filepath.Dir(file), "agent.json.*.new")
	if err != nil {
		return err
	}
	_, err = f.Write(data)
	if closed := f.Close(); err == nil {
		err = closed
	}
	if err == nil {
		err = patiently(func() error { return os.Rename(f.Name(), file) })
	}
	if err != nil {
		os.Remove(f.Name())
	}
	return err
}

// patiently tries a few times: Windows doesn't let one agent read or replace the file while another account's replaces it. It may even
// say that there's none.
func patiently(do func() error) (err error) {
	for range 10 {
		if err = do(); err == nil {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	return err
}

func (c *config) key() link.Key { return link.Key{Private: c.Private, Public: c.Public} }
