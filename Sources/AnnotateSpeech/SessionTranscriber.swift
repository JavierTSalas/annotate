import AnnotateCore
import Foundation

/// One audio track copied out of a recording, ready for a recognizer.
public struct ExtractedAudio: Sendable, Equatable {
    /// A mono audio file in a temporary folder.
    public var url: URL
    /// Where the first sample sits in the recording, in milliseconds.
    public var startOffsetMs: Int64
    public var durationMs: Int64
    /// Highest absolute sample value, 0 to 1. Close to 0 means silence.
    public var peak: Float
    /// RMS level of each frame of `envelopeFrameMs`, from the start of the
    /// file. Used to find where speech really starts and ends in a line.
    public var envelope: [Float]
    public var envelopeFrameMs: Int

    public init(url: URL, startOffsetMs: Int64, durationMs: Int64, peak: Float,
                envelope: [Float] = [], envelopeFrameMs: Int = 20) {
        self.url = url
        self.startOffsetMs = startOffsetMs
        self.durationMs = durationMs
        self.peak = peak
        self.envelope = envelope
        self.envelopeFrameMs = envelopeFrameMs
    }

    /// A track that a disabled source filled with silence.
    public var isSilent: Bool { peak < 0.001 }
}

/// Copies one audio track of a media file to a mono file. The real one uses
/// AVFoundation. Tests use a fake.
public protocol AudioExtracting: Sendable {
    /// - Parameter audioTrackIndex: 1-based index among the audio tracks,
    ///   as in `AudioTrack.index`.
    func extract(from media: URL, audioTrackIndex: Int, to output: URL) async throws -> ExtractedAudio

    /// Copies a time range of an extracted file to a new file.
    func slice(_ audio: URL, from start: Double, to end: Double, output: URL) throws -> URL
}

/// The tracks of one recording that the transcriber reads.
///
/// Tracks are chosen by `source` in the manifest, never by a fixed index.
/// Rules:
/// - The playback mix (`mix`) is never read: it repeats the other tracks.
/// - The microphone is speaker `me`. Every other source is speaker `others`.
/// - When a recording has a `meeting` track (the meeting app alone, for
///   example Google Meet in a browser), it is read for `others` in place of
///   `system`: system audio already contains the meeting, so reading both
///   would double each line, and the meeting track has no notification sounds
///   or music. If the meeting track is silent (the app was not found),
///   `system` is read instead.
/// - A recording with no track list is an early recording: track 1 is system
///   audio, track 2 is the microphone. New recordings use `AudioTrack.standard`.
public enum TrackPlan {
    /// One speaker side: the tracks to try, best first. The first track that
    /// is not silent is used.
    public struct Choice: Sendable, Equatable {
        public var speaker: Speaker
        public var tracks: [AudioTrack]
    }

    public static func choices(for recording: Recording) -> [Choice] {
        let listed = recording.audioTracks.isEmpty
            ? [AudioTrack(index: 1, source: .system, speaker: .others),
               AudioTrack(index: 2, source: .microphone, speaker: .me)]
            : recording.audioTracks
        let readable = listed.filter { $0.source != .mix }
        let mine = readable.filter { $0.source == .microphone }.sorted { $0.index < $1.index }
        let rank: (AudioTrack) -> Int = { $0.source == .meeting ? 0 : ($0.source == .system ? 2 : 1) }
        let theirs = readable.filter { $0.source != .microphone }
            .sorted { (rank($0), $0.index) < (rank($1), $1.index) }
        var out: [Choice] = []
        if !theirs.isEmpty { out.append(Choice(speaker: .others, tracks: theirs)) }
        if !mine.isEmpty { out.append(Choice(speaker: .me, tracks: mine)) }
        return out
    }

    /// The first track of each choice: what is read when no track is silent.
    public static func tracks(for recording: Recording) -> [AudioTrack] {
        choices(for: recording).compactMap(\.tracks.first).sorted { $0.index < $1.index }
    }

    /// The speaker for a track. The microphone is always `me`; every other
    /// source is `others`.
    public static func speaker(for track: AudioTrack) -> Speaker {
        track.source == .microphone ? .me : .others
    }
}

/// The original audio of each source, written by the recorder:
/// `raw/<recording stem>.<source>.caf`, 48 kHz float LPCM, channels as
/// captured. One file for each of system, microphone and meeting (never the
/// mix). Sample 0 is the first video frame, and a late start is padded with
/// silence, so line times need no offset. Sidecars never sync to Drive.
///
/// The transcriber reads a sidecar in place of the MP4 track when it exists,
/// and deletes the sidecars of the session once the transcript is saved.
/// The recorder deletes them when transcription is off or failed. The
/// recording may be compressed only after the sidecars are released.
public enum RawAudio {
    public static let folderName = "raw"

