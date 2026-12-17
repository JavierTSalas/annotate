import XCTest
@testable import AnnotateCore

final class SettingsTests: XCTestCase {
    private var rootBefore: String?

    /// These tests read the folder of the settings, which the variable of a test run overrides.
    override func setUp() {
        rootBefore = ProcessInfo.processInfo.environment["ANNOTATE_SESSIONS_ROOT"]
        unsetenv("ANNOTATE_SESSIONS_ROOT")
    }

    override func tearDown() {
        if let rootBefore { setenv("ANNOTATE_SESSIONS_ROOT", rootBefore, 1) }
    }

    func testDefaults() {
        let s = AnnotateSettings()
        XCTAssertEqual(s.expirySeconds, 60)
        XCTAssertEqual(s.hotkey, "ctrl+opt+a")
        XCTAssertEqual(s.engineConfig().expiryMs, 60_000)
        XCTAssertEqual(s.engineConfig().momentGapMs, 2_500)
        XCTAssertTrue(s.sessionsRootURL.path.hasSuffix("Movies/Annotate"))
    }

    func testAMissingKeyTakesItsDefault() throws {
        let json = #"{"expiry_seconds": 0, "sync_mode": "drive_folder"}"#
        let s = try AnnotateJSON.decoder().decode(AnnotateSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.expirySeconds, 0)
        XCTAssertEqual(s.engineConfig().expiryMs, 0, "0 means never")
        XCTAssertEqual(s.syncMode, .driveFolder)
        XCTAssertEqual(s.wheelHoldMs, 180)
        XCTAssertTrue(s.recordMicrophone)
    }

    func testSaveAndLoad() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("annotate-settings-\(UUID().uuidString)/settings.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(try AnnotateSettings.load(from: url), AnnotateSettings(), "a missing file gives the defaults")
        var s = AnnotateSettings()
        s.expirySeconds = 30
        s.sessionsRoot = "/tmp/annotate-sessions"
        s.onboardingCompleted = true
        try s.save(to: url)
        XCTAssertEqual(try AnnotateSettings.load(from: url), s)
        XCTAssertEqual(s.sessionsRootURL.path, "/tmp/annotate-sessions")
    }
}
