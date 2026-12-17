import Foundation

/// `NoticeSettings` from the keys of `settings.json`, so that `annotate settings` and
/// Settings > Sounds & banners change the same values.
///
/// - `notify_recording`: recording started and recording ended.
/// - `notify_transcript`: transcript ready. `notify_new_words`: new words.
/// - `notify_sync_failure`: sync failed. "Sync done" stays off and "agent finished" stays on.
/// - `sound_cues`, `sound_volume` (0 to 100) and `sound_on_moment` (the moment tick).
extension AnnotateSettings {
    public var notices: NoticeSettings {
        var n = NoticeSettings()
        n.kinds = [
            NoticeKind.recordingStarted.rawValue: notifyRecording,
            NoticeKind.recordingEnded.rawValue: notifyRecording,
            NoticeKind.transcriptReady.rawValue: notifyTranscript,
            NoticeKind.newWords.rawValue: notifyNewWords,
            NoticeKind.syncFailed.rawValue: notifySyncFailure,
        ]
        n.sounds = soundCues && soundVolume > 0
        n.volume = Double(max(0, min(100, soundVolume))) / 100
        n.cues = [Cue.moment.rawValue: soundOnMoment]
        return n
    }
}

/// The words that the dictionary learned between two reads of it.
public enum DictionaryNews {
    /// Terms that are now suggested or active and were not before. A word that the
    /// person typed is not news to them, and the demo is not news either.
    public static func newWords(before: SmartDictionary, after: SmartDictionary) -> [String] {
        let known = Set(before.terms.filter { $0.state != .ignored }.map(\.id))
        return after.terms
            .filter { $0.state != .ignored && !known.contains($0.id) }
            .filter { $0.addedBy != DictionaryActor.personName && $0.demo != true }
            .map(\.text)
    }
}
