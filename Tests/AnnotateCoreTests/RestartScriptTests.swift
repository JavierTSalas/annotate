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
        let old = Process()
        old.executableURL = URL(fileURLWithPath: "/bin/sleep")
        old.arguments = ["0.7"]
        try old.run()
        let marker = folder.appendingPathComponent("started")
        let script = try self.script(pid: old.processIdentifier, copyRuns: false, marker: marker)

        let begin = Date()
        let helper = try start(script.text)
        // The test collects the old process, as macOS does for an app that ends.
        // Until then the process table keeps it, and `kill -0` still finds it.
        old.waitUntilExit()
        XCTAssertEqual(finish(helper), 0)
        let seconds = Date().timeIntervalSince(begin)
        XCTAssertGreaterThan(seconds, 0.6, "The script did not wait for the old copy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func testAnEndedProcessThatNobodyCollectedCountsAsEnded() throws {
        // This test process is alive, so `kill -0` finds it. `ps` reports state Z.
        let marker = folder.appendingPathComponent("started")
        var script = try self.script(pid: ProcessInfo.processInfo.processIdentifier, copyRuns: false, marker: marker)
        script.tools.ps = try tool("ps-ended", prints: "Z")

        XCTAssertEqual(try run(script.text), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "The script waited for a process that had ended")
    }

    func testTheScriptAsksForTheProcessOfThisUser() {
        let script = RestartScript(pid: 41, uid: 501, processName: "Annotate",
                                   start: RestartScript.open(bundle: "/Applications/Annotate.app"))
        XCTAssertTrue(script.text.contains("/bin/kill -0 41"))
        XCTAssertTrue(script.text.contains("/bin/ps -o state= -p 41"))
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
        var script = RestartScript(pid: pid, uid: 0, processName: "Annotate",
                                   start: "echo started > \(RestartScript.quoted(marker.path))")
        script.tools.pgrep = try tool("pgrep", exit: copyRuns ? 0 : 1)
        // A process that `kill -0` finds is in state S (it sleeps), if a test does not say another state.
        script.tools.ps = try tool("ps", prints: "S")
        return script
    }

    /// A stand-in for a tool: a shell file that prints a text and ends with a code.
    private func tool(_ name: String, prints text: String = "", exit code: Int = 0) throws -> String {
        let file = folder.appendingPathComponent(name)
        try "#!/bin/sh\necho '\(text)'\nexit \(code)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return RestartScript.quoted(file.path)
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

    private func run(_ text: String) throws -> Int32 {
        finish(try start(text))
    }

    private func start(_ text: String) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", text]
        try p.run()
        return p
    }

    /// Waits for the script. Ends it after 10 s, so a script that waits with no end fails the test.
    private func finish(_ p: Process) -> Int32 {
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
