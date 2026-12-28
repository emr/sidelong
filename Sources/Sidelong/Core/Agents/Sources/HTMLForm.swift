import Foundation

/// The first question of an HTML form, which is what Oh My Pi's agents ask with. As its own window has it, a question is what the
/// label around the field says, else the text right before it, else the title of its group.
struct HTMLForm {
    private(set) var question: String?
    private(set) var ask: AgentAsk?

    private struct Field { let tag: String, name: String?, type: String, id: String?, label: Int?, isAsked: Bool; var before: String?, options: [String] = [] }

    private static let inline: Set<String> = ["a", "abbr", "b", "bdi", "br", "cite", "code", "del", "dfn", "em", "i", "ins", "kbd", "mark", "option", "q", "s",
                                              "samp", "small", "span", "strong", "sub", "sup", "time", "tt", "u", "var", "wbr"]
    /// What they hold isn't text of the form.
    private static let silent: Set<String> = ["button", "head", "script", "style", "svg", "template", "textarea", "title"]
    private static let unasked: Set<String> = ["button", "file", "hidden", "image", "reset", "submit"]

    private var fields: [Field] = []
    private var labels: [(id: String?, text: String)] = []
    private var isInLabel = false, isInSelect = false, isInLegend = false, groups = 0, tables = 0, skipped: String?
    /// The text since the last block began, the latest block in each list that's open, in this group and in the form, and the title of the group.
    private var line = "", items: [String] = [], before: String?, earlier: String?, title: String?
    /// `before` was about a list, a table or a picture, which came after it.
    private var isStale = false
    /// Those of the fields, once they're known.
    private let ids: Set<String>?

    init(_ html: String) {
        self.init(html, ids: nil)
        let ids = Set(fields.compactMap(\.id))
        if labels.contains(where: { $0.id.map { !ids.contains($0) } ?? false }) { self = HTMLForm(html, ids: ids) }
    }

    private init(_ html: String, ids: Set<String>?) {
        self.ids = ids
        let bytes = Array(html.utf8), open = UInt8(ascii: "<"), close = UInt8(ascii: ">")
        func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        var at = 0
        while at < bytes.count {
            let next = at + 1 < bytes.count ? Character(UnicodeScalar(bytes[at + 1])) : " "
            guard bytes[at] == open, next == "/" || next == "!" || next.isASCII && next.isLetter else {     // "a < b" is text
                let end = bytes[(at + 1)...].firstIndex(of: open) ?? bytes.count
                add(text(at..<end))
                at = end
                continue
            }
            var end = at + 1, quote: UInt8?, isComment = false
            if next == "!", bytes[at...].starts(with: "<!--".utf8) { (end, isComment) = (at + 4, true) }
            while end < bytes.count, bytes[end] != close || quote != nil || isComment && !bytes[..<end].suffix(2).elementsEqual("--".utf8) {
                if isComment { end += 1; continue }
                if bytes[end] == quote { quote = nil } else if quote == nil, [UInt8(ascii: "\""), UInt8(ascii: "'")].contains(bytes[end]) { quote = bytes[end] }
                end += 1
            }
            guard end < bytes.count else { break }
            if next != "!" { tag(text(at + 1..<end)) }
            at = end + 1
        }
        endBlock()
        finish()
    }

    private mutating func add(_ text: String) {
        if skipped != nil { return }
        if isInSelect { if let n = fields.indices.last, let o = fields[n].options.indices.last { fields[n].options[o] += text } }
        else if isInLabel { labels[labels.count - 1].text += text }
        else if tables == 0 { line += text }
    }

