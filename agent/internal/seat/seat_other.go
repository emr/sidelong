//go:build !windows

package seat

func look() (isHere, isTaken bool) { return true, false }
