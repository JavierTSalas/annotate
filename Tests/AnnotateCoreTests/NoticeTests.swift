import XCTest
@testable import AnnotateCore

/// The words and the rules of the notifications.
final class NoticeTests: XCTestCase {
    let session = "2026-12-17T18-12-40Z q4-forecast-review"

    private func minutes(_ count: Int64) -> Int64 { count * 60_000 }

    // MARK: The words

    func testARecordingThatStartsGivesItsTitleAndTheStartCue() {
        let notice = Notices.recordingStarted(title: "Q4 forecast review", session: session)
        XCTAssertEqual(notice.line, "Recording · Q4 forecast review")
        XCTAssertEqual(notice.title, "Recording")
        XCTAssertEqual(notice.body, "Q4 forecast review")
        XCTAssertEqual(notice.kind, .recordingStarted)
        XCTAssertEqual(notice.cue, .start)
        XCTAssertEqual(notice.actions, [])
        XCTAssertEqual(notice.session, session)
        XCTAssertEqual(notice.eventID, "recording_started:\(session)")
    }

    func testARecordingWithNoTitleIsANewSession() {
        XCTAssertEqual(Notices.recordingStarted(title: nil, session: session).line, "Recording · New session")
        XCTAssertEqual(Notices.recordingStarted(title: "", session: session).line, "Recording · New session")
        XCTAssertEqual(Notices.recordingStarted(title: "  \n ", session: session).body, "New session")
        XCTAssertEqual(Notices.recordingStarted(title: " Budget\nreview ", session: session).body, "Budget review")
    }

    func testARecordingThatEndsGivesItsLengthItsMomentsAndTwoActions() {
        let notice = Notices.recordingEnded(durationMs: minutes(32) + 40_000, moments: 4, session: session)
        XCTAssertEqual(notice.line, "Saved · 32 min, 4 moments")
        XCTAssertEqual(notice.title, "Saved")
        XCTAssertEqual(notice.actions, [NoticeAction(id: "open", title: "Open"),
                                        NoticeAction(id: "show_in_finder", title: "Show in Finder")])
        XCTAssertEqual(notice.cue, .stop)
        XCTAssertEqual(notice.eventID, "recording_ended:\(session)")
        XCTAssertEqual(Notices.recordingEnded(durationMs: 45_000, moments: 1, session: session).line, "Saved · 45 s, 1 moment")
        XCTAssertEqual(Notices.recordingEnded(durationMs: minutes(65), moments: 0, session: session).line, "Saved · 1 h 5 min")
    }

    func testATranscriptWithNewWordsGivesTheirCountAndReview() {
        let notice = Notices.transcriptReady(newWords: 3, session: session)
        XCTAssertEqual(notice.line, "Transcript ready · 3 new words")
        XCTAssertEqual(notice.actions, [NoticeAction(id: "review", title: "Review")])
        XCTAssertEqual(notice.cue, .newWords)
        XCTAssertEqual(Notices.transcriptReady(newWords: 1, session: session).line, "Transcript ready · 1 new word")
    }

    func testATranscriptWithNoNewWordSaysSoAndHasNoCue() {
        let notice = Notices.transcriptReady(newWords: 0, session: session)
        XCTAssertEqual(notice.line, "Transcript ready · No new words")
        XCTAssertNil(notice.cue)
        XCTAssertEqual(notice.actions, [.open], "There is no word to review")
    }

    func testAnAgentThatFinishedGivesItsItemsAndItsOpenQuestions() {
        let notice = Notices.agentFinished(agent: "Claude Code", items: 4, openQuestions: 1, session: session)
        XCTAssertEqual(notice.line, "Claude Code finished: 4 items, 1 open question")
        XCTAssertEqual(notice.title, "Claude Code finished")
        XCTAssertEqual(notice.body, "4 items, 1 open question")
        XCTAssertNil(notice.cue)
        XCTAssertEqual(notice.eventID, "agent_finished:\(session)")
        func line(_ items: Int, _ questions: Int) -> String {
            Notices.agentFinished(agent: "Codex", items: items, openQuestions: questions, session: session).line
        }
        XCTAssertEqual(line(4, 0), "Codex finished: 4 items")
        XCTAssertEqual(line(1, 2), "Codex finished: 1 item, 2 open questions")
        XCTAssertEqual(line(0, 1), "Codex finished: 1 open question")
        XCTAssertEqual(line(0, 0), "Codex finished")
        XCTAssertEqual(Notices.agentFinished(agent: " ", items: 2, openQuestions: 0, session: session).line,
                       "The agent finished: 2 items")
    }

