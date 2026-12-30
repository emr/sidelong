import Foundation
import XCTest
@testable import Sidelong

final class FeedbackTests: XCTestCase {
    private let details = Feedback.details(version: "1.2.3", isRelease: true, macOS: .init(majorVersion: 26, minorVersion: 1, patchVersion: 0),
                                           hasPanel: true, modules: ["Agents", "Displays & Workspace"])

    func testWhatItTellsAboutTheMac() {
        let lines = details.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "Sidelong 1.2.3")
        XCTAssertTrue(lines[1].hasPrefix("macOS 26.1, "), lines[1])
        XCTAssertEqual(lines.suffix(2), ["Side panel on", "Modules: Agents, Displays & Workspace"])
        let own = Feedback.details(version: "1.2.3", isRelease: false, macOS: .init(majorVersion: 14, minorVersion: 0, patchVersion: 2), hasPanel: false, modules: [])
        XCTAssertTrue(own.hasPrefix("Sidelong 1.2.3, built from source\nmacOS 14.0.2, "), own)
        XCTAssertTrue(own.hasSuffix("Side panel off\nModules: none"), own)
    }

    func testTheFormGetsWhatTheUserSaw() throws {
        func items(_ url: URL) throws -> [String: String] {
            let all = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0.value ?? "") })
        }
        XCTAssertEqual(try items(Feedback.problem.form(details: details)), ["template": "problem.yml", "details": details])
        XCTAssertFalse(Feedback.problem.form(details: details).absoluteString.contains("&%20"), "an & in a name doesn't end the field")
        XCTAssertEqual(try items(Feedback.problem.form()), ["template": "problem.yml"])
        XCTAssertEqual(try items(Feedback.idea.form(details: details)), ["template": "idea.yml"], "an idea doesn't need them")
    }

    /// GitHub shows an empty page for a form it doesn't have, and leaves out a field it doesn't know.
    func testGitHubHasTheForms() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../.github/ISSUE_TEMPLATE")
        for feedback in Feedback.allCases {
            let form = try String(contentsOf: folder.appendingPathComponent("\(feedback.rawValue).yml"), encoding: .utf8)
            XCTAssertEqual(form.contains("\n    id: details\n"), feedback == .problem, feedback.rawValue)
        }
    }
}
