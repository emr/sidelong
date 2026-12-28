package seat

import "testing"

func TestLook(t *testing.T) {
	if isHere, isTaken := Look(); isHere == isTaken && isHere {
		t.Fatal("the one on the screen never rests")
	}
	defer screen.drop()
	defer background.drop()
	other := sign{name: background.name}
	screen.drop()
	background.drop()
	if background.isUp() || !background.hold() || !background.hold() || !background.isUp() || other.hold() {
		t.Fatal("only one can hold a sign")
	}
	background.drop()
	if background.isUp() || !other.hold() {
		t.Fatal("it stayed")
	}
	other.drop()
}