    func testASyncThatFailedGivesTheReasonAndTheErrorCue() {
        let notice = Notices.syncFailed(reason: "Google Drive is full.", session: session)
        XCTAssertEqual(notice.line, "Sync failed · Google Drive is full.")
        XCTAssertEqual(notice.cue, .error)
        XCTAssertEqual(notice.session, session)
        XCTAssertEqual(notice.eventID, "sync_failed:\(session)")
        XCTAssertEqual(Notices.syncFailed(reason: "", session: nil).line, "Sync failed")
        XCTAssertEqual(Notices.syncFailed(reason: "Offline.", session: nil).eventID, "", "No session: the event has no name")
        XCTAssertEqual(Notices.syncFailed(reason: "Offline.", session: nil, event: "run-7").eventID, "sync_failed:run-7")
    }

    func testASyncThatIsDoneGivesTheCountOfSessions() {
        XCTAssertEqual(Notices.syncDone(sessions: 3).line, "Synced · 3 sessions")
        XCTAssertEqual(Notices.syncDone(sessions: 1).line, "Synced · 1 session")
        XCTAssertEqual(Notices.syncDone(sessions: 0).line, "Synced · Up to date")
        XCTAssertNil(Notices.syncDone(sessions: 3).cue)
        XCTAssertNil(Notices.syncDone(sessions: 3).session)
        XCTAssertEqual(Notices.syncDone(sessions: 3).eventID, "")
        XCTAssertEqual(Notices.syncDone(sessions: 3, event: "run-7").eventID, "sync_done:run-7")
    }

    func testEachKindHasItsCue() {
        let cues: [NoticeKind: Cue?] = [
            .recordingStarted: Notices.recordingStarted(title: "A", session: session).cue,
            .recordingEnded: Notices.recordingEnded(durationMs: 1, moments: 0, session: session).cue,
            .transcriptReady: Notices.transcriptReady(newWords: 2, session: session).cue,
            .syncDone: Notices.syncDone(sessions: 1).cue,
            .syncFailed: Notices.syncFailed(reason: "No", session: nil).cue,
            .agentFinished: Notices.agentFinished(agent: "A", items: 1, openQuestions: 0, session: session).cue,
            .newWords: Notices.newWords(["Rummage"]).cue,
        ]
        let expected: [NoticeKind: Cue?] = [
            .recordingStarted: .start, .recordingEnded: .stop, .transcriptReady: .newWords,
            .syncDone: nil, .syncFailed: .error, .agentFinished: nil, .newWords: .newWords,
        ]
        XCTAssertEqual(cues, expected)
        XCTAssertEqual(cues.count, NoticeKind.allCases.count)
    }

    func testADurationIsShortAndPlain() {
        XCTAssertEqual(Notices.duration(0), "1 s")
        XCTAssertEqual(Notices.duration(-5_000), "1 s")
        XCTAssertEqual(Notices.duration(400), "1 s")
        XCTAssertEqual(Notices.duration(45_000), "45 s")
        XCTAssertEqual(Notices.duration(59_999), "59 s")
        XCTAssertEqual(Notices.duration(60_000), "1 min")
        XCTAssertEqual(Notices.duration(minutes(32)), "32 min")
        XCTAssertEqual(Notices.duration(minutes(32) + 59_000), "32 min")
        XCTAssertEqual(Notices.duration(minutes(60)), "1 h")
        XCTAssertEqual(Notices.duration(minutes(65)), "1 h 5 min")
        XCTAssertEqual(Notices.duration(minutes(125) + 30_000), "2 h 5 min")
    }

    func testTheKindsHaveSnakeCaseNames() {
        XCTAssertEqual(NoticeKind.allCases.map(\.rawValue),
                       ["recording_started", "recording_ended", "transcript_ready", "sync_done", "sync_failed", "agent_finished",
                        "new_words"])
    }

