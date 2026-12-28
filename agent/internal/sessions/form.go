package sessions

import (
	"html"
	"regexp"
	"slices"
	"strings"
	"unicode"
)

// form finds the first question of an HTML form, which is what Oh My Pi's agents ask with. As its own window has it, a question
// is what the label around the field says, else the text right before it, else the title of its group. As in Sidelong's
// Core/Agents/Sources/HTMLForm.swift.
type form struct {
	// The first field: whether it's a card of a deck, whether what's before it asks for it, which label it's in, and of buttons,
	// which ones and how many.
	hasField, isCard, isAsked         bool
	id, before, buttons               string
	inside                            *formLabel
	options                           int
	labels                            []*formLabel
	isInLabel, isInSelect, isInLegend bool
	groups, tables                    int
	skipped                           string
	// The text since the last block began, the latest block in each list that's open, in this group and in the form, and the title of
	// the group.
	line                  string
	items                 []string
	above, earlier, title string
	isStale               bool            // `above` was about a list, a table or a picture, which came after it
	ids, known            map[string]bool // those of the fields, and all of them once they're known
}

type formLabel struct {
	id, text string
	hasField bool
}

var (
	formInline = strings.Fields("a abbr b bdi br cite code del dfn em i ins kbd mark option q s samp small span strong sub sup time tt u var wbr")
	// What they hold isn't text of the form.
	formSilent    = strings.Fields("button head script style svg template textarea title")
	formUnasked   = strings.Fields("button file hidden image reset submit")
	formTag       = regexp.MustCompile(`<[/!a-zA-Z]`)
	formAttribute = regexp.MustCompile(`\s([a-zA-Z-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"']+))`)
)

func formQuestion(text string) string {
	f := readForm(text, nil)
	if slices.ContainsFunc(f.labels, func(l *formLabel) bool { return l.id != "" && !f.ids[l.id] }) {
		f = readForm(text, f.ids)
	}
	if !f.hasField {
		return f.earlier
	}
	for _, label := range f.labels {
		if f.inside == nil && f.id != "" && label.id == f.id {
			f.inside = label
		}
	}
	// A box to check can be a question by itself.
	if f.inside == nil || f.options > 1 || f.options == 1 && (f.isAsked || !strings.HasPrefix(f.buttons, "checkbox")) {
		return f.before
	}
	return first(formWords(f.inside.text), f.before)
}

func readForm(text string, known map[string]bool) form {
	f := form{ids: map[string]bool{}, known: known}
	for len(text) > 0 {
		if tag := formTag.FindStringIndex(text); tag == nil || tag[0] > 0 { // "a < b" is text
			end := len(text)
			if tag != nil {
				end = tag[0]
			}
			f.add(text[:end])
			text = text[end:]
			continue
		}
		if strings.HasPrefix(text, "<!--") {
			_, text, _ = strings.Cut(text[4:], "-->")
			continue
		}
		quote := rune(0)
		end := strings.IndexFunc(text, func(r rune) bool {
			switch {
			case r == quote:
				quote = 0
			case quote == 0 && (r == '"' || r == '\''):
				quote = r
			}
			return r == '>' && quote == 0
		})
		if end < 0 {
			break
		}
		if text[1] != '!' {
			f.tag(text[1:end])
		}
		text = text[end+1:]
	}
	f.endBlock()
	return f
}

func (f *form) add(text string) {
	switch {
	case f.skipped != "" || f.isInSelect:
	case f.isInLabel:
		f.labels[len(f.labels)-1].text += text
	case f.tables == 0:
		f.line += text
	}
}

func (f *form) tag(tag string) {
	name, isEnd := strings.CutPrefix(tag, "/")
	if end := strings.IndexFunc(name, func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) }); end >= 0 {
		name = name[:end]
	}
	name = strings.ToLower(name)
	if f.skipped != "" {
		if isEnd && name == f.skipped {
			f.skipped = ""
		}
		return
	}
	if isInline := slices.Contains(formInline, name); f.isInLabel && !isInline {
		f.add(" ")
	} else if !isInline {
		f.endBlock()
	}
	attributes := map[string]string{}
	for _, hit := range formAttribute.FindAllStringSubmatch(tag, -1) {
		if key := strings.ToLower(hit[1]); attributes[key] == "" {
			attributes[key] = hit[2] + hit[3] + hit[4]
		}
	}
	step := 1
	if isEnd {
		step = -1
	}
	switch name {
	case "br":
		f.add(" ")
	case "img", "svg":
		if !f.isInLabel {
			f.isStale = true
		} else if name == "img" {
			f.add(attributes["alt"])
		}
	case "label":
		wasInLabel := f.isInLabel
		if f.isInLabel = !isEnd; f.isInLabel {
			f.labels = append(f.labels, &formLabel{id: attributes["for"]})
		} else if wasInLabel { // one for no field is text like any other
			if label := f.labels[len(f.labels)-1]; !label.hasField && (label.id == "" || f.known != nil && !f.known[label.id]) {
				f.add(label.text)
			}
		}
	case "select":
		f.isInSelect = false
	case "fieldset":
		if isEnd && f.groups == 1 || !isEnd && f.groups == 0 {
			f.above, f.title = "", ""
		}
		f.groups = max(0, f.groups+step)
	case "legend":
		f.isInLegend = !isEnd && f.groups == 1
	case "ol", "ul":
		if !isEnd {
			f.items = append(f.items, "")
		} else {
			f.items = f.items[:max(0, len(f.items)-1)]
			f.isStale = true
		}
	case "pre", "table":
		f.tables = max(0, f.tables+step)
		f.isStale = f.isStale || isEnd
	}
	kind := strings.ToLower(attributes["type"])
	if isField := name == "select" || name == "textarea" || name == "card" || name == "input" && !slices.Contains(formUnasked, kind); isField && !isEnd {
		f.isCard, f.isInSelect = name == "card" && !f.hasField, name == "select"
		if f.isInLabel {
			f.labels[len(f.labels)-1].hasField = true
		}
		f.ids[attributes["id"]] = true
		buttons := kind + " " + attributes["name"]
		if !f.hasField {
			f.hasField, f.id, f.buttons = true, attributes["id"], buttons
			asked := f.title
			if !f.isStale {
				asked = first(f.above, f.title)
			}
			for _, item := range f.items {
				asked = first(item, asked)
			}
			f.isAsked, f.before = asked != "", first(asked, f.above, f.earlier)
			if f.isInLabel {
				f.inside = f.labels[len(f.labels)-1]
			}
		}
		if name == "input" && (kind == "radio" || kind == "checkbox") && buttons == f.buttons {
			f.options++
		}
	}
	if !isEnd && slices.Contains(formSilent, name) && !strings.HasSuffix(tag, "/") {
		f.skipped = name
	}
}

func (f *form) endBlock() {
	text := formWords(f.line)
	if f.line = ""; text == "" {
		return
	}
	switch {
	case len(f.items) > 0: // what's in a list says something about a question only to the fields in it
		f.items[len(f.items)-1] = text
	case f.isInLegend:
		f.title = text
	default:
		f.above, f.earlier, f.isStale = text, text, false
	}
	f.isInLegend = false
	if f.isCard && f.before == "" { // each card of a deck is a question of its own
		f.before = text
	}
}

func formWords(text string) string {
	return strings.Join(strings.Fields(html.UnescapeString(text)), " ")
}
