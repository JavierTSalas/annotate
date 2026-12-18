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

    /// The LaunchAgent that stages new builds by itself is loaded.
    private(set) var automatic = false
    /// The `stage.sh` the switch and "Check now" run. Nil when no build was ever staged on this Mac.
    private(set) var stageScript: String?
    /// The last line of the stage log, for example "Staged build 442 (f6a5cfe) in 47 s".
    private(set) var lastLog: String?
    /// A "Check now" run is in flight.
    private(set) var checking = false

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var checkTask: Process?
    @ObservationIgnored private let log = Logger(subsystem: "app.annotate.Annotate", category: "dev-updates")

    /// "Build 430 · cda0abe", for the footer.
    var installedText: String {
        let commit = installedCommit.prefix(7)
        return commit.isEmpty ? "Build \(installedBuild)" : "Build \(installedBuild) · \(commit)"
    }

    /// Reads `latest.json` now and every 15 s. Reading one small file costs nothing.
    func start() {
        guard timer == nil else { return }
        refresh()
        let t = Timer(timeInterval: 15, repeats: true) { _ in
            MainActor.assumeIsolated { DevUpdates.shared.refresh() }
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

    private func refreshAutomatic(manifest: DevBuild?) {
        let plist = try? Data(contentsOf: DevAgent.plistURL())
        let script = plist.flatMap(DevAgent.stageScript(inPlist:)) ?? manifest?.stage
        let usable = script.flatMap { FileManager.default.isExecutableFile(atPath: $0) || FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        if usable != stageScript { stageScript = usable }
        // The file is the switch: auto.sh and this switch both write it on "on" and remove it on "off".
        let on = plist != nil
        if on != automatic { automatic = on }
        let line = (try? String(contentsOf: DevAgent.logURL(), encoding: .utf8)).flatMap { DevAgent.lastLine(ofLog: String($0.suffix(4000))) }
        if line != lastLog { lastLog = line }
    }

    /// Turns the LaunchAgent on or off. On writes its file and loads it; off unloads it and removes the file.
    func setAutomatic(_ on: Bool) {
        let url = DevAgent.plistURL()
        let target = "gui/\(getuid())"
        _ = Self.launchctl(["bootout", "\(target)/\(DevAgent.label)"])
        if on {
            guard let stageScript else { problem = "No build script on this Mac yet."; return }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: DevBuild.folder(), withIntermediateDirectories: true)
                try DevAgent(stage: stageScript, log: DevAgent.logURL().path).plist().write(to: url, options: .atomic)
            } catch {
                problem = "Could not write the LaunchAgent: \(error.localizedDescription)"
                return
            }
            if Self.launchctl(["bootstrap", target, url.path]) != 0 { problem = "launchctl did not load the LaunchAgent." }
            log.notice("Automatic dev builds on: \(stageScript, privacy: .public)")
        } else {
            try? FileManager.default.removeItem(at: url)
            log.notice("Automatic dev builds off")
        }
        refresh()
    }

    /// Builds the newest main line now: the LaunchAgent at once when it is on, else one run of stage.sh.
    func checkNow() {
        guard !checking else { return }
        if automatic {
            _ = Self.launchctl(["kickstart", "gui/\(getuid())/\(DevAgent.label)"])
            return
        }
        guard let stageScript else { return }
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
                DevUpdates.shared.refresh()
            }
        }
        do { try p.run(); checking = true; checkTask = p } catch { problem = "The build did not start." }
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
    private static func launchctl(_ args: [String]) -> Int32 {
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
