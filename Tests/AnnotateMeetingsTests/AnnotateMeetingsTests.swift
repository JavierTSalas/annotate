import XCTest
import AnnotateCore
@testable import AnnotateMeetings

final class AnnotateMeetingsTests: XCTestCase {
    /// Runs on any Mac, also without permissions: the calls must not crash
    /// and must return quickly.
    func testSystemSnapshotIsFast() async {
        let start = Date()
        let snapshot = await SystemMeetingSignalSource().snapshot()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.3)
        XCTAssertTrue(snapshot.signals.allSatisfy { BrowserCatalog.isBrowser($0.appBundleID) })
    }

    func testMeetingAudioApps() {
        let safari = MeetingInfo(provider: .googleMeet, providerName: "Google Meet", app: "com.apple.Safari")
        XCTAssertEqual(AnnotateMeetings.meetingAudioApps(for: safari), ["com.apple.Safari", "com.apple.WebKit"])
        let none = MeetingInfo(provider: .googleMeet, providerName: "Google Meet")
        XCTAssertEqual(AnnotateMeetings.meetingAudioApps(for: none), [])
    }
}
