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

    @ObservationIgnored private var timer: Timer?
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
