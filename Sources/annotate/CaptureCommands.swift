import AnnotateCore
import ArgumentParser
import Foundation

#if canImport(AnnotateCapture)
import AnnotateCapture
import CoreGraphics

/// Subcommands that need the capture layer. Empty on Linux and Windows.
var captureSubcommands: [ParsableCommand.Type] { [Capture.self, Doctor.self, RecordCommand.self] }

/// Starts or stops the running app's recording over the control socket.
struct RecordCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "record",
        abstract: "Start or stop the running app's recording. Default: status.")
    @Argument(help: "start, stop or status.") var action: String = "status"
    @OptionGroup var control: ControlOptions
    @Flag(help: "Print JSON.") var json = false

    func run() throws {
        guard ["start", "stop", "status"].contains(action) else {
            throw ValidationError("The action must be start, stop or status.")
        }
        let s = try control.status(after: ControlRequest(cmd: .record, value: action))
        if json { return try printJSON(s) }
        print("recording \(s.recording ? "on" : "off"), session \(s.session ?? "none"), \(s.moments) moments")
    }
}

/// Lets the recorder queue call the session store. The CLI touches the store
/// only before `start` returns and after `stop` returns, so access never overlaps.
private final class StoreBox: @unchecked Sendable {
    let store: SessionStore
    init(_ store: SessionStore) { self.store = store }
}