    private mutating func tag(_ tag: String) {
        let isEnd = tag.hasPrefix("/")
        let name = tag.dropFirst(isEnd ? 1 : 0).prefix { $0.isLetter || $0.isNumber }.lowercased()
        if let skipped { if isEnd, name == skipped { self.skipped = nil }; return }
        if !Self.inline.contains(name) { isInLabel ? add(" ") : endBlock() }
        switch (name, isEnd) {
        case ("br", _): add(" ")
        case ("img", _) where isInLabel: add(Self.attributes(tag)["alt"] ?? "")
        case ("img", _), ("svg", _): if !isInLabel { isStale = true }
        case ("label", false): labels.append((Self.attributes(tag)["for"], "")); isInLabel = true
        case ("label", true):
            guard isInLabel, let label = labels.last else { break }
            isInLabel = false
            // One for no field is text like any other.
            if fields.last?.label != labels.count - 1, !(label.id.map { ids?.contains($0) ?? true } ?? false) { add(label.text) }
        case ("select", true): isInSelect = false
        case ("option", false): if isInSelect { fields[fields.count - 1].options.append("") }
        case ("fieldset", _):
            if groups == (isEnd ? 1 : 0) { (before, title) = (nil, nil) }
            groups = max(0, groups + (isEnd ? -1 : 1))
        case ("legend", _): isInLegend = !isEnd && groups == 1
        case ("ol", false), ("ul", false): items.append("")
        case ("ol", true), ("ul", true): _ = items.popLast(); isStale = true
        case ("pre", _), ("table", _): tables = max(0, tables + (isEnd ? -1 : 1)); isStale = isStale || isEnd
        case ("input", false), ("select", false), ("textarea", false), ("card", false):
            let a = Self.attributes(tag), type = name == "input" ? a["type"]?.lowercased() ?? "text" : ""
            guard !Self.unasked.contains(type) else { break }
            let asked = fields.isEmpty ? items.last { !$0.isEmpty } ?? (isStale ? nil : before) ?? title : nil
            fields.append(Field(tag: name, name: a["name"], type: type, id: a["id"], label: isInLabel ? labels.count - 1 : nil,
                                isAsked: asked != nil, before: asked ?? before ?? earlier))
            isInSelect = name == "select"
        default: break
        }
        if !isEnd, Self.silent.contains(name), !tag.hasSuffix("/") { skipped = name }
    }

    private mutating func endBlock() {
        let text = Self.words(line)
        line = ""
        if text.isEmpty { return }
        // What's in a list says something about a question only to the fields in it.
        if let list = items.indices.last { items[list] = text } else if isInLegend { title = text } else { (before, earlier, isStale) = (text, text, false) }
        isInLegend = false
        // Each card of a deck is a question of its own.
        if fields.count == 1, fields[0].tag == "card", fields[0].before == nil { fields[0].before = text }
    }

    private mutating func finish() {
        guard let first = fields.first else { question = earlier; return }
        let named = Dictionary(labels.compactMap { l in l.id.map { ($0, l.text) } }) { a, _ in a }
        func label(_ f: Field) -> String? {
            let text = Self.words(f.label.map { labels[$0].text } ?? f.id.flatMap { named[$0] } ?? "")
            return text.isEmpty ? nil : text
        }
        let isGroup = ["radio", "checkbox"].contains(first.type)
        let group = isGroup ? fields.filter { $0.type == first.type && $0.name == first.name } : []
        // A box to check can be a question by itself.
        if first.type == "checkbox", group.count == 1, !first.isAsked, let own = label(first) { question = own; return }
        question = (isGroup ? nil : label(first)) ?? first.before
        let choices = isGroup ? group.compactMap(label) : first.options.map(Self.words).filter { !$0.isEmpty }
        if !choices.isEmpty { ask = AgentAsk(choices: choices.prefix(6).map { AgentText.clean($0, max: 80) }, more: max(0, Set(fields.compactMap(\.name)).count - 1)) }
    }

    private static func attributes(_ tag: String) -> [String: String] {
        guard tag.contains("=") else { return [:] }
        let all = tag.matches(of: #/\s([a-zA-Z-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"']+))/#)
        return Dictionary(all.map { ($0.1.lowercased(), String($0.2 ?? $0.3 ?? $0.4 ?? "")) }) { a, _ in a }
    }

    /// The signs of Latin-1 from 160 on, in their order, and what else is common.
    private static let signs = Dictionary(uniqueKeysWithValues: """
        nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 \
        frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times \
        Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde \
        ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
        """.split(separator: " ").enumerated().map { (String($0.element), String(UnicodeScalar(UInt8(160 + $0.offset)))) }).merging([
            "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "amp": "&", "mdash": "—", "ndash": "–", "hellip": "…", "rarr": "→", "larr": "←", "ldquo": "“", "rdquo": "”",
            "lsquo": "‘", "rsquo": "’", "bull": "•", "euro": "€", "trade": "™", "le": "≤", "ge": "≥", "ne": "≠", "asymp": "≈", "minus": "−", "uarr": "↑", "darr": "↓", "harr": "↔", "check": "✓",
            "thinsp": " ", "ensp": " ", "emsp": " ",
        ]) { $1 }

    private static func words(_ text: String) -> String {
        let text = !text.contains("&") ? text : text.replacing(#/&(?:#([0-9]{1,7})|#[xX]([0-9a-fA-F]{1,6})|([a-zA-Z][a-zA-Z0-9]{1,7}));/#) { code in
            let number = code.1.flatMap { UInt32($0) } ?? code.2.flatMap { UInt32($0, radix: 16) }
            return number.flatMap(UnicodeScalar.init).map { String($0) } ?? code.3.flatMap { signs[String($0)] } ?? String(code.0)
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
