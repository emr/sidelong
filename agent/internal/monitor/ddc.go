package monitor

import "errors"

// The DDC/CI packets, for where the agent talks to the I²C bus itself.

var errNoAnswer = errors.New("the monitor didn't answer")

func packet(payload ...byte) []byte { return packetFrom(0x51, payload...) }

func packetFrom(sender byte, payload ...byte) []byte {
	body := append([]byte{sender, 0x80 | byte(len(payload))}, payload...)
	sum := byte(0x6E)
	for _, b := range body {
		sum ^= b
	}
	return append(body, sum)
}

// lgPacket selects an input the way some LG monitors want it, which ignore the standard command: with a feature of LG's own,
// from another sender. The codes are LG's own too (Sidelong knows them).
func lgPacket(code int) []byte { return packetFrom(0x50, 0x03, 0xF4, byte(code>>8), byte(code)) }

// parseReply reads "6E 88 02 <result> <code> <type> <max, 2> <current, 2> <checksum>". It's checksummed, so a reply that
// comes back valid can be trusted.
func parseReply(r []byte, code byte) (int, error) {
	if len(r) < 11 {
		return 0, errNoAnswer
	}
	// Some LG monitors put the sender where the length (0x88) belongs, but count the length in the checksum.
	sum := byte(0x50 ^ 0x6E ^ 0x88)
	for _, b := range r[2:10] {
		sum ^= b
	}
	if r[0] != 0x6E || r[1] != 0x88 && r[1] != 0x51 || r[2] != 0x02 || r[3] != 0 || r[4] != code || sum != r[10] {
		return 0, errNoAnswer
	}
	return int(r[8])<<8 | int(r[9]), nil
}
