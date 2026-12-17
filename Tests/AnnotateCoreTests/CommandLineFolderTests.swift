import Foundation
import XCTest
@testable import AnnotateCore

/// The command line must obey the folder of a test. One time it did not, and a test wrote
/// a demo session into the real sessions folder of a person.
final class CommandLineFolderTests: XCTestCase {
    private func tool() throws -> URL {
        #if os(macOS)
        let folder = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        #else
        let folder = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        #endif
        let url = folder.appendingPathComponent("annotate")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw XCTSkip("annotate is not built beside the tests") }
        return url
    }

    func testTheSessionsRootOfTheEnvironmentWins() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-cli-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("root"), home = base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let p = Process()
        p.executableURL = try tool()
        p.arguments = ["demo", "add"]
        // The home is a temporary one too, so a failure of this test writes nowhere else.
        p.environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "PATH": "/usr/bin:/bin",
                         "ANNOTATE_SESSIONS_ROOT": root.path,
                         "ANNOTATE_SUPPORT_DIR": base.appendingPathComponent("support").path,
                         "ANNOTATE_SETTINGS_FILE": base.appendingPathComponent("settings.json").path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.contains("snack") }.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("Movies").path), "nothing in the home")
    }

    func testTheEnvironmentWinsOverTheSetting() {
        var s = AnnotateSettings()
        s.sessionsRoot = "/somewhere/else"
        let before = ProcessInfo.processInfo.environment["ANNOTATE_SESSIONS_ROOT"]
        defer { if let before { setenv("ANNOTATE_SESSIONS_ROOT", before, 1) } else { unsetenv("ANNOTATE_SESSIONS_ROOT") } }
        unsetenv("ANNOTATE_SESSIONS_ROOT")
        XCTAssertEqual(s.sessionsRootURL.path, "/somewhere/else")
        setenv("ANNOTATE_SESSIONS_ROOT", "/tmp/of-the-test", 1)
        XCTAssertEqual(s.sessionsRootURL.path, "/tmp/of-the-test")
    }
}
