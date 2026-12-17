import AnnotateCore
import AVFoundation
import Foundation

/// Plays the short sounds of Annotate, made in memory by `CueSynth.wav`: no file to find, the same bytes on each Mac.
///
/// No sound comes out during automated tests or the hand pass: under XCTest, with
/// `ANNOTATE_SILENT`, with synthetic capture, or with a test settings file, support folder or sessions folder.
/// Then the player only writes down what it would play, and keeps its timing.
@MainActor
final class CuePlayer {
    static let shared = CuePlayer()

    /// Why no sound comes out. Nil when sounds can play.
    let silencedBecause: String?
    /// What played or would have played, newest last, at most 50. The tests read it.
    private(set) var log: [Cue] = []
    private var players: [Cue: AVAudioPlayer] = [:]
    private let settings: @MainActor () -> AnnotateSettings

    init(environment: [String: String] = ProcessInfo.processInfo.environment,
         settings: @escaping @MainActor () -> AnnotateSettings = { SettingsStore.shared.settings }) {
        silencedBecause = Self.silenceReason(environment)
        self.settings = settings
    }

    nonisolated static func silenceReason(_ env: [String: String],
                                          processName: String = ProcessInfo.processInfo.processName,
                                          testingLoaded: Bool = NSClassFromString("XCTestCase") != nil) -> String? {
        if let v = env["ANNOTATE_SILENT"], !v.isEmpty, v != "0" { return "ANNOTATE_SILENT is set" }
        if testingLoaded || env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil
            || processName == "xctest" || processName.hasSuffix("PackageTests") || processName == "swiftpm-testing-helper" {
            return "a test runs"
        }
        if env["ANNOTATE_CAPTURE_SOURCE"] == "synthetic" { return "the capture source is synthetic" }
        if env["ANNOTATE_SETTINGS_FILE"] != nil || env["ANNOTATE_SESSIONS_ROOT"] != nil || env["ANNOTATE_SUPPORT_DIR"] != nil {
            return "a test folder is in use"
        }
        return nil
    }

    /// Loads the start and stop sounds, so that Record does not wait for a decoder.
    func prepare() {
        guard silencedBecause == nil else { return }
        for cue in [Cue.start, .stop] { _ = player(cue) }
    }

    /// Plays the start cue and returns when it is over and has left the speakers,
    /// so that the capture can start. `SessionHost.beforeCapture` calls it.
    func playStart() async {
        let ms = play(.start)
        if ms > 0 { await wait(ms + CueTiming.drainMs) }
    }

    /// The capture has stopped: the stop cue cannot be in the recording. `SessionHost.afterCapture` calls it.
    func playStop() { play(.stop) }

    /// Waits while a cue sounds. Tests replace it.
    var wait: @MainActor (Int) async -> Void = { ms in try? await Task.sleep(for: .milliseconds(ms)) }

    /// Plays the cue when the settings allow it. Returns how long it sounds, in ms: 0 when nothing played.
    @discardableResult
    func play(_ cue: Cue) -> Int {
        let notices = settings().notices
        guard notices.plays(cue) else { return 0 }
        return output(cue, volume: notices.volume)
    }

    /// The Preview buttons: plays when the person asks, even with cues off. The volume of Settings applies.
    @discardableResult
    func preview(_ cue: Cue) -> Int {
        output(cue, volume: settings().notices.volume)
    }

    private func output(_ cue: Cue, volume: Double) -> Int {
        log.append(cue)
        if log.count > 50 { log.removeFirst(log.count - 50) }
        // Silent: the same timing as a real sound, so that a hand pass runs as the app does.
        guard silencedBecause == nil else { return CueTiming.durationMs(cue) }
        guard let player = player(cue) else { return 0 }
        // A share of the Mac's volume.
        player.volume = Float(max(0, min(1, volume)))
        player.currentTime = 0
        return player.play() ? CueTiming.durationMs(cue) : 0
    }

    private func player(_ cue: Cue) -> AVAudioPlayer? {
        if let p = players[cue] { return p }
        guard let p = try? AVAudioPlayer(data: CueSynth.wav(cue), fileTypeHint: AVFileType.wav.rawValue) else {
            NSLog("Annotate: the \(cue.rawValue) sound did not load")
            return nil
        }
        p.prepareToPlay()
        players[cue] = p
        return p
    }
}
