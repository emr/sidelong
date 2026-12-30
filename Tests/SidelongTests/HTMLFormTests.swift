import XCTest
@testable import Sidelong

/// The forms that Oh My Pi's agents ask with.
final class HTMLFormTests: XCTestCase {
    private func radio(_ name: String, _ text: String) -> String { "<label><input type=\"radio\" name=\"\(name)\"> \(text)</label>" }

    private let box = #"<label><input type="checkbox" name="push"> Push it?</label>"#

    func testTheQuestionIsWhatTheToolTakesForIt() {
        for (html, question) in [
            "<fieldset><legend>Which <b>map</b> &amp; color?</legend>\(radio("a", "The river"))</fieldset><p>And how?</p>\(radio("b", "Fast"))": "Which map & color?",
            "<p>Both maps are done.</p><label>What should the third be called? <input type=\"text\" name=\"n\"></label>": "What should the third be called?",
            "<p>Both maps are done.</p><fieldset><legend><p>Which one?</p></legend>\(radio("a", "The river"))</fieldset>": "Which one?",
            "<fieldset><legend>Findings</legend><p>Both maps are slow.</p></fieldset><p>Which map first?</p>\(radio("a", "The river"))": "Which map first?",
            "<fieldset><legend>Storage</legend><p>Which store should I use?</p>\(radio("a", "SQLite"))</fieldset>": "Which store should I use?",
            "<p>Which one?</p><fieldset>\(radio("a", "The river"))</fieldset>": "Which one?",
            "<p>Which one?</p><p><img src=\"a.png\"></p><p>&nbsp;</p>\(radio("a", "The river"))": "Which one?",
            "<p>Which one?</p><ul><li>The river is slow</li></ul><pre>a < b</pre>\(radio("a", "The river"))": "Which one?",
            "<h2>Maps</h2><ol><li>Which one?<br>\(radio("a", "The river"))</li></ol>": "Which one?",
            "<fieldset><legend>Which map?</legend><p>What I found:</p><ul><li>The river is slow</li></ul>\(radio("a", "The river"))</fieldset>": "Which map?",
            "<fieldset><legend>Which map?</legend><p>In map.swift:</p><pre>a < b</pre>\(radio("a", "The river"))</fieldset>": "Which map?",
            "<fieldset><legend>Maps</legend><p>Now:</p><img src=\"a.png\"><p>Which one?</p><ul><li>\(radio("a", "The river"))</li></ul></fieldset>": "Which one?",
            "<p>Two questions.</p><ol><li><p>Which map?</p><ul><li>\(radio("a", "The river"))</li></ul></li></ol>": "Which map?",
            "<p>Both maps are done.</p><label>Which first?</label>\(radio("a", "The river"))": "Which first?",
            "<p>Both maps are done.</p><label for=\"a\">Which first?</label><br>\(radio("a", "The river"))": "Which first?",
            "<p>Both maps are done.</p><label for=\"g\">Which first?</label><div id=\"g\">\(radio("a", "The river"))</div>": "Which first?",
            "<fieldset><legend>Maps</legend><p>Which one?</p><table><tr><td>\(radio("a", "The river"))</td></tr></table></fieldset>": "Which one?",
            "<fieldset><legend>Maps</legend><p>Which one?</p><label><svg></svg><input type=\"radio\" name=\"a\"></label></fieldset>": "Which one?",
            "<p>What I changed:</p><ul><li>The river</li></ul>\(box)": "Push it?",
            "<p>Both maps are done.</p>\(box)": "Both maps are done.",
            "<p>Which one?</p><label for=\"r\">The river</label><input type=\"radio\" name=\"a\" id=\"r\">": "Which one?",
            "Which map? \(radio("a", "The river"))": "Which map?",
            "<input type=\"hidden\" name=\"v\" value=\"1\"><p>Which map?</p>\(radio("a", "The river"))": "Which map?",
            "<label for=\"n\">A name</label><p>Up to 20 letters</p><input id=\"n\" name=\"n\">": "A name",
            "<label>Notes <textarea name=\"n\">None so far</textarea></label>": "Notes",
            "<!-- <p>No > yes</p> --><style>p { color: red }</style><p title=\"a > b\">Is a < b?</p>\(radio("a", "Yes"))": "Is a < b?",
            "<p>F&uuml;r 5&nbsp;&euro; &frac12; &AElig;&yuml;?</p><select name=\"a\"></select>": "Für 5 € ½ Æÿ?",
            "<p>Use O&#x27;Reilly &mdash; or &#8220;x&#8221;?</p><select name=\"a\"></select>": "Use O'Reilly — or “x”?",
            "<p>Which findings should I fix?</p><booldeck><card name=\"a\"><p>A slow map</p></card></booldeck>": "Which findings should I fix?",
            "<booldeck><card name=\"a\"><p>A slow map</p></card><card name=\"b\"><p>A blue one</p></card></booldeck>": "A slow map",
            "<p>Both maps are done.</p>": "Both maps are done.",
        ] { XCTAssertEqual(HTMLForm("<form>\(html)</form>").question, question, html) }
        for html in ["", "<", "<input name=\"map\">", "<p", "<!--", "<p>Which", "</label></select></p>"] { XCTAssertNil(HTMLForm(html).ask, html) }
        XCTAssertNil(HTMLForm("<form><p> </p><input name=\"map\"></form>").question)
    }

    func testTheAnswers() {
        let rivers = AgentAsk(choices: ["The river", "The coast"])
        XCTAssertEqual(HTMLForm("""
            <p>Which map?</p><label><input type="radio" name="map" value="r" checked> The <b>river</b></label> <label><input name='map' type='radio' value="c">The
            coast</label>
            """).ask, rivers)
        XCTAssertEqual(HTMLForm(#"<select name="map"><option value="r">The river</option><option>The coast</select><p>Really?</p>"#).ask, rivers)
        XCTAssertEqual(HTMLForm(#"<input type=radio name=map id=r><label for=r>The river</label><input type=radio name=map id=c><label for=c>The coast</label>"#).ask, rivers)
        XCTAssertEqual(HTMLForm("<input type=\"hidden\" name=\"v\">\(radio("my map", "The river"))\(radio("my map", "The coast"))\(radio("my color", "Red"))").ask,
                       AgentAsk(choices: ["The river", "The coast"], more: 1))
        XCTAssertNil(HTMLForm(#"<label>Notes <input name="notes"></label>"#).ask)
        let push = HTMLForm(box)
        XCTAssertEqual(push.question, "Push it?")
        XCTAssertNil(push.ask)
    }

    /// Whatever an agent writes, the other sessions don't wait for it.
    func testALargeOneIsQuick() {
        let started = Date()
        for part in ["<p>Which map", "<label>The river", "<p>a < b</p>", "<a href=\"", "<", "<!--", "&amp", "<select><option>", "<p a='", "<input type=radio name=a id=b>", "<label for=b>"] {
            _ = HTMLForm(String(repeating: part, count: 5000))
        }
        // An old Mac of GitHub's takes ten seconds.
        XCTAssertLessThan(Date().timeIntervalSince(started), 60)
    }
}
