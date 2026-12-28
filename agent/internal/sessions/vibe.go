package sessions

import (
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// vibe: ~/.vibe/logs/session/unified/<session>/listing-summary.json has its state, journal/*.jsonl what happens. While a
// session is open, active/<session>.lock.json tells its process.
func vibe(root string) reader {
	logs := filepath.Join(root, "logs", "session")
	// The journal's newest two parts: a turn can go on in a second one.
	journal := func(file string) []string {
		parts, _ := filepath.Glob(filepath.Join(filepath.Dir(file), "journal", "*.jsonl")) // sorted
		return parts[max(0, len(parts)-2):]
	}
	turns := turnLog{markers: []string{`"role":"user"`}, begins: isVibePrompt}
	return reader{tool: "mistral-vibe", companions: journal, tellsProcess: true,
		files: func() []string {
			hits, _ := filepath.Glob(filepath.Join(logs, "unified", "*", "listing-summary.json"))
			return hits
		},
		read: func(file string) ([]transcript, bool) {
			entry := readObject(file).obj("entry")
			session, metadata := entry.obj("session"), entry.obj("metadata")
			if session == nil || metadata == nil {
				return nil, false // it's being written
			}
			// Those that another session started are part of it.
			if metadata.str("parent_session_id") != "" {
				return nil, true
			}
			t := transcript{id: session.str("id"), cwd: metadata.str("cwd"), title: first(session.str("title"), session.str("preview"))}
			if t.id == "" || strings.ContainsAny(t.id, `/\`) { // it's the name of a file as well
				t.id = filepath.Base(filepath.Dir(file))
			}
			lastTurn := ""
			for _, part := range journal(file) {
				before, tail, isWhole, ok := turns.end(part)
				if !ok {
					continue
				}
				read := func(o object) {
					t.addVibe(o)
					for _, d := range o.obj("payload").objs("delta") {
						lastTurn = first(d.obj("state").obj("latestTurn").str("status"), lastTurn)
					}
				}
				if !isWhole { // what came of them isn't known
					t.pending, t.asked = nil, nil
				}
				for _, o := range before {
					read(o)
				}
				lines(tail, read, `"projection_delta"`, `"callback_re`)
			}
			status, at := session.obj("status"), session.time("updatedAt")
			switch kind := status.str("type"); {
			case kind == "running":
				t.turnOver = &no
				t.touch(at)
			case lastTurn == "in_progress": // the entry comes a second later
				t.turnOver = &no
			case kind == "failed":
				why, _, _ := strings.Cut(status.str("message"), "\n")
				t.fail(why, at)
			default:
				if t.endTurn(at); lastTurn == "interrupted" {
					t.lastEvent = lastTurn
				}
			}
			return []transcript{t}, true
		},
		complete: func(all []transcript) []transcript {
			for i := range all {
				lock := readObject(filepath.Join(logs, "active", all[i].id+".lock.json"))
				if pid := lock.whole("process_id"); pid > 0 {
					all[i].owner = owner{pid, lock.time("acquired_at")}
				} else {
					all[i].isOpen = &no
				}
			}
			return all
		}}
}

func isVibePrompt(o object) bool {
	return slices.ContainsFunc(o.obj("payload").objs("delta"), func(d object) bool {
		return d.obj("entry").str("type") == "message" && d.obj("entry").str("role") == "user"
	})
}

func (t *transcript) addVibe(o object) {
	p := o.obj("payload")
	// "file_system.bash" -> "bash"
	name := func(detail object) string {
		return first(detail.str("toolName")[strings.LastIndex(detail.str("toolName"), ".")+1:], "tool")
	}
	switch o.str("type") {
	case "callback_registered":
		detail, at := p.obj("routing").obj("detail"), p.obj("routing").time("createdAt")
		if p.str("kind") == "approval" {
			t.ask(p.str("callback_id"), approval, callSummary(name(detail.obj("effect")), detail.obj("effect").obj("input")), at)
		} else {
			t.ask(p.str("callback_id"), answer, askedIn(detail), at)
		}
	case "callback_resolved":
		t.answered(p.str("callback_id"), time.Time{})
	default:
		for _, d := range p.objs("delta") {
			entry := d.obj("entry")
			at, id, detail := entry.time("updatedAt"), entry.str("id"), entry.obj("detail")
			switch entry.str("type") + "/" + entry.str("role") {
			case "message/user":
				t.prompt(words(entry["content"]), at)
			case "message/assistant":
				t.reply(words(entry["content"]), at)
			case "effect/": // a tool call; it comes again when it's done
				t.toolFinished(id, at)
				if entry.obj("state").str("status") != "running" {
					continue
				}
				t.toolStarted(id, name(detail), detail.obj("input"), at)
				if name(detail) == "ask_user_question" {
					t.ask(id, answer, askedIn(detail.obj("input")), at)
				}
			}
		}
	}
}
