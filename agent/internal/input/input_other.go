//go:build !linux && !windows

package input

import "errors"

// The agent only runs on Linux and Windows. This lets the tests run on a Mac too.

func fingerprint() string { return "" }

func list() []Device { return nil }

func open(string) (channel, error) { return nil, errors.ErrUnsupported }

func openReceiver(Device) ([]channel, error) { return nil, errors.ErrUnsupported }

func watchKeys(_ *Watcher, _ map[string]bool, _ func(string), stop <-chan struct{}) { <-stop }