    // MARK: The settings

    func testTheDefaultsAllowAllKindsButSyncDone() {
        let settings = NoticeSettings()
        XCTAssertEqual(NoticeKind.allCases.filter(settings.allows),
                       [.recordingStarted, .recordingEnded, .transcriptReady, .syncFailed, .agentFinished, .newWords])
        XCTAssertTrue(settings.sounds)
        XCTAssertEqual(settings.volume, 0.5)
        XCTAssertEqual(Cue.allCases.filter(settings.plays), [.start, .stop, .newWords, .error, .done])
    }

    func testASwitchChangesOneKindOrOneCue() {
        var settings = NoticeSettings()
        settings.kinds[NoticeKind.syncDone.rawValue] = true
        settings.kinds[NoticeKind.agentFinished.rawValue] = false
        settings.cues[Cue.moment.rawValue] = true
        settings.cues[Cue.newWords.rawValue] = false
        XCTAssertTrue(settings.allows(.syncDone))
        XCTAssertFalse(settings.allows(.agentFinished))
        XCTAssertTrue(settings.allows(.recordingStarted))
        XCTAssertTrue(settings.plays(.moment))
        XCTAssertFalse(settings.plays(.newWords))
        XCTAssertTrue(settings.plays(.start))
        settings.sounds = false
        XCTAssertEqual(Cue.allCases.filter(settings.plays), [], "The main switch stops all cues")
        XCTAssertTrue(settings.allows(.recordingStarted), "The banners do not depend on the sounds")
    }

