@testable import AnnotateCore
import SwiftUI
import XCTest
@testable import AnnotateApp

/// The cues and the banners, with fakes. No sound plays, no banner is posted and macOS is not asked.
@MainActor
final class NoticeAppTests: XCTestCase {
    final class Log { var events: [String] = [] }

    final class FakeCapture: SessionCapture {
        let log: Log
        var refuse = false
        init(log: Log) { self.log = log }

        func start(store: SessionStore) async throws {
            if refuse {
                log.events.append("capture refused")
                throw CocoaError(.featureUnsupported)
            }
            log.events.append("capture.start")
            _ = try store.recordingStarted(atMonotonicMs: MonotonicClock.nowMs(), widthPx: 2, heightPx: 2, codec: "h264")
        }

        func stop() async -> Int64? {
            log.events.append("capture.stop")
            return nil
        }
    }

    /// Settings says how each cue sounds. The words must be true when the notes change.
    func testTheWordsOfEachCueMatchItsNotes() {
        let numbers = ["One": 1, "Two": 2, "Three": 3]
        for cue in Cue.allCases {
            let notes = CueSynth.score(cue).notes.sorted { $0.atMs < $1.atMs }, words = cue.inWords
            XCTAssertEqual(words.split(separator: " ").first.flatMap { numbers[String($0)] }, notes.count, "\(cue): \(words)")
            let up = notes.last!.hz > notes.first!.hz, down = notes.last!.hz < notes.first!.hz
            XCTAssertEqual(words.contains("going up"), up, "\(cue): \(words)")
            if words.contains("going down") { XCTAssertTrue(down, "\(cue): \(words)") }
            if words.contains("low") { XCTAssertTrue(notes.allSatisfy { $0.hz < 440 }, "\(cue): \(words)") }
            if words.contains("high") { XCTAssertTrue(notes.allSatisfy { $0.hz > 880 }, "\(cue): \(words)") }
            XCTAssertNil(words.rangeOfCharacter(from: .decimalDigits), "no numbers: \(words)")
        }
    }

    /// A silent player that writes its waits into the log.
    private func player(_ log: Log, settings: AnnotateSettings = AnnotateSettings()) -> CuePlayer {
        let player = CuePlayer(environment: [:], settings: { settings })
        player.wait = { ms in log.events.append("wait \(ms)") }
        return player
    }

    /// The hooks as `PostSession.install` sets them.
    private func host(_ log: Log, capture: FakeCapture, player: CuePlayer) -> SessionHost {
        let host = SessionHost(root: tempFolder(), frames: PixelFrames(), config: AnnotationEngine.Config())
        host.capture = capture
        host.beforeCapture = {
            await player.playStart()
            log.events.append("start cue over")
        }
        host.afterCapture = {
            player.playStop()
            log.events.append("stop cue")
        }
        return host
    }

    /// The start cue is over before the capture starts, and the stop cue plays after the capture stopped.
    func testACueIsNeverInTheRecording() async {
        let log = Log()
        let cues = player(log)
        let host = host(log, capture: FakeCapture(log: log), player: cues)
        await host.startRecording(title: "Q4 forecast review")
        await host.stopRecording(reason: "bar")
        XCTAssertEqual(log.events, ["wait \(CueTiming.waitBeforeCaptureMs(.start))", "start cue over", "capture.start",
                                    "capture.stop", "stop cue"])
        XCTAssertEqual(cues.log, [.start, .stop])
        XCTAssertGreaterThan(CueTiming.waitBeforeCaptureMs(.start), CueTiming.durationMs(.start))
    }

    func testARefusedRecordingPlaysNoStopCue() async {
        let log = Log()
        let capture = FakeCapture(log: log)
        capture.refuse = true
        let cues = player(log)
        let host = host(log, capture: capture, player: cues)
        await host.startRecording()
        XCTAssertEqual(log.events, ["wait \(CueTiming.waitBeforeCaptureMs(.start))", "start cue over", "capture refused"])
        XCTAssertEqual(cues.log, [.start])
        XCTAssertFalse(host.isRecording)
    }

    func testSoundsOffMeansNoCueAndNoWait() async {
        let log = Log()
        var settings = AnnotateSettings()
        settings.soundCues = false
        let cues = player(log, settings: settings)
        await cues.playStart()
        cues.playStop()
        XCTAssertEqual(log.events, [])
        XCTAssertEqual(cues.log, [])
        // Preview plays when the person asks, even with sounds off. Silent in a test.
        XCTAssertEqual(cues.preview(.stop), CueTiming.durationMs(.stop))
        XCTAssertEqual(cues.log, [.stop])
    }

