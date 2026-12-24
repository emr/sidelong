//go:build !linux && !windows

package monitor

import "errors"

// The agent only runs on Linux and Windows. This lets the tests run on a Mac too.

func List() []Monitor { return nil }

func getVCP(string, byte) (int, error) { return 0, errors.ErrUnsupported }

func setVCP(string, byte, int) error { return errors.ErrUnsupported }

func sendPacket(string, []byte) error { return errors.ErrUnsupported }
