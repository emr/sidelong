package seat

import (
	"errors"

	"golang.org/x/sys/windows"
)

// sign is a name that all accounts of this computer see while its agent runs and holds it.
type sign struct {
	name   *uint16
	handle windows.Handle // 0 when this agent doesn't hold it
}

var (
	screen     = sign{name: windows.StringToUTF16Ptr(`Global\Sidelong agent on the screen`)}
	background = sign{name: windows.StringToUTF16Ptr(`Global\Sidelong agent in the background`)}
	wasHere    = true
)

// hold is false when another agent has it.
func (s *sign) hold() bool {
	if s.handle != 0 {
		return true
	}
	h, err := windows.CreateMutex(nil, false, s.name)
	if err == nil {
		s.handle = h
	} else if h != 0 {
		windows.CloseHandle(h)
	}
	return err == nil
}

func (s *sign) drop() {
	if s.handle != 0 {
		windows.CloseHandle(s.handle)
		s.handle = 0
	}
}

func (s *sign) isUp() bool {
	h, err := windows.OpenMutex(windows.SYNCHRONIZE, false, s.name)
	if err == nil {
		windows.CloseHandle(h)
	}
	return err == nil || errors.Is(err, windows.ERROR_ACCESS_DENIED) // another account's
}

func look() (isHere, isTaken bool) {
	var own uint32
	const changing = 0xFFFFFFFF
	if now := windows.WTSGetActiveConsoleSessionId(); now != changing && windows.ProcessIdToSessionId(windows.GetCurrentProcessId(), &own) == nil {
		wasHere = own == now
	}
	if wasHere {
		background.drop()
		screen.hold()
		return true, false
	}
	screen.drop()
	if screen.isUp() {
		background.drop()
		return false, true
	}
	return false, !background.hold()
}