    public static func url(folder: URL, recording: Recording, source: AudioTrack.Source) -> URL {
        let stem = (recording.file as NSString).deletingPathExtension
        return folder.appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent("\(stem).\(source.rawValue).caf")
    }

    /// Deletes the sidecars of the given recordings, and the `raw` folder
    /// when it is empty. Call it only after the transcript is saved.
    @discardableResult
    public static func release(folder: URL, recordings: [Recording]) -> [String] {
        let fm = FileManager.default
        let dir = folder.appendingPathComponent(folderName, isDirectory: true)
        let stems = Set(recordings.map { ($0.file as NSString).deletingPathExtension + "." })
        let files = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { name in name.hasSuffix(".caf") && stems.contains { name.hasPrefix($0) } }
            .sorted()
        for name in files { try? fm.removeItem(at: dir.appendingPathComponent(name)) }
        if (try? fm.contentsOfDirectory(atPath: dir.path))?.isEmpty == true { try? fm.removeItem(at: dir) }
        return files
    }

    /// Raw audio is about 2 GB per hour. A `raw` folder that is older than
    /// `maxAge` is deleted even when no transcript succeeded; the recording
    /// still has its compressed tracks. Returns the session folders that
    /// were cleaned. The app calls it at launch; the CLI calls it before a
    /// session is transcribed.
    @discardableResult
    public static func pruneExpired(sessionsRoot: URL, maxAge: TimeInterval = 7 * 24 * 3600,
                                    now: Date = Date()) -> [String] {
        let fm = FileManager.default
        let sessions = (try? fm.contentsOfDirectory(at: sessionsRoot, includingPropertiesForKeys: nil)) ?? []
        var cleaned: [String] = []
        for session in sessions {
            let dir = session.appendingPathComponent(folderName, isDirectory: true)
            guard let attributes = try? fm.attributesOfItem(atPath: dir.path),
                  let created = attributes[.modificationDate] as? Date,
                  now.timeIntervalSince(created) > maxAge else { continue }
            if (try? fm.removeItem(at: dir)) != nil { cleaned.append(session.lastPathComponent) }
        }
        return cleaned.sorted()
    }
}

/// What one transcription run did.
public struct TranscriptionReport: Sendable, Codable, Equatable {
    public struct Track: Sendable, Codable, Equatable {
        public var recording: String
        public var index: Int
        public var source: String
        /// The file that was read: the raw sidecar or the recording.
        public var input: String
        public var speaker: Speaker
        public var audioMs: Int64
        /// Where the first sample sits in the recording. A large value shows a track that started late.
        public var startOffsetMs: Int64
        /// Highest sample level, 0 to 1. Near 0 is silence; near 1 can clip.
        public var peak: Float
        public var segments: Int
        public var skippedAsSilent: Bool
    }

    public var folder: String
    public var tracks: [Track]
    /// Segments after the echo lines were dropped.
    public var segments: Int
    public var audioMs: Int64
    public var elapsedMs: Int64
    /// Words that the dictionary put right.
    public var fixes: Int?
    /// Elapsed time divided by audio time. 0.1 means one hour takes six minutes.
    public var realTimeFactor: Double {
        audioMs > 0 ? Double(elapsedMs) / Double(audioMs) : 0
    }

    enum CodingKeys: String, CodingKey {
        case folder, tracks, segments, fixes, audioMs = "audio_ms", elapsedMs = "elapsed_ms", realTimeFactor = "real_time_factor"
    }

    public init(folder: String, tracks: [Track], segments: Int, audioMs: Int64, elapsedMs: Int64) {
        self.folder = folder
        self.tracks = tracks
        self.segments = segments
        self.audioMs = audioMs
        self.elapsedMs = elapsedMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        folder = try c.decode(String.self, forKey: .folder)
        tracks = try c.decode([Track].self, forKey: .tracks)
        segments = try c.decode(Int.self, forKey: .segments)
        audioMs = try c.decode(Int64.self, forKey: .audioMs)
        elapsedMs = try c.decode(Int64.self, forKey: .elapsedMs)
        fixes = try c.decodeIfPresent(Int.self, forKey: .fixes)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(folder, forKey: .folder)
        try c.encode(tracks, forKey: .tracks)
        try c.encode(segments, forKey: .segments)
        try c.encode(audioMs, forKey: .audioMs)
        try c.encode(elapsedMs, forKey: .elapsedMs)
        try c.encodeIfPresent(fixes, forKey: .fixes)
        try c.encode((realTimeFactor * 1000).rounded() / 1000, forKey: .realTimeFactor)
    }
}

