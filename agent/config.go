package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"

	"github.com/emr/sidelong/agent/internal/link"
)

// config is what the agent remembers, in a file that only this user can read.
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
	dir, err := os.UserConfigDir()
	if err != nil {
		dir = "."
	}
	return filepath.Join(dir, "sidelong-agent", "agent.json")
}

// loadConfig reads the file, or starts one with a new key.
func loadConfig() (*config, error) {
	data, err := os.ReadFile(configFile())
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
	if err := os.MkdirAll(filepath.Dir(file), 0o700); err != nil {
		return err
	}
	if err := os.WriteFile(file+".new", data, 0o600); err != nil {
		return err
	}
	return os.Rename(file+".new", file)
}

func (c *config) key() link.Key { return link.Key{Private: c.Private, Public: c.Public} }