    func testTheSettingsMakeTheRoundTripWithEachCoder() throws {
        var settings = NoticeSettings()
        settings.kinds = ["sync_done": true, "recording_started": false]
        settings.cues = ["new_words": false, "moment": true]
        settings.sounds = false
        settings.volume = 0.8
        let plain = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(NoticeSettings.self, from: plain), settings)
        // The coder of the app converts keys to and from snake_case. The raw values stay as they are.
        let snake = try AnnotateJSON.encoder(pretty: false).encode(settings)
        let text = String(decoding: snake, as: UTF8.self)
        XCTAssertTrue(text.contains("\"recording_started\":false"), text)
        XCTAssertTrue(text.contains("\"new_words\":false"), text)
        let back = try AnnotateJSON.decoder().decode(NoticeSettings.self, from: snake)
        XCTAssertEqual(back, settings)
        XCTAssertFalse(back.allows(.recordingStarted))
        XCTAssertFalse(back.plays(.newWords))
    }

    func testOldJSONWithMissingKeysTakesTheDefaults() throws {
        let empty = try JSONDecoder().decode(NoticeSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, NoticeSettings())
        let old = #"{"sounds": false, "kinds": {"sync_done": true}}"#
        for decoder in [JSONDecoder(), AnnotateJSON.decoder()] {
            let settings = try decoder.decode(NoticeSettings.self, from: Data(old.utf8))
            XCTAssertFalse(settings.sounds)
            XCTAssertEqual(settings.volume, 0.5)
            XCTAssertEqual(settings.cues, [:])
            XCTAssertTrue(settings.allows(.syncDone))
            XCTAssertTrue(settings.allows(.syncFailed))
        }
    }

    func testAVolumeOutsideItsRangeIsBroughtBack() throws {
        let loud = try JSONDecoder().decode(NoticeSettings.self, from: Data(#"{"volume": 4}"#.utf8))
        XCTAssertEqual(loud.volume, 1)
        let negative = try JSONDecoder().decode(NoticeSettings.self, from: Data(#"{"volume": -1}"#.utf8))
        XCTAssertEqual(negative.volume, 0)
    }

    func testKeysInCamelCaseAreReadAsTheRawValues() throws {
        let json = #"{"kinds": {"recordingStarted": false}, "cues": {"newWords": false}}"#
        let settings = try JSONDecoder().decode(NoticeSettings.self, from: Data(json.utf8))
        XCTAssertFalse(settings.allows(.recordingStarted))
        XCTAssertFalse(settings.plays(.newWords))
        XCTAssertEqual(settings.kinds, ["recording_started": false])
    }

    // MARK: The gate

    func testOneEventGetsOneBanner() {
        var gate = NoticeGate()
        let settings = NoticeSettings()
        let started = Notices.recordingStarted(title: "Q4 forecast review", session: session)
        XCTAssertEqual(gate.deliver(started, settings: settings, windowInFront: false), .banner)
        XCTAssertEqual(gate.deliver(started, settings: settings, windowInFront: false), .none)
        XCTAssertEqual(gate.deliver(started, settings: settings, windowInFront: true), .none)
        // Another kind for the same session is another event. Another session is another event.
        let ended = Notices.recordingEnded(durationMs: 60_000, moments: 2, session: session)
        XCTAssertEqual(gate.deliver(ended, settings: settings, windowInFront: false), .banner)
        let other = Notices.recordingStarted(title: "Q4 forecast review", session: "another session")
        XCTAssertEqual(gate.deliver(other, settings: settings, windowInFront: false), .banner)
    }

    func testTheWindowInFrontGetsAToast() {
        var gate = NoticeGate()
        let notice = Notices.transcriptReady(newWords: 3, session: session)
        XCTAssertEqual(gate.deliver(notice, settings: NoticeSettings(), windowInFront: true), .toast)
        XCTAssertEqual(gate.deliver(notice, settings: NoticeSettings(), windowInFront: false), .none, "The toast was the one notice")
    }

    func testAKindThatIsSwitchedOffGivesNothing() {
        var gate = NoticeGate()
        var settings = NoticeSettings()
        let done = Notices.syncDone(sessions: 2, event: "run-1")
        XCTAssertEqual(gate.deliver(done, settings: settings, windowInFront: false), .none, "Sync done is off by default")
        XCTAssertEqual(gate.deliver(done, settings: settings, windowInFront: true), .none)
        // A notice that was held back is not counted: it can come when its kind is switched on.
        settings.kinds[NoticeKind.syncDone.rawValue] = true
        XCTAssertEqual(gate.deliver(done, settings: settings, windowInFront: false), .banner)
        XCTAssertEqual(gate.deliver(done, settings: settings, windowInFront: false), .none)
        settings.kinds[NoticeKind.syncFailed.rawValue] = false
        let failed = Notices.syncFailed(reason: "Offline.", session: session)
        XCTAssertEqual(gate.deliver(failed, settings: settings, windowInFront: false), .none)
    }

    func testAnEventWithNoNameIsLetThroughEachTime() {
        var gate = NoticeGate()
        var settings = NoticeSettings()
        settings.kinds[NoticeKind.syncDone.rawValue] = true
        let done = Notices.syncDone(sessions: 2)
        XCTAssertEqual(gate.deliver(done, settings: settings, windowInFront: false), .banner)
        XCTAssertEqual(gate.deliver(done, settings: settings, windowInFront: true), .toast)
    }

    func testTheGateRemembers200EventsAndForgetsTheOldest() {
        var gate = NoticeGate()
        let settings = NoticeSettings()
        func notice(_ number: Int) -> Notice {
            Notices.recordingStarted(title: "Session \(number)", session: "session-\(number)")
        }
        XCTAssertEqual(NoticeGate.memory, 200)
        for number in 0..<200 {
            XCTAssertEqual(gate.deliver(notice(number), settings: settings, windowInFront: false), .banner)
        }
        XCTAssertEqual(gate.deliver(notice(0), settings: settings, windowInFront: false), .none, "200 events are remembered")
        // Event 200 is number 201: the gate forgets event 0, the oldest.
        XCTAssertEqual(gate.deliver(notice(200), settings: settings, windowInFront: false), .banner)
        XCTAssertEqual(gate.deliver(notice(1), settings: settings, windowInFront: false), .none)
        XCTAssertEqual(gate.deliver(notice(200), settings: settings, windowInFront: false), .none)
        XCTAssertEqual(gate.deliver(notice(0), settings: settings, windowInFront: false), .banner, "Event 0 was forgotten")
        XCTAssertEqual(gate.deliver(notice(1), settings: settings, windowInFront: false), .banner, "Event 0 came back, so event 1 was forgotten")
    }
}