/// Transcribes the audio of one audio file or one whole session.
///
/// This type is the `AudioTranscribing` seam. The app and the CLI use it.
public struct OnDeviceTranscriber: AudioTranscribing {
    public var recognizer: any SpeechRecognizing
    public var extractor: any AudioExtracting
    public var builder: SegmentBuilder
    /// BCP 47 locale. Nil means the system locale.
    public var locale: String?
    public var progress: ProgressHandler?
    /// Delete the raw audio sidecars once the transcript is saved.
    public var releaseRawAudio: Bool
    /// The dictionary whose known misheard forms are put right after recognition.
    /// What the recognizer wrote stays in the transcript, so each fix can be undone.
    public var dictionary: DictionaryStore?

    public init(recognizer: any SpeechRecognizing, extractor: any AudioExtracting,
                builder: SegmentBuilder = SegmentBuilder(), locale: String? = nil,
                progress: ProgressHandler? = nil, releaseRawAudio: Bool = true, dictionary: DictionaryStore? = nil) {
        self.dictionary = dictionary
        self.releaseRawAudio = releaseRawAudio
        self.recognizer = recognizer
        self.extractor = extractor
        self.builder = builder
        self.locale = locale
        self.progress = progress
    }

    // MARK: AudioTranscribing

    /// Transcribes the first audio track of `audioFile`.
    public func transcribe(audioFile: URL, speaker: Speaker,
                           recordingStartedAt: UTCStamp) async throws -> [TranscriptSegment] {
        try await transcribe(media: audioFile, audioTrackIndex: 1, speaker: speaker,
                             recordingStartedAt: recordingStartedAt).segments
    }

    /// Transcribes one audio track of a media file.
    public func transcribe(media: URL, audioTrackIndex: Int, speaker: Speaker,
                           recordingStartedAt: UTCStamp,
                           workName: String? = nil) async throws -> (segments: [TranscriptSegment], audio: ExtractedAudio, unsure: Set<String>) {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("annotate-speech-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let audio = try await extractor.extract(from: media, audioTrackIndex: audioTrackIndex,
                                                to: work.appendingPathComponent(workName ?? "track\(audioTrackIndex).caf"))
        if audio.isSilent { return ([], audio, []) }
        let phrases: [RecognizedPhrase]
        let regions = SpeechRegions.find(envelope: audio.envelope, frameMs: audio.envelopeFrameMs)
        if SpeechRegions.worthSplitting(regions, durationSeconds: Double(audio.durationMs) / 1000) {
            // Read only the parts with sound, so a short sentence after
            // minutes of silence is not lost.
            var all: [RecognizedPhrase] = []
            for (n, region) in regions.enumerated() {
                let part = try extractor.slice(audio.url, from: region.lowerBound, to: region.upperBound,
                                               output: work.appendingPathComponent("part\(n).caf"))
                let found = try await recognizer.recognize(audioFile: part, locale: locale, progress: progress)
                all += SpeechRegions.shift(found, by: region.lowerBound)
            }
            phrases = all
        } else {
            phrases = try await recognizer.recognize(audioFile: audio.url, locale: locale, progress: progress)
        }
        let segments = builder.segments(from: phrases, speaker: speaker, recordingStartedAt: recordingStartedAt,
                                        trackOffsetMs: audio.startOffsetMs, envelope: audio.envelope,
                                        envelopeFrameMs: audio.envelopeFrameMs)
        return (segments, audio, Self.unsureWords(phrases))
    }

    /// The words that the recognizer gave a low confidence, lowercase.
    static func unsureWords(_ phrases: [RecognizedPhrase]) -> Set<String> {
        var out = Set<String>()
        for token in phrases.lazy.flatMap(\.tokens) {
            guard let c = token.confidence, c < DictionaryLearner.unsureBelow else { continue }
            let word = token.text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
            if word.contains(where: \.isLetter) { out.insert(word) }
        }
        return out
    }

    // MARK: Sessions

