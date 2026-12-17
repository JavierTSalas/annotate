import AnnotateCore
import XCTest

/// The settings keys behind the notices, the new-words notice, the words diff and the cue timing.
final class NoticeWiringTests: XCTestCase {
    func testTheSettingsKeysDriveTheNotices() {
        var s = AnnotateSettings()
        XCTAssertEqual(NoticeKind.allCases.filter(s.notices.allows),
                       [.recordingStarted, .recordingEnded, .transcriptReady, .syncFailed, .agentFinished, .newWords])
        XCTAssertEqual(Cue.allCases.filter(s.notices.plays), [.start, .stop, .newWords, .error, .done])
        XCTAssertEqual(s.notices.volume, 0.5)
        s.notifyRecording = false
        s.notifyNewWords = false
        s.soundOnMoment = true
        XCTAssertFalse(s.notices.allows(.recordingStarted))
        XCTAssertFalse(s.notices.allows(.recordingEnded))
        XCTAssertFalse(s.notices.allows(.newWords))
        XCTAssertTrue(s.notices.plays(.moment))
        s.soundVolume = 0
        XCTAssertEqual(Cue.allCases.filter(s.notices.plays), [], "volume 0 is silence")
        s.soundVolume = 80
        s.soundCues = false
        XCTAssertEqual(Cue.allCases.filter(s.notices.plays), [])
    }

    func testTheNewWordsNotice() {
        let n = Notices.newWords(["Rummage", "kubectl", "Dana Ruiz"])
        XCTAssertEqual(n.line, "New words · Rummage, kubectl, Dana Ruiz")
        XCTAssertEqual(n.actions, [.review])
        XCTAssertEqual(n.cue, .newWords)
        XCTAssertEqual(Notices.newWords(["a", "b", "c", "d", "e"]).body, "a, b, c and 2 more")
        XCTAssertEqual(Notices.newWords(["kubectl", "Rummage"]).eventID, Notices.newWords(["Rummage", "kubectl"]).eventID)
        var gate = NoticeGate()
        let settings = NoticeSettings()
        XCTAssertEqual(gate.deliver(Notices.newWords(["x"]), settings: settings, windowInFront: false), .banner)
        XCTAssertEqual(gate.deliver(Notices.newWords(["x"]), settings: settings, windowInFront: false), .none)
    }

    func testDictionaryNews() {
        let now = UTCStamp.now()
        var before = SmartDictionary()
        before.terms = [DictionaryTerm(text: "HubSpot", firstSeen: now),
                        DictionaryTerm(text: "Gone", state: .ignored, firstSeen: now)]
        var after = before
        after.terms += [DictionaryTerm(text: "Rummage", state: .suggested, firstSeen: now),
                        DictionaryTerm(text: "kubectl", sources: [.init(source: .agent)], firstSeen: now, addedBy: "claude"),
                        DictionaryTerm(text: "Typed", firstSeen: now, addedBy: DictionaryActor.personName),
                        DictionaryTerm(text: "Demo", firstSeen: now, demo: true),
                        DictionaryTerm(text: "Nope", state: .ignored, firstSeen: now)]
        XCTAssertEqual(DictionaryNews.newWords(before: before, after: after), ["Rummage", "kubectl"])
        XCTAssertEqual(DictionaryNews.newWords(before: after, after: after), [])
    }

    func testTheStartCueEndsBeforeCaptureStarts() {
        let start = CueSynth.render(.start).durationMs
        XCTAssertEqual(CueTiming.durationMs(.start), start)
        XCTAssertEqual(CueTiming.waitBeforeCaptureMs(.start), start + CueTiming.drainMs)
        XCTAssertLessThan(CueTiming.waitBeforeCaptureMs(.start), 500, "Record must still feel at once")
    }
}
