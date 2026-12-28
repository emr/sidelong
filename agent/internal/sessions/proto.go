package sessions

import (
	"encoding/binary"
	"time"
)

// message is a protocol buffer, read without its schema: some tools keep their sessions in these. What can't be read counts as
// missing. As in Sidelong's Core/ProtoMessage.swift.
type message struct {
	numbers map[int]uint64
	texts   map[int][]string
}

func parseMessage(data string) message {
	m, left := message{map[int]uint64{}, map[int][]string{}}, []byte(data)
	for len(left) > 0 {
		key, n := binary.Uvarint(left)
		if n <= 0 || key>>3 == 0 {
			return m
		}
		field := int(key >> 3)
		left = left[n:]
		switch key & 7 {
		case 0:
			value, n := binary.Uvarint(left)
			if n <= 0 {
				return m
			}
			m.numbers[field], left = value, left[n:]
		case 2:
			length, n := binary.Uvarint(left)
			if n <= 0 || length > uint64(len(left)-n) {
				return m
			}
			end := n + int(length)
			m.texts[field], left = append(m.texts[field], string(left[n:end])), left[end:]
		case 1:
			left = left[min(8, len(left)):]
		case 5:
			left = left[min(4, len(left)):]
		default:
			return m
		}
	}
	return m
}

func (m message) has(field int) bool {
	_, isNumber := m.numbers[field]
	return isNumber || m.texts[field] != nil
}
func (m message) number(field int) int64 { return int64(m.numbers[field]) }
func (m message) text(field int) string {
	if all := m.texts[field]; len(all) > 0 {
		return all[len(all)-1]
	}
	return ""
}

// in is the message in a field, an empty one when it's missing.
func (m message) in(field int) message { return parseMessage(m.text(field)) }

func (m message) millis(field int) time.Time { return parseTime(m.number(field)) }

// timestamp reads a google.protobuf.Timestamp.
func (m message) timestamp(field int) time.Time {
	at := m.in(field)
	if seconds := at.number(1); seconds > 0 && seconds < 1e11 {
		return time.Unix(seconds, at.number(2))
	}
	return time.Time{}
}