private func eprint(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

struct Capture: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Record the screen with system audio and microphone. Take a screenshot. Inspect a recording.",
        subcommands: [Record.self, Screenshot.self, Inspect.self, ExtractAudio.self, Recover.self, Combine.self, Polish.self]
    )

    /// Repairs and closes sessions that a crash left open. The app does this at launch.
    struct Recover: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Repair the recording of a session that a crash cut off, and close the session.")
        @Argument(help: "A session folder. Default: every open session in the sessions folder.") var folder: String?
        @Option(help: "The sessions folder. Default: ~/Movies/Annotate.") var root: String?
        @Flag(help: "Print JSON.") var json = false

        struct Output: Encodable {
            var session: String
            var recordings: [String: [String]]
            var durationMs: Int64?
        }

        func run() async throws {
            var reports: [CrashSalvage.Report] = []
            if let folder {
                guard let open = CrashRecovery.openSession(folder: folderURL(folder)) else {
                    print("\(folder) is not open: it has a session_ended event.")
                    return
                }
                reports = [try await CrashSalvage.recover(open)]
            } else {
                reports = await CrashSalvage.recover(root: root.map(folderURL) ?? defaultRoot())
            }
            let rows = reports.map { r in
                Output(session: r.folder.lastPathComponent, recordings: r.recordings.mapValues(\.steps),
                       durationMs: r.manifest.endedAt.map { $0.milliseconds(since: r.manifest.startedAt) })
            }
            if json { return try printJSON(rows) }
            if rows.isEmpty { print("No open sessions.") }
            for row in rows {
                print("\(row.session): closed, \((row.durationMs ?? 0) / 1000) s")
                for (file, steps) in row.recordings.sorted(by: { $0.key < $1.key }) {
                    print("  \(file): \(steps.joined(separator: ", "))")
                }
            }
        }
    }

    /// Cleans up the audio of finished recordings. The app does this after each recording.
    struct Polish: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Clean up the audio of a session's recordings: rumble, steady noise, level, loudness.",
            discussion: """
            Keeps every sample in place: the length and all transcript times stay the same. \
            Video is copied as it is. Reads the lossless sidecars in raw/ when they are there, \
            else the AAC tracks. A recording with a .polish.json beside it is skipped unless --force.

            Examples:
              annotate capture polish "~/Movies/Annotate/2026-12-19T20-56-52Z" --backup ~/Movies/"Annotate Backups"
              annotate capture polish --all --backup ~/Movies/"Annotate Backups"
            """)
        @Argument(help: "A session folder.") var folder: String?
        @Flag(help: "Every finished session in the sessions folder.") var all = false
        @Option(help: "The sessions folder. Default: ~/Movies/Annotate.") var root: String?
        @Option(help: "Copy each original here first, in a folder per session.") var backup: String?
        @Flag(help: "Polish again a recording that was polished.") var force = false
        @Flag(help: "Print JSON.") var json = false

        func validate() throws {
            if (folder != nil) == all { throw ValidationError("Give a session folder or --all.") }
        }

        func run() async throws {
            let folders: [URL]
            if let folder {
                folders = [folderURL(folder)]
            } else {
                let base = root.map(folderURL) ?? defaultRoot()
                folders = ((try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? [])
                    .filter { (try? SessionStore.load(folder: $0)) != nil }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
            }
            var rows: [SessionPolish.Result] = []
            for folder in folders {
                if CrashRecovery.openSession(folder: folder) != nil {
                    if !json { print("\(folder.lastPathComponent): skipped, the session is open") }
                    continue
                }
                let result = await SessionPolish.polish(folder: folder, backupRoot: backup.map(folderURL), force: force)
                rows.append(result)
                if json { continue }
                for r in result.recordings {
                    if let report = r.report {
                        let voice = report.tracks.first { $0.source == "microphone" } ?? report.tracks.first
                        let level = voice.flatMap { t in t.lufsBefore.map { "\($0) -> \(t.lufsAfter ?? 0) LUFS" } } ?? "silent"
                        print("\(folder.lastPathComponent)/\(r.file): polished from \(report.input), \(report.durationAfterMs) ms, voice \(level), \(report.elapsedMs / 1000) s")
                    } else {
                        print("\(folder.lastPathComponent)/\(r.file): \(r.skipped ?? r.error ?? "")")
                    }
                }
            }
            if json { try printJSON(rows) }
        }
    }

    /// Combines finished sessions into one that plays with no gap.
    struct Combine: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Combine finished sessions into one. The recordings join with no gap; moments and the transcript keep their times.",
            discussion: """
            The sources move to the Trash once the combined session is whole, so they can be put back. \
            Copies in Google Drive stay. The recordings are copied with no re-encode when they can share one track.
            """)
        @Argument(help: "Two or more session folders.") var folders: [String]
        @Option(help: "Move the sources into this folder instead of the Trash.") var putAwayIn: String?
        @Flag(help: "Check and print the plan. Change nothing.") var dryRun = false
        @Flag(help: "Print JSON.") var json = false

        struct Output: Encodable {
            var session: String
            var path: String
            var sources: [String]
            var recordingParts: Int
            var moments: Int
            var transcriptLines: Int?
            var needsTranscript: Bool
            var copied: Bool
        }

        func run() async throws {
            let urls = folders.map(folderURL)
            if dryRun {
                let plan = try SessionCombiner.plan(urls)
                print("Would combine \(plan.sources.count) sessions into \(plan.folderName):")
                for s in plan.sources { print("  \(s.manifest.id): \(s.manifest.recordings.count) recordings, \(s.manifest.moments.count) moments") }
                print("Recordings to join: \(plan.media.count)")
                return
            }
            let root = urls[0].deletingLastPathComponent()
            let away = putAwayIn.map(folderURL)
            if let away { try FileManager.default.createDirectory(at: away, withIntermediateDirectories: true) }
            let out = try await SessionCombine.run(urls, root: root) { folder in
                if let away {
                    let to = away.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
                    try FileManager.default.moveItem(at: folder, to: to)
                    return to
                }
                var moved: NSURL?
                try FileManager.default.trashItem(at: folder, resultingItemURL: &moved)
                return (moved as URL?) ?? folder
            }
            let lines = (try? SessionStore.loadTranscript(folder: out.folder))?.count
            let row = Output(session: out.manifest.id, path: out.folder.path, sources: out.putAway.map { $0.original.lastPathComponent },
                             recordingParts: out.manifest.recordings.first?.parts?.count ?? 0, moments: out.manifest.moments.count,
                             transcriptLines: lines, needsTranscript: out.needsTranscript, copied: out.copied)
            if json { return try printJSON(row) }
            print("Combined \(row.sources.count) sessions into \(row.session): \(row.recordingParts) parts, \(row.moments) moments, "
                  + "\(lines ?? 0) transcript lines.")
            if out.needsTranscript { print("A source had no transcript. Run: annotate transcribe \"\(out.folder.path)\"") }
            if !out.copied { print("The recordings were encoded again: they could not share one track as they were.") }
            for m in out.putAway { print("  \(m.original.lastPathComponent) -> \(m.now.path)") }
        }
    }

    struct SourceOptions: ParsableArguments {
        @Flag(help: "Use a synthetic source. It needs no screen and no permission.") var synthetic = false
        @Option(help: "The display to record, from `annotate doctor`. Default: the main display.") var display: UInt32?
        @Option(name: .customLong("exclude-window"), help: "A window id to leave out of the video. Repeat for more.")
        var excludeWindow: [UInt32] = []
        @Option(help: "Microphone device id, from `annotate doctor`. Default: the system default.") var microphoneId: String?

        func makeSource() -> CaptureSource {
            if synthetic { return SyntheticCaptureSource() }
            return ScreenCaptureSource(displayID: display, excludedWindowIDs: excludeWindow,
                                       microphoneDeviceID: microphoneId)
        }
    }

    struct Record: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Record a session: video, then audio tracks mix (1), system (2), microphone (3), and with --meeting-audio the meeting app (4).",
            discussion: "Ctrl-C stops early and keeps the recording. Check the result with `annotate sessions verify`.")

        @Option(help: "Seconds to record.") var seconds: Double = 10
        @Option(help: "The folder to create the session in. Default: ~/Movies/Annotate") var out: String?
        @Option(help: "Session title.") var title: String?
        @OptionGroup var source: SourceOptions
        @Flag(help: "Do not record system audio. Track 2 holds silence.") var noSystemAudio = false
        @Flag(help: "Do not record the microphone. Track 3 holds silence.") var noMicrophone = false
        @Flag(help: "Also write track 4: the meeting app alone, without other Mac sounds.") var meetingAudio = false
        @Option(name: .customLong("meeting-app"),
                help: "Bundle id prefix of a meeting app for track 4. Repeat for more. Default: browsers, Zoom, Teams.")
        var meetingApp: [String] = []
        @Flag(help: "Keep the fragmented file. Do not rewrite it for browser playback.") var noOptimize = false
        @Flag(help: "Do not keep lossless source audio in raw/ for the transcript.") var noRawAudio = false
        @Flag(help: "Keep lossless source audio in raw/ even when transcription is off.") var rawAudio = false
        @Option(help: "Seconds between full video frames.") var keyframeSeconds: Double = 10
        @Flag(help: "No B-frames (larger files).") var noReorder = false
        @Flag(help: "System audio from ScreenCaptureKit, not the Core Audio tap (for comparison).")
        var sckSystemAudio = false
        @Option(help: "Video codec: hevc or h264. Default: hevc, then h264.") var codec: String?
        @Option(help: "Seconds between fragments. A killed recording keeps all but the last fragment.")
        var fragmentSeconds: Double = 1
        @Option(help: "Long edge of the video, in pixels. Default: from settings (2560).") var maxLongEdge: Int?
        @Flag(help: "Print JSON.") var json = false

        struct Output: Encodable {
            var session: String
            var recording: ScreenRecorder.Result
            /// "tap", "screencapturekit" or "none" for the real screen.
            var systemAudioSource: String?
        }

        func run() async throws {
            let user = (try? AnnotateSettings.load()) ?? AnnotateSettings()
            var settings = RecordingSettings(user)
            if noSystemAudio { settings.systemAudio = false }
            if noMicrophone { settings.microphone = false }
            if meetingAudio { settings.meetingAudio = true }
            if !meetingApp.isEmpty { settings.meetingApps = meetingApp }
            if noOptimize { settings.optimizeAfterStop = false }
            settings.fragmentIntervalSeconds = fragmentSeconds
            if rawAudio { settings.keepRawAudio = true }
            if noRawAudio { settings.keepRawAudio = false }
            settings.keyFrameIntervalSeconds = max(0.5, keyframeSeconds)
            if noReorder { settings.allowFrameReordering = false }
            if sckSystemAudio { settings.systemAudioTap = false }
            if let maxLongEdge { settings.maxLongEdge = maxLongEdge }
            if let codec {
                guard let c = VideoCodec(rawValue: codec) else { throw ValidationError("Codec must be hevc or h264") }
                settings.codecs = [c]
            }

            let root = out.map(folderURL) ?? user.sessionsRootURL
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let box = StoreBox(try SessionStore(root: root, anchor: MonotonicClock.anchor(), title: title))
            let captureSource = source.makeSource()
            let recorder = ScreenRecorder(source: captureSource, settings: settings) { started in
                try box.store.recordingStarted(
                    atMonotonicMs: started.hostMs, widthPx: started.size.width, heightPx: started.size.height,
                    codec: started.codec.manifestName, audioTracks: started.audioTracks)
            }

            let t0 = MonotonicClock.nowMs()
            try await recorder.start()
            eprint("Recording \(box.store.folder.path) (first frame after \(MonotonicClock.nowMs() - t0) ms). Ctrl-C stops.")
            if let screen = recorder.source as? ScreenCaptureSource, settings.meetingAudio {
                let apps = screen.meetingAppsCaptured
                eprint(apps.isEmpty ? "Meeting track: no meeting app is running. Track 4 holds silence."
                                    : "Meeting track: \(apps.joined(separator: ", "))")
            }
            await waitForStop(seconds: seconds)

            let result = try await recorder.stop()
            try box.store.finish(atMonotonicMs: result.endedHostMs)
            let via = (captureSource as? ScreenCaptureSource)?.systemAudioSource
            if json { return try printJSON(Output(session: box.store.folder.path, recording: result, systemAudioSource: via)) }
            if let via { eprint("System audio via \(via)") }
            for warning in result.warnings { eprint("warning: \(warning)") }
            print(box.store.folder.path)
            eprint(summary(result))
        }

        private func summary(_ r: ScreenRecorder.Result) -> String {
            let mb = Double(r.bytes) / 1_048_576
            let perHour = r.durationMs > 0 ? mb * 3_600_000 / Double(r.durationMs) / 1024 : 0
            var lines = [
                "\(r.file.lastPathComponent): \(r.size.width)x\(r.size.height) \(r.codec.rawValue), "
                    + "\(String(format: "%.1f", Double(r.durationMs) / 1000)) s, \(r.videoFrames) frames "
                    + "(\(r.droppedVideoFrames) dropped), \(String(format: "%.1f", mb)) MB "
                    + "(\(String(format: "%.2f", perHour)) GiB per hour)",
            ]
            for a in r.audio {
                lines.append("  audio \(a.index) \(a.source): \(a.frames) frames, input rates \(a.inputSampleRates), "
                    + "gaps \(a.gaps), max drift \(String(format: "%.1f", a.maxDriftMs)) ms, dropped \(a.dropped)"
                    + (a.silenceFilled ? ", silence" : ""))
            }
            return lines.joined(separator: "\n")
        }
    }

    struct Screenshot: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Write one PNG of the display now.")
        @Option(help: "The PNG file. Default: ./screenshot_<UTC>.png") var out: String?
        @Option(help: "Long edge of the image, in pixels.") var maxLongEdge: Int = 2560
        @OptionGroup var source: SourceOptions

        func run() async throws {
            let t0 = MonotonicClock.nowMs()
            let provider = CaptureFrameProvider(source: source.makeSource(), maxLongEdge: maxLongEdge)
            let png = try await provider.currentFramePNG()
            let elapsed = MonotonicClock.nowMs() - t0
            let url = out.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                ?? URL(fileURLWithPath: "screenshot_\(UTCStamp.now().fileName).png")
            try png.write(to: url, options: .atomic)
            let size = ImageEncoding.pngSize(png)
            print(url.path)
            eprint("\(size?.width ?? 0)x\(size?.height ?? 0), \(png.count / 1024) KB, \(elapsed) ms")
        }
    }

    struct Inspect: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Read a recording as a player does. Exit code 1 when it does not meet the expectations.")
        @Argument(help: "The recording file.") var file: String
        @Option(help: "Expected number of audio tracks.") var audioTracks: Int?
        @Option(help: "Minimum video duration in seconds.") var minSeconds: Double?
        @Flag(help: "Decode every video frame.") var decode = false
        @Flag(help: "Print JSON.") var json = false

        func run() async throws {
            let url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
            let report = try await MediaInspector.inspect(url)
            var problems: [String] = []
            if !report.playable { problems.append("not playable") }
            if report.videoTracks.isEmpty { problems.append("no video track") }
            if let audioTracks, report.audioTracks.count != audioTracks {
                problems.append("\(report.audioTracks.count) audio tracks, expected \(audioTracks)")
            }
            let videoSeconds = report.videoTracks.first?.durationSeconds ?? 0
            if let minSeconds, videoSeconds < minSeconds {
                problems.append("video is \(String(format: "%.2f", videoSeconds)) s, expected at least \(minSeconds) s")
            }
            var decoded: Int?
            if decode { decoded = try await MediaInspector.decodeVideo(url) }

            if json {
                struct Output: Encodable { var report: MediaInspector.Report; var decodedFrames: Int?; var problems: [String] }
                try printJSON(Output(report: report, decodedFrames: decoded, problems: problems))
            } else {
                print("\(url.lastPathComponent): \(report.bytes / 1024) KB, \(String(format: "%.2f", report.durationSeconds)) s, playable: \(report.playable)")
                for t in report.tracks {
                    var line = "  track \(t.id) \(t.mediaType) \(t.codec) \(String(format: "%.2f", t.durationSeconds)) s"
                    if let w = t.width, let h = t.height { line += " \(w)x\(h)" }
                    if let fps = t.frameRate { line += " \(String(format: "%.1f", fps)) fps" }
                    if let rate = t.sampleRate { line += " \(Int(rate)) Hz" }
                    if let ch = t.channels { line += " \(ch) ch" }
                    print(line)
                }
                if let decoded { print("  decoded \(decoded) video frames") }
                problems.forEach { print("error: \($0)") }
            }
            if !problems.isEmpty { throw ExitCode(1) }
        }
    }
}

