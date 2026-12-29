package sessions

import "maps"

// lastAnswers is what a tool's database said last about its sessions, by their ids, for the moments when it can't be read. Otherwise a
// session would change its title or its process for one look. As in Sidelong's Core/Agents/Sources/LastAnswers.swift.
type lastAnswers[T any] struct{ known map[string]T }

// filled is `found` with what's known of the others if it isn't complete.
func (l *lastAnswers[T]) filled(found map[string]T, isComplete bool) map[string]T {
	if !isComplete {
		for id, answer := range l.known {
			if _, ok := found[id]; !ok {
				found[id] = answer
			}
		}
	}
	l.known = maps.Clone(found)
	return found
}
