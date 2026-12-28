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
	// The first field: whether it's one of several buttons, or a card of a deck, what's before it and which label it's in.
	hasField, isGroup, isCard         bool
	id, before                        string
	inside                            *formLabel
	labels                            []*formLabel
	isInLabel, isInSelect, isInLegend bool
	groups, lists, tables             int
	skipped                           string
	// The text since the last block began, the latest block in this list, in this group and in the form, and the title of the group.
	line, item, above, earlier, title string
}

type formLabel struct{ id, text string }

var (
	formInline = strings.Fields("a abbr b bdi br cite code del dfn em i img ins kbd mark option q s samp small span strong sub sup time tt u var wbr")
	// What they hold isn't text of the form.
	formSilent    = strings.Fields("button head script style svg template textarea title")
	formUnasked   = strings.Fields("button file hidden image reset submit")
	formAttribute = regexp.MustCompile(`\s([a-zA-Z-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"']+))`)
)

func formQuestion(text string) string {
	f := form{}
	for len(text) > 0 {
		isTag := text[0] == '<' && len(text) > 1 && (text[1] == '/' || text[1] == '!' || text[1]|0x20 >= 'a' && text[1]|0x20 <= 'z')
		if !isTag { // "a < b" is text
			end := strings.IndexByte(text[1:], '<') + 1
			if end == 0 {
				end = len(text)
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
	if !f.hasField {
		return f.earlier
	}
	for _, label := range f.labels {
		if f.inside == nil && f.id != "" && label.id == f.id {
			f.inside = label
		}
	}
	if f.inside == nil || f.isGroup {
		return f.before
	}
	return first(formWords(f.inside.text), f.before)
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
	case "img":
		if f.isInLabel {
			f.add(attributes["alt"])
		}
	case "label":
		if f.isInLabel = !isEnd; f.isInLabel {
			f.labels = append(f.labels, &formLabel{id: attributes["for"]})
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
		f.item, f.lists = "", max(0, f.lists+step)
	case "pre", "table":
		f.tables = max(0, f.tables+step)
	}
	kind := strings.ToLower(attributes["type"])
	if isField := name == "select" || name == "textarea" || name == "card" || name == "input" && !slices.Contains(formUnasked, kind); isField && !isEnd {
		f.isCard, f.isInSelect = name == "card" && !f.hasField, name == "select"
		if !f.hasField {
			f.hasField, f.isGroup = true, name == "input" && (kind == "radio" || kind == "checkbox")
			f.id, f.before = attributes["id"], first(f.item, f.above, f.title, f.earlier)
			if f.isInLabel {
				f.inside = f.labels[len(f.labels)-1]
			}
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
	case f.lists > 0: // what's in a list says something about a question only to the fields in it
		f.item = text
	case f.isInLegend:
		f.title = text
	default:
		f.above, f.earlier = text, text
	}
	f.isInLegend = false
	if f.isCard && f.before == "" { // each card of a deck is a question of its own
		f.before = text
	}
}

func formWords(text string) string {
	return strings.Join(strings.Fields(html.UnescapeString(text)), " ")
}