extension Capture {
    struct ExtractAudio: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Copy audio tracks of a session's recordings to .m4a files, with no re-encode.",
            discussion: "Track 1 is the mix. Track 2 is system audio (others). Track 3 is the microphone (me). Track 4, when present, is the meeting app (others). Sample 0 is frame 0 of the video.")
        @Argument(help: "The session folder.") var session: String
        @Option(help: "Only this audio track number.") var track: Int?
        @Option(help: "The folder for the files. Default: the session folder.") var out: String?

        func run() async throws {
            let folder = folderURL(session)
            let manifest = try SessionStore.load(folder: folder)
            let destination = out.map(folderURL) ?? folder
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            for recording in manifest.recordings {
                let stem = (recording.file as NSString).deletingPathExtension
                for t in recording.audioTracks where track == nil || t.index == track {
                    let file = destination.appendingPathComponent("\(stem).track\(t.index)-\(t.source.rawValue).m4a")
                    try await AudioTrackExtractor.extract(from: folder.appendingPathComponent(recording.file),
                                                          index: t.index, to: file)
                    print(file.path)
                }
            }
        }
    }
}

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check permissions, displays, audio inputs and encoders. Exit code 1 on problems.")
    @Flag(help: "Print JSON.") var json = false

    func run() throws {
        let r = CaptureDoctor.report()
        if json {
            try printJSON(r)
        } else {
            print("macOS \(r.macosVersion)")
            print("Screen Recording: \(r.screenRecording)")
            print("Microphone: \(r.microphone)")
            for d in r.displays {
                print("Display \(d.id)\(d.main ? " (main)" : ""): \(d.widthPx)x\(d.heightPx), records at \(d.recordingSize.width)x\(d.recordingSize.height)")
            }
            for a in r.audioInputs {
                print("Microphone \(a.name)\(a.isDefault ? " (default)" : "")\(a.bluetooth ? " bluetooth" : ""): \(a.id)")
            }
            for e in r.encoders { print("Encoder \(e.codec): \(e.name)\(e.hardware ? " (hardware)" : "")") }
            print("Recording codec: \(r.recordingCodec ?? "none")")
            r.problems.forEach { print("problem: \($0)") }
            if r.ok { print("OK") }
        }
        if !r.ok { throw ExitCode(1) }
    }
}

/// Returns after `seconds`, or at the first Ctrl-C.
private func waitForStop(seconds: Double) async {
    signal(SIGINT, SIG_IGN)
    let signals = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    let (stream, continuation) = AsyncStream<Void>.makeStream()
    signals.setEventHandler { continuation.yield() }
    signals.resume()
    let timer = Task {
        try? await Task.sleep(for: .milliseconds(Int64(seconds * 1000)))
        continuation.yield()
    }
    for await _ in stream { break }
    timer.cancel()
    signals.cancel()
    signal(SIGINT, SIG_DFL)
}

#else

/// Subcommands that need the capture layer. Empty on Linux and Windows.
var captureSubcommands: [ParsableCommand.Type] { [] }

#endif
