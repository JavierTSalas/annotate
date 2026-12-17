@testable import AnnotateCore
import Foundation
import XCTest

/// Runs the restart helper with real `/bin/sh`, and stand-ins for `pgrep` and the start command.
final class RestartScriptTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("restart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testTheScriptStartsTheNewCopyAfterTheOldOneEnds() throws {
        let old = try endedProcess()
        let marker = folder.appendingPathComponent("started")
        let script = try self.script(pid: old, copyRuns: false, marker: marker)

        XCTAssertEqual(try run(script.text), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "The new copy did not start")
    }

    func testTheScriptStartsNoSecondCopy() throws {
        // macOS opened Annotate by itself, for example from "Quit & Reopen".
        let old = try endedProcess()
        let marker = folder.appendingPathComponent("started")
        let script = try self.script(pid: old, copyRuns: true, marker: marker)

        XCTAssertEqual(try run(script.text), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "A second copy started")
    }

    func testTheScriptWaitsForTheOldCopy() throws {
        let old = try orphan(seconds: 0.7)
        let marker = folder.appendingPathComponent("started")
        let script = try self.script(pid: old, copyRuns: false, marker: marker)

        let begin = Date()
        XCTAssertEqual(try run(script.text), 0)
        let seconds = Date().timeIntervalSince(begin)
        XCTAssertGreaterThan(seconds, 0.6, "The script did not wait for the old copy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func testTheScriptAsksForTheProcessOfThisUser() {
        let script = RestartScript(pid: 41, uid: 501, processName: "Annotate",
                                   start: RestartScript.open(bundle: "/Applications/Annotate.app"))
        XCTAssertTrue(script.text.contains("/bin/kill -0 41"))
        XCTAssertTrue(script.text.contains("/usr/bin/pgrep -x -U 501 'Annotate'"))
        XCTAssertTrue(script.text.hasSuffix("/usr/bin/open -n '/Applications/Annotate.app'"))
    }

    func testPathsWithQuotesAndSpacesAreSafe() {
        XCTAssertEqual(RestartScript.quoted("/Users/a b/It's.app"), "'/Users/a b/It'\\''s.app'")
        XCTAssertEqual(RestartScript.run(executable: "/tmp/x y/AnnotateApp"), "'/tmp/x y/AnnotateApp' >/dev/null 2>&1 &")
    }

    // MARK: Helpers

    /// A script with a stand-in for `pgrep` and a start command that writes a file.
    private func script(pid: Int32, copyRuns: Bool, marker: URL) throws -> RestartScript {
        let pgrep = folder.appendingPathComponent("pgrep")
        try "#!/bin/sh\nexit \(copyRuns ? 0 : 1)\n".write(to: pgrep, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pgrep.path)
        var script = RestartScript(pid: pid, uid: 0, processName: "Annotate",
                                   start: "echo started > \(RestartScript.quoted(marker.path))")
        script.tools.pgrep = RestartScript.quoted(pgrep.path)
        return script
    }

    /// The id of a process that has ended.
    private func endedProcess() throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "exit 0"]
        try p.run()
        p.waitUntilExit()
        return p.processIdentifier
    }

    /// Starts `sleep` as a process that is not a child of the test. A child
    /// that ended stays in the process table until the test collects it, and
    /// `kill -0` then still finds it.
    private func orphan(seconds: Double) throws -> Int32 {
        // The id goes to a file. A pipe would stay open until `sleep` ends.
        let file = folder.appendingPathComponent("pid-\(UUID().uuidString)")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "/bin/sleep \(seconds) >/dev/null 2>&1 </dev/null & echo $! > \(RestartScript.quoted(file.path))"]
        try p.run()
        // Do not wait for the shell: on Linux that wait ends only when `sleep` ends.
        let limit = Date().addingTimeInterval(5)
        while Date() < limit {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            if text.hasSuffix("\n"), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return pid }
            Thread.sleep(forTimeInterval: 0.01)
        }
        throw XCTSkip("The shell did not report the process id")
    }

    /// Runs the script. Ends it after 10 s, so a script that waits with no end fails the test.
    private func run(_ text: String) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", text]
        try p.run()
        let limit = Date().addingTimeInterval(10)
        while p.isRunning, Date() < limit { Thread.sleep(forTimeInterval: 0.02) }
        if p.isRunning {
            p.terminate()
            XCTFail("The script did not end in 10 s")
        }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
