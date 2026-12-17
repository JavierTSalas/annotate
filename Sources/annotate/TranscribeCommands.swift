#if os(macOS)
import AnnotateCore
import AnnotateSpeech
import ArgumentParser
import Foundation

let transcribeSubcommands: [ParsableCommand.Type] = [Transcribe.self]

struct Transcribe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Transcribe a session on this Mac.",
        discussion: """
        Reads each audio track of each recording. The microphone is "me". \
        Other tracks are "others". Writes transcript.json and transcript.md, \
        and adds the words around each moment to session.json and SESSION.md. \
        No audio leaves the Mac. Parakeet Ultra does the work when its model is \
        here (632 MB, once, from huggingface.co/FluidInference). Without it, Apple's \
        recognizer does. Only --prepare --engine parakeet downloads that model.

        Examples:
          annotate transcribe "~/Movies/Annotate/2026-12-17T04-48-59Z weekly-sync"
          annotate transcribe --audio talk.m4a --started-at 2026-12-17T04:49:00.120Z
          annotate transcribe --prepare --engine parakeet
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
    @Option(help: "parakeet or apple. Default: the setting speech_engine.") var engine: String?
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
        if let engine, AnnotateSettings.SpeechEngine(rawValue: engine) == nil { throw ValidationError("--engine is parakeet or apple.") }
    }

    func run() async throws {
        let settings = try? AnnotateSettings.load()
        let localeID = locale ?? settings?.transcriptLocale
        let asked = engine.flatMap(AnnotateSettings.SpeechEngine.init(rawValue:))

        if prepare, asked == .parakeet { return try await prepareParakeet() }
        // A person who asks for Parakeet by name gets an error without its model, not another engine.
        if asked == .parakeet, !listLocales, !ParakeetModel().isInstalled() { throw TranscriptionError.modelMissing(ParakeetModel.name) }
        let dictionary = DictionaryStore()
        let wanted = asked ?? settings?.speechEngine ?? .parakeet
        let tellFallback: @Sendable (any Error) -> Void = { error in
            FileHandle.standardError.write(Data("\(ParakeetModel.name) did not run, so Apple's recognizer did: \(error.localizedDescription)\n".utf8))
        }
        let choice = SpeechEngines.choose(wanted, locale: localeID, dictionary: dictionary.load(),
                                          onFallback: asked == .parakeet ? nil : tellFallback)
        guard choice.engine == .parakeet || AppleSpeechRecognizer.isAvailable else { throw TranscriptionError.transcriberUnavailable }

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

        let transcriber = OnDeviceTranscriber(recognizer: choice.recognizer, extractor: AVAudioExtractor(),
                                              locale: localeID, progress: progress, dictionary: dictionary)
        if let audio, phrases {
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-phrases-\(UUID().uuidString).caf")
            defer { try? FileManager.default.removeItem(at: work) }
            let extracted = try await AVAudioExtractor().extract(from: folderURL(audio), audioTrackIndex: track, to: work)
            let result = try await choice.recognizer.recognize(audioFile: extracted.url, locale: localeID, progress: progress)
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
            let lines = transcriber.corrected(result.segments)?.segments ?? result.segments
            if json { return try printJSON(lines) }
            print(SessionMarkdown.renderTranscript(lines), terminator: "")
            if result.audio.isSilent { print("The track is silent.") }
            print(String(format: "%d lines, %.1f s of audio in %.1f s", lines.count,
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

    private func prepareParakeet() async throws {
        let model = ParakeetModel()
        if model.isInstalled() { return print("\(ParakeetModel.name) is already on this Mac: \(model.folder.path)") }
        let show = !quiet && !json
        print("Downloading \(ParakeetModel.name), \(model.downloadBytes / 1_000_000) MB, from \(ParakeetModel.source).")
        let clock = ContinuousClock.now
        try await model.download { p in
            guard show else { return }
            let line = p.phase == .preparing ? "Getting it ready for the Neural Engine" : String(format: "%3.0f%%", p.fraction * 100)
            FileHandle.standardError.write(Data("\r\u{1B}[K\(line)".utf8))
        }
        Self.endProgressLine(enabled: show)
        print(String(format: "Ready in %.0f s. %.0f MB in %@", Self.seconds(since: clock), Double(model.bytesOnDisk()) / 1_000_000, model.folder.path))
        print(ParakeetModel.credit)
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
