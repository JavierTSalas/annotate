@testable import AnnotateCore
import Foundation
import XCTest

/// The staged dev build: its manifest, the offer, and the swap with real `/bin/sh`.
final class DevBuildTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("devbuild-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Manifest

    func testTheManifestOfTheStageScriptDecodes() throws {
        let json = """
        {"app": "/x/staged/Annotate.app", "branch": "main", "build": 431, "built_at": "2026-12-18T01:02:03Z",
         "changes": ["Pen writes over the window", "Panel closes"], "commit": "4b0139b", "version": "0.1.0"}
        """
        let b = try DevBuild.decode(Data(json.utf8))
        XCTAssertEqual(b.build, 431)
        XCTAssertEqual(b.commit, "4b0139b")
        XCTAssertEqual(b.changes.count, 2)
        XCTAssertEqual(b.summary, "Build 431 · 2 changes")
        XCTAssertEqual(try DevBuild.decode(b.encoded()), b)
    }

    func testOnlyANewerBuildOnDiskIsAnOffer() {
        let b = build(431, changes: [])
        XCTAssertTrue(b.isOffer(installedBuild: 430, exists: { _ in true }))
        XCTAssertFalse(b.isOffer(installedBuild: 431, exists: { _ in true }), "The same build is no offer")
        XCTAssertFalse(b.isOffer(installedBuild: 432, exists: { _ in true }), "An older build is no offer")
        XCTAssertFalse(b.isOffer(installedBuild: 430, exists: { _ in false }), "An installed build is gone from staging")
        XCTAssertEqual(b.summary, "Build 431")
        XCTAssertEqual(build(431, changes: ["a"]).summary, "Build 431 · 1 change")
    }

    func testABrokenManifestIsNoOffer() throws {
        let url = folder.appendingPathComponent("latest.json")
        try Data("{".utf8).write(to: url)
        XCTAssertNil(DevBuild.read(url))
        XCTAssertNil(DevBuild.read(folder.appendingPathComponent("none.json")))
    }

    func testTheFolderIsInApplicationSupport() {
        let home = URL(fileURLWithPath: "/Users/me")
        XCTAssertEqual(DevBuild.manifestURL(home: home).path, "/Users/me/Library/Application Support/Annotate/Dev Builds/latest.json")
    }

    func testTheManifestNamesItsStageScript() throws {
        let json = """
        {"app": "/x/Annotate.app", "branch": "main", "build": 442, "built_at": "2026-12-18T01:02:03Z",
         "changes": [], "commit": "f6a5cfe", "version": "0.1.0", "stage": "/src/scripts/dev/stage.sh"}
        """
        XCTAssertEqual(try DevBuild.decode(Data(json.utf8)).stage, "/src/scripts/dev/stage.sh")
    }

    // MARK: Agent

    func testTheAgentFileRunsStageEveryTwoMinutesAndNamesItsScript() throws {
        let agent = DevAgent(stage: "/Users/me/annotate/scripts/dev/stage.sh", log: "/tmp/stage.log")
        let data = try agent.plist()
        let doc = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(doc["Label"] as? String, "app.annotate.devbuilds")
        XCTAssertEqual(doc["StartInterval"] as? Int, 120)
        XCTAssertEqual(doc["ProgramArguments"] as? [String], ["/bin/bash", "/Users/me/annotate/scripts/dev/stage.sh"])
        XCTAssertEqual(DevAgent.stageScript(inPlist: data), "/Users/me/annotate/scripts/dev/stage.sh")
        XCTAssertNil(DevAgent.stageScript(inPlist: Data("nope".utf8)))
        XCTAssertEqual(DevAgent.plistURL(home: URL(fileURLWithPath: "/Users/me")).path,
                       "/Users/me/Library/LaunchAgents/app.annotate.devbuilds.plist")
    }

    func testTheLastLogLineSkipsCompilerNoise() {
        let arrow = "\u{1B}[1;38;2;255;91;69m==>\u{1B}[0m "
        let log = "\(arrow)Build f6a5cfe\nBuilding for production...\n[4/7] Write swift-version\n\(arrow)Staged build 442 (f6a5cfe) in 47 s. Annotate shows \"Update ready\".\n\n"
        XCTAssertEqual(DevAgent.lastLine(ofLog: log), "Staged build 442 (f6a5cfe) in 47 s. Annotate shows \"Update ready\".")
        XCTAssertNil(DevAgent.lastLine(ofLog: ""))
    }

    // MARK: Swap

    func testTheSwapInstallsTheStagedBuildAndKeepsTheOldOne() throws {
        let s = try setUpSwap(newTeam: "DevID A2LAPWN3B9", oldTeam: "DevID A2LAPWN3B9")
        XCTAssertEqual(try run(s.command), 0)
        XCTAssertEqual(try version(s.installed), "new")
        XCTAssertEqual(try version(s.previous), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: s.staged))
        XCTAssertEqual(try opened().count, 2, "Started, then brought to the desktop in view")
        XCTAssertEqual(Set(try opened()), [s.installed])
    }

    func testAnotherCertificateOfTheSameTeamChangesNothingAndStartsTheOldCopy() throws {
        // An Apple Development build of the same team would lose the grants of the person.
        let s = try setUpSwap(newTeam: "AppleDev A2LAPWN3B9", oldTeam: "DevID A2LAPWN3B9")
        XCTAssertEqual(try run(s.command), 1)
        XCTAssertEqual(try version(s.installed), "old")
        XCTAssertEqual(try version(s.staged), "new")
        XCTAssertEqual(try opened(), [s.installed], "The old copy starts again")
    }

    func testAnUnsignedBuildChangesNothing() throws {
        let s = try setUpSwap(newTeam: "", oldTeam: "")
        XCTAssertEqual(try run(s.command), 1, "Two builds with no team are no match")
        XCTAssertEqual(try version(s.installed), "old")
    }

    func testAMissingBuildChangesNothing() throws {
        var s = try setUpSwap(newTeam: "T", oldTeam: "T")
        s.staged = folder.appendingPathComponent("gone/Annotate.app").path
        XCTAssertEqual(try run(s.command), 1)
        XCTAssertEqual(try version(s.installed), "old")
    }

    func testPathsWithQuotesAndSpacesAreSafe() throws {
        let s = try setUpSwap(newTeam: "T", oldTeam: "T", name: "Dev Builds/it's")
        XCTAssertEqual(try run(s.command), 0)
        XCTAssertEqual(try version(s.installed), "new")
    }

    #if os(macOS)
    /// The real codesign: the requirement check must parse, pass for the same code and refuse other code.
    func testTheRealCodesignAcceptsTheSameCodeAndRefusesOtherCode() throws {
        let files = FileManager.default
        func bundle(_ path: String, _ source: String) throws -> URL {
            let app = folder.appendingPathComponent(path)
            let macOS = app.appendingPathComponent("Contents/MacOS")
            try files.createDirectory(at: macOS, withIntermediateDirectories: true)
            try files.copyItem(atPath: source, toPath: macOS.appendingPathComponent("Fake").path)
            let plist = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict>"
                + "<key>CFBundleExecutable</key><string>Fake</string><key>CFBundleIdentifier</key><string>test.devswap</string></dict></plist>"
            try Data(plist.utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
            XCTAssertEqual(try run("/usr/bin/codesign --force --sign - \(RestartScript.quoted(app.path)) 2>/dev/null"), 0)
            return app
        }
        let installed = try bundle("Applications/Annotate.app", "/usr/bin/true")
        let same = try bundle("Dev Builds/staged/Annotate.app", "/usr/bin/true")
        var swap = DevSwap(staged: same.path, installed: installed.path,
                           previous: folder.appendingPathComponent("Dev Builds/previous/Annotate.app").path)
        swap.tools.open = try tool("open", "exit 0")
        swap.tools.logger = try tool("logger", "exit 0")
        XCTAssertEqual(try run(swap.command), 0, "The same ad hoc code meets its own requirement")
        XCTAssertTrue(files.fileExists(atPath: folder.appendingPathComponent("Dev Builds/previous/Annotate.app").path))

        let other = try bundle("Dev Builds/staged2/Annotate.app", "/usr/bin/false")
        swap.staged = other.path
        XCTAssertEqual(try run(swap.command), 1, "Other ad hoc code does not meet the requirement")
        XCTAssertTrue(files.fileExists(atPath: other.path), "Nothing moved")
    }
    #endif

    // MARK: Helpers

    private func build(_ n: Int, changes: [String]) -> DevBuild {
        DevBuild(version: "0.1.0", build: n, commit: "abc1234", branch: "main",
                 builtAt: Date(timeIntervalSince1970: 0), changes: changes, app: "/x/Annotate.app")
    }

    /// Two fake app bundles: a file `team` holds the team, `version` the build.
    private func setUpSwap(newTeam: String, oldTeam: String, name: String = "Dev Builds") throws -> DevSwap {
        let files = FileManager.default
        let dev = folder.appendingPathComponent(name)
        let staged = dev.appendingPathComponent("staged/Annotate.app")
        let installed = folder.appendingPathComponent("Applications/Annotate.app")
        for (app, team, v) in [(staged, newTeam, "new"), (installed, oldTeam, "old")] {
            try files.createDirectory(at: app, withIntermediateDirectories: true)
            try Data(team.utf8).write(to: app.appendingPathComponent("team"))
            try Data(v.utf8).write(to: app.appendingPathComponent("version"))
        }
        var swap = DevSwap(staged: staged.path, installed: installed.path,
                           previous: dev.appendingPathComponent("previous/Annotate.app").path)
        // --verify --deep --strict APP: signed when `team` is not empty.
        // -d -r- APP: prints the requirement. --verify -R =REQ APP: APP's requirement is REQ.
        swap.tools.codesign = try tool("codesign", """
        case "$1" in
        -d) [ -s "$3/team" ] && printf 'Executable=x\\ndesignated => leaf %s\\n' "$(cat "$3/team")"; exit 0 ;;
        --verify) case "$2" in
            -R) want="${3#=}"; [ -s "$4/team" ] && [ "leaf $(cat "$4/team")" = "$want" ]; exit $? ;;
            *) [ -s "$4/team" ]; exit $? ;;
            esac ;;
        esac
        exit 2
        """)
        swap.tools.open = try tool("open", "[ \"$1\" = -n ] && shift; printf '%s\\n' \"$1\" >> \(RestartScript.quoted(folder.appendingPathComponent("opened").path))")
        swap.tools.logger = try tool("logger", "exit 0")
        return swap
    }

    private func tool(_ name: String, _ body: String) throws -> String {
        let url = folder.appendingPathComponent("bin-\(name)")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private func version(_ app: String) throws -> String {
        try String(contentsOfFile: app + "/version", encoding: .utf8)
    }

    private func opened() throws -> [String] {
        let text = (try? String(contentsOf: folder.appendingPathComponent("opened"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    private func run(_ script: String) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }
}
