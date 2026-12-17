#if os(macOS)
import AnnotateCore
import AnnotateSpeech
import ArgumentParser
import Foundation

let transcribeSubcommands: [ParsableCommand.Type] = [Transcribe.self]

struct Transcribe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Transcribe a session on this Mac with Apple SpeechAnalyzer.",
        discussion: """
        Reads each audio track of each recording. The microphone is "me". \
        Other tracks are "others". Writes transcript.json and transcript.md, \
        and adds the words around each moment to session.json and SESSION.md. \
        No audio leaves the Mac. The first run downloads the speech model.

        Examples:
          annotate transcribe "~/Movies/Annotate/2026-12-17T04-48-59Z weekly-sync"
          annotate transcribe --audio talk.m4a --started-at 2026-12-17T04:49:00.120Z
          annotate transcribe --list-locales
        """
    )

    @Argument(help: "The session folder.") var session: String?
    @Option(help: "Transcribe one audio or video file instead of a session. Prints the lines.") var audio: String?
    @Option(help: "With --audio: the audio track to read, from 1.") var track = 1
    @Option(help: "With --audio: me or others.") var speaker = "others"
    @Option(help: "With --audio: the UTC time of the start of the file. Default: now.") var startedAt: String?
    @Option(help: "BCP 47 locale, for example en-US. Default: the setting transcriptLocale, then the system locale.")
    var locale: String?
    @Flag(help: "List the supported and the installed locales.") var listLocales = false
    @Flag(help: "Download the speech model for the locale, then exit.") var prepare = false
    @Flag(help: "With --audio: print the raw recognizer results with word times, as JSON. For diagnosis.")
    var phrases = false
    @Flag(help: "Print JSON.") var json = false
    @Flag(help: "Print no progress.") var quiet = false

    func validate() throws {
        let modes = [session != nil, audio != nil, listLocales, prepare].filter { $0 }.count
        if modes != 1 {
            throw ValidationError("Give one of: SESSION, --audio FILE, --list-locales, --prepare.")
        }
        if track < 1 { throw ValidationError("--track starts at 1.") }
        if Speaker(rawValue: speaker) == nil { throw ValidationError("--speaker is me or others.") }
    }

    func run() async throws {
        guard AppleSpeechRecognizer.isAvailable else { throw TranscriptionError.transcriberUnavailable }
        let localeID = locale ?? (try? AnnotateSettings.load())?.transcriptLocale

        if listLocales {
            let supported = await AppleSpeechRecognizer.supportedLocales()
            let installed = await AppleSpeechRecognizer.installedLocales()
            if json { return try printJSON(["supported": supported, "installed": installed]) }
            print("Installed: \(installed.joined(separator: ", "))")
            print("Supported: \(supported.joined(separator: ", "))")
            return
        }

        let progress = Self.progressPrinter(enabled: !quiet && !json)
        if prepare {
            let downloaded = try await AppleSpeechRecognizer.prepareModel(for: localeID, progress: progress)
            Self.endProgressLine(enabled: !quiet && !json)
            print(downloaded ? "Speech model installed." : "Speech model is already installed.")
            return
        }

        let transcriber = OnDeviceTranscriber(recognizer: AppleSpeechRecognizer(), extractor: AVAudioExtractor(),
                                              locale: localeID, progress: progress)
        if let audio, phrases {
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-phrases-\(UUID().uuidString).caf")
            defer { try? FileManager.default.removeItem(at: work) }
            let extracted = try await AVAudioExtractor().extract(from: folderURL(audio), audioTrackIndex: track, to: work)
            let result = try await AppleSpeechRecognizer().recognize(audioFile: extracted.url, locale: localeID,
                                                                     progress: progress)
            Self.endProgressLine(enabled: !quiet && !json)
            return try printJSON(result)
        }

        if let audio {
            var start = UTCStamp.now()
            if let startedAt {
                guard let parsed = UTCStamp(startedAt) else { throw ValidationError("Not a UTC time: \(startedAt)") }
                start = parsed
            }
            let clock = ContinuousClock.now
            let result = try await transcriber.transcribe(media: folderURL(audio), audioTrackIndex: track,
                                                          speaker: Speaker(rawValue: speaker) ?? .others,
                                                          recordingStartedAt: start)
            Self.endProgressLine(enabled: !quiet && !json)
            if json { return try printJSON(result.segments) }
            print(SessionMarkdown.renderTranscript(result.segments), terminator: "")
            if result.audio.isSilent { print("The track is silent.") }
            print(String(format: "%d lines, %.1f s of audio in %.1f s", result.segments.count,
                         Double(result.audio.durationMs) / 1000, Self.seconds(since: clock)))
            return
        }

        if let session {
            let folder = folderURL(session)
            RawAudio.pruneExpired(sessionsRoot: folder.deletingLastPathComponent())
            let report = try await transcriber.transcribeSession(folder: folder)
            Self.endProgressLine(enabled: !quiet && !json)
            if json { return try printJSON(report) }
            for t in report.tracks {
                let state = t.skippedAsSilent ? "silent, skipped" : "\(t.segments) lines"
                print(String(format: "Track %d (%@, %@): %@. Starts at %.2f s, %.1f s long, peak %.3f",
                             t.index, t.source, t.speaker.rawValue, state,
                             Double(t.startOffsetMs) / 1000, Double(t.audioMs) / 1000, t.peak))
            }
            print(String(format: "Transcript: %d lines, %.1f min of audio in %.1f s (%.3fx real time)",
                         report.segments, Double(report.audioMs) / 60_000, Double(report.elapsedMs) / 1000,
                         report.realTimeFactor))
        }
    }

    static func seconds(since start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    /// One status line on stderr, rewritten in place.
    static func progressPrinter(enabled: Bool) -> ProgressHandler? {
        guard enabled else { return nil }
        return { event in
            let line: String
            switch event {
            case let .downloadingModel(locale, fraction):
                line = String(format: "Downloading the speech model for %@: %3.0f%%", locale, fraction * 100)
            case let .transcribing(fraction):
                line = String(format: "Transcribing: %3.0f%%", fraction * 100)
            }
            FileHandle.standardError.write(Data("\r\u{1B}[K\(line)".utf8))
        }
    }

    static func endProgressLine(enabled: Bool) {
        if enabled { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }
    }
}
#else
import ArgumentParser

let transcribeSubcommands: [ParsableCommand.Type] = []
#endif
