import XCTest
@testable import AnnotateCore

/// The title rules of the library. The list draws and sorts by title, so
/// `SessionTitle` has a short path for plain titles. These tests hold the
/// short path to the same answers as the full rules.
final class SessionNamingTests: XCTestCase {
    func testCleanRemovesMarksCountersAndSpaces() {
        XCTAssertEqual(SessionTitle.clean("Weekly sync"), "Weekly sync")
        XCTAssertEqual(SessionTitle.clean("  Weekly sync \n"), "Weekly sync")
        XCTAssertEqual(SessionTitle.clean("🔊 Weekly sync"), "Weekly sync")
        XCTAssertEqual(SessionTitle.clean("(3) Inbox"), "Inbox")
        XCTAssertEqual(SessionTitle.clean("(12+) Inbox"), "Inbox")
        XCTAssertEqual(SessionTitle.clean("(draft) Plan"), "(draft) Plan")
        XCTAssertEqual(SessionTitle.clean("Plan (3)"), "Plan (3)")
        XCTAssertEqual(SessionTitle.clean("Señor café"), "Señor café")
        XCTAssertEqual(SessionTitle.clean(""), "")
    }

    func testGenericTitlesSayNothing() {
        for title in ["", "  ", "Meet", "Google Meet", "zoom", "Zoom Meeting", "Microsoft Teams", "Untitled session",
                      "abc-defg-hij", "Meet - abc-defg-hij", "Meet – abc-defg-hij", "🔊 Meet - abc-defg-hij",
                      "(2) Meet - abc-defg-hij", "MEET - ABC-DEFG-HIJ"] {
            XCTAssertTrue(SessionTitle.isGeneric(title), title)
        }
        for title in ["Weekly sync", "Q4 forecast review", "Meet the new design team", "abc-defg-hijk", "ab1-defg-hij",
                      "Untitled session notes", "The meeting about hosting costs", "Google Meet with Dana"] {
            XCTAssertFalse(SessionTitle.isGeneric(title), title)
        }
    }

    func testShortPathAgreesWithTheFullRules() {
        let words = ["", " ", "Meet", "meet - ", "Meet – ", "abc-defg-hij", "ABC-defg-HIJ", "Weekly sync", "🔊", "🔴 ", "(3) ",
                     "(12+)", "(draft) ", "untitled session", "Untitled", "new meeting", "zoom", "Zoom Meeting", "teams",
                     "Q4 forecast review", "café", "\u{00A0}", "\t", "\n", "mee", "meeet", "memeet", "MeEt", "kubectl rollout",
                     "-", "abc-defg", "The Great Snack Budget Review", "x"]
        var titles = words
        for a in words { for b in words { titles.append(a + b) } }
        for a in ["meet - ", "abc-", "Meet – ", "(3) ", "🔊 "] {
            for b in ["meet - ", "defg-"] {
                for c in ["hij", "meet - abc-defg-hij", "hij "] { titles.append(a + b + c) }
            }
        }
        XCTAssertGreaterThan(titles.count, 1_000)
        for title in titles {
            XCTAssertEqual(SessionTitle.clean(title), Self.fullClean(title), "clean: \(title.debugDescription)")
            XCTAssertEqual(SessionTitle.isGeneric(title), Self.fullIsGeneric(title), "isGeneric: \(title.debugDescription)")
        }
    }

    // MARK: The full rules, with no short path

    private static func fullClean(_ title: String) -> String {
        var t = title
        for mark in ["🔊", "🔇", "🔴"] { t = t.replacingOccurrences(of: mark, with: "") }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("("), let close = t.firstIndex(of: ")") {
            let inner = t[t.index(after: t.startIndex)..<close]
            if !inner.isEmpty, inner.allSatisfy({ $0.isNumber || $0 == "+" }) {
                t = String(t[t.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return t
    }

    private static func fullIsGeneric(_ title: String) -> Bool {
        let t = fullClean(title).lowercased()
        if t.isEmpty { return true }
        if ["meet", "google meet", "zoom", "zoom meeting", "microsoft teams", "teams", "meeting", "new meeting",
            "untitled", "untitled session"].contains(t) { return true }
        let core = t.replacingOccurrences(of: "meet - ", with: "").replacingOccurrences(of: "meet – ", with: "")
        let parts = core.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.map(\.count) == [3, 4, 3]
            && parts.allSatisfy { $0.allSatisfy { $0.isLetter && $0.isASCII } }
    }
}
