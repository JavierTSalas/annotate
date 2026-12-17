import Foundation
import XCTest
@testable import AnnotateCore
@testable import AnnotateDrive

final class DriveSyncTests: XCTestCase {
    func testSessionSyncFollowsTheSyncMode() throws {
        let dir = try Fixture.tempDir("drivesync")
        defer { try? FileManager.default.removeItem(at: dir) }
        let env = ["ANNOTATE_SUPPORT_DIR": dir.path, "ANNOTATE_TOKEN_FILE": dir.appendingPathComponent("t.json").path]
        var settings = AnnotateSettings()
        settings.syncMode = .off
        XCTAssertNil(DriveSync(settings: settings, drive: DriveSettings(), environment: env).sessionSync)

        settings.syncMode = .googleSignIn
        XCTAssertEqual(DriveSync(settings: settings, drive: DriveSettings(), environment: env).sessionSync?.destination,
                       .google)
        settings.syncMode = .driveFolder
        XCTAssertEqual(DriveSync(settings: settings, drive: DriveSettings(), environment: env).sessionSync?.destination,
                       .driveFolder)
    }
}
