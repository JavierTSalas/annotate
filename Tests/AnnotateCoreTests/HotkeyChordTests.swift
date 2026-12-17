import XCTest
@testable import AnnotateCore

final class HotkeyChordTests: XCTestCase {
    func testDefaultParsesAndPrints() throws {
        let chord = try HotkeyChord(parsing: AnnotateSettings().hotkey)
        XCTAssertEqual(chord, .default)
        XCTAssertEqual(chord.description, "ctrl+opt+a")
        XCTAssertEqual(chord.displayString, "⌃⌥A")
        XCTAssertEqual(chord.symbols, ["⌃", "⌥", "A"])
        XCTAssertEqual(chord.macKeyCode, 0)
    }

    func testAliasesGiveOneCanonicalForm() throws {
        XCTAssertEqual(try HotkeyChord(parsing: "Command + Alt + Shift + D").description, "opt+shift+cmd+d")
        XCTAssertEqual(try HotkeyChord(parsing: "⌃⌥".map(String.init).joined(separator: "+") + "+space").description,
                       "ctrl+opt+space")
        XCTAssertEqual(try HotkeyChord(parsing: "f13").displayString, "F13")
    }

    func testRejectsBadChords() {
        XCTAssertThrowsError(try HotkeyChord(parsing: "")) { XCTAssertEqual($0 as? HotkeyChord.ParseError, .empty) }
        XCTAssertThrowsError(try HotkeyChord(parsing: "a")) { XCTAssertEqual($0 as? HotkeyChord.ParseError, .needsModifier) }
        XCTAssertThrowsError(try HotkeyChord(parsing: "shift+a")) { XCTAssertEqual($0 as? HotkeyChord.ParseError, .needsModifier) }
        XCTAssertThrowsError(try HotkeyChord(parsing: "hyper+a"))
        XCTAssertThrowsError(try HotkeyChord(parsing: "ctrl+enter"))
        XCTAssertThrowsError(try HotkeyChord(parsing: "cmd+q")) { XCTAssertEqual($0 as? HotkeyChord.ParseError, .reserved("⌘Q")) }
        XCTAssertThrowsError(try HotkeyChord(parsing: "shift+cmd+4"))
    }

    func testKeyCodeRoundTrip() throws {
        for text in ["ctrl+opt+a", "cmd+shift+7", "ctrl+f5", "opt+/"] {
            let chord = try HotkeyChord(parsing: text)
            XCTAssertEqual(HotkeyChord(macKeyCode: chord.macKeyCode, modifiers: chord.modifiers), chord)
        }
        XCTAssertNil(HotkeyChord(macKeyCode: 999, modifiers: [.control]))
    }
}