    /// The arrow keys and VoiceOver move the volume in steps of 5, inside 0 to 100.
    func testTheVolumeStepsWithTheKeyboard() {
        XCTAssertEqual(VolumeStep.apply(.rightArrow, to: 50), 55)
        XCTAssertEqual(VolumeStep.apply(.upArrow, to: 50), 55)
        XCTAssertEqual(VolumeStep.apply(.leftArrow, to: 50), 45)
        XCTAssertEqual(VolumeStep.apply(.downArrow, to: 0), 0)
        XCTAssertEqual(VolumeStep.apply(.rightArrow, to: 100), 100)
        XCTAssertEqual(VolumeStep.apply(.home, to: 70), 0)
        XCTAssertEqual(VolumeStep.apply(.end, to: 70), 100)
        XCTAssertNil(VolumeStep.apply(.space, to: 70))
        // A value off the grid, for example from `annotate settings set sound_volume 52`, snaps to it.
        XCTAssertEqual(VolumeStep.nudge(52, by: 1), 55)
        XCTAssertEqual(VolumeStep.nudge(52, by: -1), 50)
        XCTAssertEqual(VolumeStep.nudge(50, by: -1), 45)
    }

    func testThePlayerIsSilentInATest() {
        XCTAssertNil(CuePlayer.silenceReason([:], processName: "AnnotateApp", testingLoaded: false))
        XCTAssertNotNil(CuePlayer.silenceReason(["ANNOTATE_SILENT": "1"], processName: "AnnotateApp", testingLoaded: false))
        XCTAssertNotNil(CuePlayer.silenceReason(["ANNOTATE_CAPTURE_SOURCE": "synthetic"], processName: "AnnotateApp", testingLoaded: false))
        XCTAssertNotNil(CuePlayer.silenceReason(["ANNOTATE_SESSIONS_ROOT": "/tmp/x"], processName: "AnnotateApp", testingLoaded: false))
        XCTAssertNotNil(CuePlayer.silenceReason(["ANNOTATE_SUPPORT_DIR": "/tmp/x"], processName: "AnnotateApp", testingLoaded: false))
        XCTAssertNotNil(CuePlayer.silenceReason(["ANNOTATE_SETTINGS_FILE": "/tmp/x.json"], processName: "AnnotateApp", testingLoaded: false))
        XCTAssertEqual(CuePlayer.silenceReason([:], processName: "AnnotateApp", testingLoaded: true), "a test runs")
        XCTAssertNotNil(CuePlayer(environment: [:]).silencedBecause)
        XCTAssertNotNil(CuePlayer.shared.silencedBecause)
    }

    func testOneBannerPerEventAndAToastWhenTheWindowIsInFront() {
        let log = Log()
        let cues = player(log)
        let center = NoticeCenter(environment: [:], cues: { cues }, settings: { AnnotateSettings() })
        XCTAssertEqual(center.permission, .unavailable)
        center.windowInFront = { true }
        center.announce(Notices.recordingStarted(title: "Sync", session: "s"))
        center.announce(Notices.recordingStarted(title: "Sync", session: "s"))
        XCTAssertEqual(center.sent.map(\.line), ["Recording · Sync"])
        XCTAssertEqual(center.toast?.notice.line, "Recording · Sync")
        // Start and stop play around the capture, not here.
        XCTAssertEqual(cues.log, [])
        center.announce(Notices.newWords(["Rummage"]))
        center.announce(Notices.syncFailed(reason: "Google Drive is full.", session: "s"))
        XCTAssertEqual(cues.log, [.newWords, .error])
        center.closeToast()
        XCTAssertNil(center.toast)
        // The window is not in front: a banner, which a test never posts.
        center.windowInFront = { false }
        center.announce(Notices.transcriptReady(newWords: 0, session: "s"))
        XCTAssertNil(center.toast)
        XCTAssertEqual(center.sent.count, 4)
    }

    func testTheSwitchesOfSettingsHoldBannersBack() {
        var settings = AnnotateSettings()
        settings.notifyRecording = false
        let center = NoticeCenter(environment: [:], cues: { nil }, settings: { settings })
        center.windowInFront = { true }
        center.announce(Notices.recordingStarted(title: nil, session: "s"))
        XCTAssertTrue(center.sent.isEmpty)
        XCTAssertNil(center.toast)
    }