    /// The replace pass of the dictionary: misheard forms become their term. Each fix can be undone.
    /// Nil without a dictionary.
    public func corrected(_ segments: [TranscriptSegment]) -> TranscriptFixer.Result? {
        dictionary.map { TranscriptFixer.apply($0.load(), to: segments, isKnownWord: { EnglishWords.contains($0) }, now: .now()) }
    }

    /// The lines of a joined recording get the time at which they were
    /// said: the file has no gaps, the day had them. Other recordings are
    /// returned as they are.
    static func placed(_ segments: [TranscriptSegment], in recording: Recording) -> [TranscriptSegment] {
        guard recording.parts != nil else { return segments }
        return segments.map { s in
            var s = s
            let length = s.endedAt.milliseconds(since: s.startedAt)
            s.startedAt = recording.stamp(atOffsetMs: s.offsetMs)
            s.endedAt = s.startedAt.advanced(byMilliseconds: length)
            return s
        }
    }

    /// Transcribes every recording of a session, merges the tracks, and
    /// writes `transcript.json`, `transcript.md`, `session.json` and `SESSION.md`.
    @discardableResult
    public func transcribeSession(folder: URL) async throws -> TranscriptionReport {
        let started = Date()
        let manifest = try SessionStore.load(folder: folder)
        let recordings = manifest.recordings.filter {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.file).path)
        }
        guard !recordings.isEmpty else { throw TranscriptionError.noRecording(folder.path) }

        var mine: [TranscriptSegment] = []
        var theirs: [TranscriptSegment] = []
        var tracks: [TranscriptionReport.Track] = []
        var unsure = Set<String>()
        for recording in recordings {
            let media = folder.appendingPathComponent(recording.file)
            for choice in TrackPlan.choices(for: recording) {
                for (n, track) in choice.tracks.enumerated() {
                    // The original audio of the source, when the recorder kept it,
                    // is better than the compressed track in the MP4.
                    let raw = RawAudio.url(folder: folder, recording: recording, source: track.source)
                    let useRaw = FileManager.default.fileExists(atPath: raw.path)
                    let result = try await transcribe(media: useRaw ? raw : media,
                                                      audioTrackIndex: useRaw ? 1 : track.index,
                                                      speaker: choice.speaker, recordingStartedAt: recording.startedAt,
                                                      workName: useRaw ? "raw-\(track.source.rawValue).caf" : nil)
                    tracks.append(.init(recording: recording.file, index: track.index, source: track.source.rawValue,
                                        input: useRaw ? "\(RawAudio.folderName)/\(raw.lastPathComponent)" : recording.file,
                                        speaker: choice.speaker, audioMs: result.audio.durationMs,
                                        startOffsetMs: result.audio.startOffsetMs,
                                        peak: (result.audio.peak * 1000).rounded() / 1000,
                                        segments: result.segments.count, skippedAsSilent: result.audio.isSilent))
                    // A silent track falls back to the next one of the same side.
                    if result.audio.isSilent, n < choice.tracks.count - 1 { continue }
                    unsure.formUnion(result.unsure)
                    let lines = Self.placed(result.segments, in: recording)
                    if choice.speaker == .me { mine += lines } else { theirs += lines }
                    break
                }
            }
        }

        var merged = TranscriptMerger.merge(microphone: mine, system: theirs)
        let fixed = corrected(merged)
        merged = fixed?.segments ?? merged
        let fixes = fixed?.fixes ?? 0
        if let dictionary, let used = fixed?.used, !used.isEmpty {
            let now = UTCStamp.now()
            _ = try? dictionary.update { d in for (term, times) in used { d.markUsed(term, times: times, now: now) } }
        }
        try SessionStore.attachTranscript(merged, folder: folder)
        if let dictionary, !unsure.isEmpty {
            let people = (manifest.meeting?.participants ?? []).filter { $0.isSelf != true }.compactMap(\.name)
            _ = try? DictionaryLearner.learnFromSpeech(lines: merged.map { $0.originalText ?? $0.text }, unsure: unsure,
                                                       session: manifest.id, people: people, demo: manifest.demo == true,
                                                       in: dictionary, isKnownWord: { EnglishWords.contains($0) })
        }
        if releaseRawAudio { RawAudio.release(folder: folder, recordings: recordings) }
        let audioMs = tracks.map(\.audioMs).reduce(0, +)
        var report = TranscriptionReport(folder: folder.path, tracks: tracks, segments: merged.count, audioMs: audioMs,
                                         elapsedMs: Int64(Date().timeIntervalSince(started) * 1000))
        report.fixes = fixes
        return report
    }
}
