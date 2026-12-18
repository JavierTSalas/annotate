import AnnotateCore
import AppKit
import os

/// Watches for a staged dev build and installs it on one click.
///
/// `scripts/dev/stage.sh` (or its LaunchAgent) writes the build and `latest.json`.
/// The panel of the menu bar and the sidebar show "Restart to update" while one waits.
@MainActor
@Observable
final class DevUpdates {
    static let shared = DevUpdates()

    /// The staged build that is newer than this one. Nil when none waits.
    private(set) var offer: DevBuild?
    /// The last failure, for the row. Nil when all went well.
    private(set) var problem: String?

    /// The build of this copy, from Info.plist.
    let installedBuild: Int = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    /// The commit of this copy, from Info.plist.
    let installedCommit: String = (Bundle.main.object(forInfoDictionaryKey: "ANNGitCommit") as? String) ?? ""

    /// Annotate checks for new main line builds every 2 minutes while it runs.
    private(set) var automatic = false
    /// The `stage.sh` the switch and "Check now" run. Nil when no build was ever staged on this Mac.
    private(set) var stageScript: String?
    /// The last line of the stage log, for example "Staged build 442 (f6a5cfe) in 47 s".
    private(set) var lastLog: String?
    /// A "Check now" run is in flight.
    private(set) var checking = false

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var checkTask: Process?
    @ObservationIgnored private var lastAutomaticRun: Date?
    @ObservationIgnored private let log = Logger(subsystem: "app.annotate.Annotate", category: "dev-updates")

    /// "Build 430 · cda0abe", for the footer.
    var installedText: String {
        let commit = installedCommit.prefix(7)
        return commit.isEmpty ? "Build \(installedBuild)" : "Build \(installedBuild) · \(commit)"
    }

    /// Reads `latest.json` now and every 15 s. Reading one small file costs nothing.
    func start() {
        guard timer == nil, AppLocation.isBundled else { return }
        removeOldAgent()
        refresh()
        tickAutomatic()
        let t = Timer(timeInterval: 15, repeats: true) { _ in
            MainActor.assumeIsolated {
                DevUpdates.shared.refresh()
                DevUpdates.shared.tickAutomatic()
            }
        }
        t.tolerance = 3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func refresh() {
        // Only an app bundle updates. Tests and `swift run` never see an offer.
        guard AppLocation.isBundled else { return }
        let found = DevBuild.read(DevBuild.manifestURL())
        let next = found.flatMap { $0.isOffer(installedBuild: installedBuild) ? $0 : nil }
        if next != offer { offer = next }
        refreshAutomatic(manifest: found)
    }

    // MARK: Automatic builds

    /// The switch "Build updates automatically". Annotate itself runs `stage.sh` every 2 minutes while it
    /// is open: no LaunchAgent, nothing in Login Items, and the work shows under Annotate's name.
    static let automaticKey = "devBuildsAutomatic"
    static let automaticInterval: TimeInterval = 120

    private func refreshAutomatic(manifest: DevBuild?) {
        let script = manifest?.stage ?? UserDefaults.standard.string(forKey: "devBuildsStageScript")
        let usable = script.flatMap { Self.isStageScript($0) ? $0 : nil }
        if usable != stageScript { stageScript = usable }
        let on = UserDefaults.standard.bool(forKey: Self.automaticKey)
        if on != automatic { automatic = on }
        let line = (try? String(contentsOf: DevAgent.logURL(), encoding: .utf8)).flatMap { DevAgent.lastLine(ofLog: String($0.suffix(4000))) }
        if line != lastLog { lastLog = line }
    }

    func setAutomatic(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.automaticKey)
        problem = nil
        log.notice("Automatic dev builds \(on ? "on" : "off", privacy: .public)")
        refresh()
        if on { checkNow() }
    }

    /// Runs one check now: `stage.sh` builds the newest main line if it is new. Quiet when nothing changed.
    func checkNow() {
        guard !checking, let stageScript else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [stageScript]
        if let out = try? FileHandle(forWritingTo: Self.ensuredLog()) {
            out.seekToEndOfFile()
            p.standardOutput = out
            p.standardError = out
        }
        p.qualityOfService = .utility
        p.terminationHandler = { _ in
            Task { @MainActor in
                DevUpdates.shared.checking = false
                DevUpdates.shared.checkTask = nil
                DevUpdates.shared.refresh()
            }
        }
        do { try p.run(); checking = true; checkTask = p } catch { problem = "The build did not start." }
    }

    /// Called by the 15 s timer: a check every 2 minutes while the switch is on.
    private func tickAutomatic() {
        guard automatic, !checking else { return }
        if let last = lastAutomaticRun, Date().timeIntervalSince(last) < Self.automaticInterval { return }
        lastAutomaticRun = Date()
        checkNow()
    }

    /// Only a `scripts/dev/stage.sh` in the home folder of the person, owned by them and not writable by others.
    static func isStageScript(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path + "/"
        guard url.path.hasPrefix(home), url.path.hasSuffix("/scripts/dev/stage.sh"),
              let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              (a[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let mode = (a[.posixPermissions] as? NSNumber)?.intValue, mode & 0o022 == 0 else { return false }
        return true
    }

    /// Removes the LaunchAgent of an earlier version. It showed as "bash" in Login Items.
    /// Its script path is kept, so the switch keeps working.
    func removeOldAgent() {
        let url = DevAgent.plistURL()
        guard let data = try? Data(contentsOf: url) else { return }
        if let script = DevAgent.stageScript(inPlist: data) {
            UserDefaults.standard.set(script, forKey: "devBuildsStageScript")
        }
        let label = "gui/\(getuid())/\(DevAgent.label)"
        // launchctl waits: not on the main thread.
        Task.detached(priority: .utility) {
            Self.launchctl(["bootout", label])
            try? FileManager.default.removeItem(at: url)
        }
        log.notice("Removed the old dev builds LaunchAgent")
    }

    private static func ensuredLog() -> URL {
        let url = DevAgent.logURL()
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        return url
    }

    @discardableResult
    private nonisolated static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// Quits, swaps the app for the staged build and starts it. Not during a recording.
    func install() {
        refresh()
        guard let offer else { return }
        if LiveApp.model?.session.isRecording ?? false {
            problem = "Stop the recording first."
            return
        }
        if SessionsWindow.shared?.state.demo.running != nil {
            problem = "An agent runs. Try again when it is done."
            return
        }
        problem = nil
        let installed = Bundle.main.bundleURL.path
        let previous = DevBuild.folder().appendingPathComponent("previous/Annotate.app").path
        let swap = DevSwap(staged: offer.app, installed: installed, previous: previous).command
        log.notice("Install dev build \(offer.build) from \(offer.commit, privacy: .public)")
        Onboarding.prepareForRestart()
        if !PermissionCenter.shared.relaunch(command: swap) {
            problem = "The update could not start."
        }
    }
}