    /// "Saved" only for a session with a recording, with its length and moments.
    func testSavedComesFromTheSessionFolder() async throws {
        let log = Log()
        let host = host(log, capture: FakeCapture(log: log), player: player(log))
        var ended: URL?
        host.onSessionEnded = { ended = $0 }
        await host.startRecording(title: "Q4 forecast review")
        let folder = try XCTUnwrap(host.folder)
        let center = NoticeCenter(environment: [:], cues: { nil }, settings: { AnnotateSettings() })
        center.windowInFront = { true }
        center.recordingStarted(folder)
        XCTAssertEqual(center.sent.last?.line, "Recording · Q4 forecast review")
        await host.stopRecording(reason: "bar")
        center.recordingEnded(try XCTUnwrap(ended))
        XCTAssertEqual(center.sent.last?.title, "Saved")
        XCTAssertEqual(center.sent.last?.actions, [.open, .showInFinder])

        // A session with no recording: no "Saved".
        let empty = tempFolder()
        center.recordingEnded(empty)
        XCTAssertEqual(center.sent.count, 2)
    }

    func testWorkDoneNamesTheTranscriptAndTheFailedSync() {
        let center = NoticeCenter(environment: [:], cues: { nil }, settings: { AnnotateSettings() })
        center.windowInFront = { true }
        var outcome = PostSession.Outcome(folder: URL(fileURLWithPath: "/tmp/notice-test/s1"))
        outcome.transcriptSegments = 12
        outcome.newWords = ["NoticeTestWordA", "NoticeTestWordB"]
        outcome.syncError = "Google Drive is full.\nMore lines"
        center.workDone(outcome)
        XCTAssertEqual(center.sent.map(\.line), ["Transcript ready · 2 new words", "Sync failed · Google Drive is full."])
        // A sync that waits for the Keychain has its own prompt.
        var keychain = PostSession.Outcome(folder: URL(fileURLWithPath: "/tmp/notice-test/s2"))
        keychain.syncError = "keychain"
        keychain.needsKeychain = true
        center.workDone(keychain)
        XCTAssertEqual(center.sent.count, 2)
    }

    func testEachNoticeHasACategory() {
        let ids = Set(NoticeCenter.categories.map(\.identifier))
        for notice in [BannerPreview.started, BannerPreview.saved, Notices.transcriptReady(newWords: 2, session: "s"),
                       Notices.transcriptReady(newWords: 0, session: "s"), Notices.newWords(["x"]),
                       Notices.syncFailed(reason: "x", session: "s"), Notices.syncDone(sessions: 1),
                       Notices.recovered(durationMs: 1_000, moments: 0, session: "s"),
                       Notices.recordingStarted(title: nil, session: "s", afterCrash: true),
                       Notices.recordingEnded(durationMs: 1_000, moments: 0, session: "s", afterCrash: true)] {
            XCTAssertTrue(ids.contains(NoticeCenter.category(notice.actions)), notice.line)
        }
        XCTAssertEqual(NoticeCenter.category([.open, .showInFinder]), "annotate.open+show_in_finder")
    }

    func testTheWordsWatchAnnouncesOnceWhenTheFileIsStill() throws {
        let store = DictionaryStore(url: tempFolder().appendingPathComponent("dictionary.json"))
        let watch = DictionaryWatch(store: store, interval: .seconds(3600))
        var announced: [[String]] = []
        watch.busy = { false }
        watch.announce = { announced.append($0) }
        watch.start()
        defer { watch.stop() }
        try store.update { try $0.add("Rummage", by: .agent("claude"), now: .now()) }
        watch.check()
        XCTAssertTrue(announced.isEmpty, "the file just changed: wait one look")
        watch.check()
        XCTAssertEqual(announced, [["Rummage"]])
        watch.check()
        XCTAssertEqual(announced.count, 1)
        // A transcript banner that named a word first keeps the watch from naming it again.
        XCTAssertEqual(watch.claim(["kubectl"]), ["kubectl"])
        try store.update { try $0.add("kubectl", by: .agent("claude"), now: .now()) }
        watch.check()
        watch.check()
        XCTAssertEqual(announced.count, 1)
    }
}
