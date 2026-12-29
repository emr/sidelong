// Package seat tells which account of this computer has the screen. On Windows several can be signed in at once, each with an agent of
// its own, but only the one on the screen sees the monitors, keyboards and mice. In the background, Windows goes on telling what was
// there when the account left the screen, and no key presses. Linux has one agent for all accounts, which sees everything.
package seat

// Look tells whether this agent's account is on the screen. If it isn't, `isTaken` says that another account's agent does the work: the
// one on the screen, or one of those in the background while there's none. Only one goroutine at a time may call it.
func Look() (isHere, isTaken bool) { return look() }
