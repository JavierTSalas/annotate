import XCTest
@testable import AnnotateCore

final class UTCStampTests: XCTestCase {
    func testSpellings() {
        // 2026-12-17T04:52:13.480Z
        let stamp = UTCStamp(millisecondsSinceEpoch: 1_797_483_133_480)
        XCTAssertEqual(stamp.rfc3339, "2026-12-17T04:52:13.480Z")
        XCTAssertEqual(stamp.fileName, "2026-12-17T04-52-13.480Z")
        XCTAssertEqual(stamp.folderName, "2026-12-17T04-52-13Z")
    }

    func testEpochAndLeapDay() {
        XCTAssertEqual(UTCStamp(millisecondsSinceEpoch: 0).rfc3339, "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(UTCStamp("2024-02-29T23:59:59.999Z")?.rfc3339, "2024-02-29T23:59:59.999Z")
        XCTAssertEqual(UTCStamp(millisecondsSinceEpoch: -1).rfc3339, "1969-12-31T23:59:59.999Z")
    }

    func testParsesEverySpelling() {
        let expected = UTCStamp(millisecondsSinceEpoch: 1_797_483_133_480)
        XCTAssertEqual(UTCStamp("2026-12-17T04:52:13.480Z"), expected)
        XCTAssertEqual(UTCStamp("2026-12-17T04-52-13.480Z"), expected)
        XCTAssertEqual(UTCStamp("2026-12-17T04-52-13Z"), UTCStamp(millisecondsSinceEpoch: 1_797_483_133_000))
    }

    func testRejectsBadInput() {
        for text in ["", "2026-12-17", "2026-12-17T04:52:13.480", "2026-02-31T00:00:00.000Z",
                     "2026-13-01T00:00:00.000Z", "2026-12-17T24:00:00.000Z", "2026-12-17T04:52:13.48Z",
                     "2026-12-17 04:52:13.480Z", "not a time Z"] {
            XCTAssertNil(UTCStamp(text), text)
        }
    }

    func testRoundTripAcrossManyInstants() {
        var ms: Int64 = -5_000_000_000_000
        while ms < 5_000_000_000_000 {
            let stamp = UTCStamp(millisecondsSinceEpoch: ms)
            XCTAssertEqual(UTCStamp(stamp.rfc3339), stamp)
            XCTAssertEqual(UTCStamp(stamp.fileName), stamp)
            ms += 86_399_999_137
        }
    }

    func testNamesSortInTimeOrder() {
        let stamps = (0..<200).map { UTCStamp(millisecondsSinceEpoch: 1_797_000_000_000 + Int64($0) * 7_919_003) }
        XCTAssertEqual(stamps.map(\.fileName).sorted(), stamps.map(\.fileName))
        XCTAssertEqual(stamps.map(\.rfc3339).sorted(), stamps.map(\.rfc3339))
    }

    func testFileNameHasNoCharacterThatWindowsRejects() {
        let name = UTCStamp.now().fileName
        XCTAssertNil(name.rangeOfCharacter(from: CharacterSet(charactersIn: "<>:\"/\\|?*")))
    }

    func testCodableUsesRFC3339() throws {
        let stamp = UTCStamp(millisecondsSinceEpoch: 1_797_483_133_480)
        let data = try JSONEncoder().encode([stamp])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "[\"2026-12-17T04:52:13.480Z\"]")
        XCTAssertEqual(try JSONDecoder().decode([UTCStamp].self, from: data), [stamp])
    }

    func testAnchorIgnoresWallClock() {
        let anchor = ClockAnchor(utc: UTCStamp("2026-12-17T04:48:59.120Z")!, monotonicMs: 50_000)
        XCTAssertEqual(anchor.utc(atMonotonicMs: 50_000).rfc3339, "2026-12-17T04:48:59.120Z")
        XCTAssertEqual(anchor.utc(atMonotonicMs: 244_360).rfc3339, "2026-12-17T04:52:13.480Z")
    }
}
