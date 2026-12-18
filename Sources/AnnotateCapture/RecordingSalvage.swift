import AnnotateCore
import AVFoundation
import CoreMedia
import Foundation

/// Repairs the file of a recording that a crash cut off.
///
/// A crash leaves the fragmented MP4 with an open last `mdat` (size 0 or
/// cut), or, before the first fragment, with no `moov` at all. Players
/// refuse such a file. The repair, in order:
///
/// 1. Cut the file after its last whole fragment.
/// 2. Copy every sample to a regular MP4 with the index first (`Remuxer`).
///    No re-encode.
/// 3. If no video survives, build an audio file from the lossless sidecars
///    in `raw/`, which the recorder writes during the meeting.
///
/// The original file is never deleted. When the repair replaces it, the
/// original moves to `raw/<name>.crashed.mp4`, which goes with the other raw
/// files after 7 days.
public enum RecordingSalvage {
    public struct Outcome: Sendable, Equatable {
        /// The file to keep in the session. It differs from the input when
        /// only audio was saved.
        public var file: URL
        /// Length of `file`. Nil when nothing plays.
        public var durationMs: Int64?
        /// What was done, for the log.
        public var steps: [String]
    }

    /// Repairs `url` in place. Never throws: a step that fails is logged in
    /// `steps`, and the next one runs.
    public static func repair(_ url: URL) async -> Outcome {
        var steps: [String] = []
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        var temps: [URL] = []
        defer { for t in temps { try? fm.removeItem(at: t) } }

        if fm.fileExists(atPath: url.path) {
            // 1. Cut after the last whole fragment.
            var candidate = url
            do {
                if let keep = try wholeFragmentsEnd(url) {
                    let cut = folder.appendingPathComponent(".\(stem).salvage-\(UUID().uuidString).mp4")
                    temps.append(cut)
                    try copyPrefix(of: url, bytes: keep, to: cut)
                    candidate = cut
                    steps.append("cut to \(keep) bytes")
                }
            } catch {
                steps.append("cut failed: \(error)")
            }

            // 2. Rewrite as a regular MP4.
            let remuxed = folder.appendingPathComponent(".\(stem).remux-\(UUID().uuidString).mp4")
            temps.append(remuxed)
            do {
                try await Remuxer.remux(from: candidate, to: remuxed)
                if let ms = await playableVideoMs(remuxed) {
                    try keepBackup(of: url)
                    try fm.moveItem(at: remuxed, to: url)
                    steps.append("remuxed, \(ms) ms of video")
                    return Outcome(file: url, durationMs: ms, steps: steps)
                }
                steps.append("remux gave no video")
            } catch {
                steps.append("remux failed: \(error)")
            }

            // The cut file may play as it is.
            if candidate != url, let ms = await playableVideoMs(candidate) {
                do {
                    try keepBackup(of: url)
                    try fm.moveItem(at: candidate, to: url)
                    steps.append("kept the cut file, \(ms) ms of video")
                    return Outcome(file: url, durationMs: ms, steps: steps)
                } catch {
                    steps.append("cannot keep the cut file: \(error)")
                }
            } else if candidate == url, let ms = await playableVideoMs(url) {
                steps.append("plays as it is, \(ms) ms of video")
                return Outcome(file: url, durationMs: ms, steps: steps)
            }
        } else {
            steps.append("no video file")
        }

        // 3. Audio from the raw sidecars.
        let audio = folder.appendingPathComponent("\(stem).m4a")
        do {
            if let ms = try await audioFromRaw(recording: url, to: audio) {
                steps.append("audio from raw sidecars, \(ms) ms")
                return Outcome(file: audio, durationMs: ms, steps: steps)
            }
            steps.append("no raw audio")
        } catch {
            steps.append("raw audio failed: \(error)")
        }
        return Outcome(file: url, durationMs: nil, steps: steps)
    }

    // MARK: - Boxes

    /// The byte count to keep so that the file ends after a whole fragment,
    /// or nil when the file already ends there.
    ///
    /// AVAssetWriter writes each fragment as its `mdat` and then its index
    /// box: `ftyp mdat moov [mdat moof]... wide mdat(size 0)`. The last box
    /// is an open `mdat` that a crash leaves with size 0, or cut short. So
    /// the file is kept up to the end of the last whole `moov` or `moof`.
    /// Throws when no `moov` box is whole: the file has no index at all.
    static func wholeFragmentsEnd(_ url: URL) throws -> UInt64? {
        let boxes = try Remuxer.boxLayout(url)
        let fileSize = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let whole = boxes.filter { $0.end <= fileSize }
        guard whole.contains(where: { $0.type == "moov" }) else {
            throw CaptureError.writer("\(url.lastPathComponent) has no whole moov box")
        }
        let keep = whole.last(where: { $0.type == "moov" || $0.type == "moof" })?.end ?? fileSize
        return keep < fileSize ? keep : nil
    }

    private static func copyPrefix(of source: URL, bytes: UInt64, to destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CaptureError.writer("cannot create \(destination.lastPathComponent)")
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var left = bytes
        while left > 0 {
            let chunk = Int(min(left, 4 << 20))
            guard let data = try input.read(upToCount: chunk), !data.isEmpty else { break }
            try output.write(contentsOf: data)
            left -= UInt64(data.count)
        }
        try output.synchronize()
    }

    /// Moves the original to `raw/<name>.crashed.mp4`.
    private static func keepBackup(of url: URL) throws {
        let raw = url.deletingLastPathComponent().appendingPathComponent(RawAudioFiles.folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        let backup = raw.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent).crashed.mp4")
        try? FileManager.default.removeItem(at: backup)
        try FileManager.default.moveItem(at: url, to: backup)
    }

    // MARK: - Checks

    /// The video length in ms when the file has a video track that decodes.
    static func playableVideoMs(_ url: URL) async -> Int64? {
        guard let media = try? await MediaInspector.inspect(url),
              let video = media.videoTracks.first, video.durationSeconds > 0,
              let frames = try? await MediaInspector.decodeVideo(url), frames > 0 else { return nil }
        let seconds = max(media.durationSeconds, video.durationSeconds)
        return Int64((seconds * 1000).rounded())
    }

    // MARK: - Audio fallback

    /// Mixes the raw sidecars of a recording into one AAC file. Returns its
    /// length, or nil when there are no sidecars.
    static func audioFromRaw(recording: URL, to destination: URL) async throws -> Int64? {
        let sources: [AudioTrack.Source] = [.system, .microphone, .meeting]
        let files = sources.map { RawAudioFiles.url(recording: recording, source: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !files.isEmpty else { return nil }

        let composition = AVMutableComposition()
        var longest = CMTime.zero
        for file in files {
            let asset = AVURLAsset(url: file)
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let range = try await track.load(.timeRange)
            guard range.duration.isNumeric, range.duration > .zero,
                  let out = composition.addMutableTrack(withMediaType: .audio,
                                                        preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            try out.insertTimeRange(range, of: track, at: .zero)
            if range.duration > longest { longest = range.duration }
        }
        guard longest > .zero else { return nil }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw CaptureError.writer("no AAC export")
        }
        try? FileManager.default.removeItem(at: destination)
        try await export.export(to: destination, as: .m4a)
        let duration = try await AVURLAsset(url: destination).load(.duration)
        return duration.isNumeric ? Int64((duration.seconds * 1000).rounded()) : nil
    }
}

/// Closes every session that a crash left open in a sessions folder.
public enum CrashSalvage {
    public struct Report: Sendable, Equatable {
        public var folder: URL
        /// File name before repair, and what the repair did.
        public var recordings: [String: RecordingSalvage.Outcome]
        public var manifest: SessionManifest
    }

    /// Repairs the recordings of each open session and closes the session.
    /// Call it at launch, before a new recording can start, or pass the open
    /// session in `excluding`.
    public static func recover(root: URL, excluding: Set<URL> = [], quietFor seconds: TimeInterval = 60) async -> [Report] {
        var reports: [Report] = []
        for open in CrashRecovery.openSessions(root: root, excluding: excluding, quietFor: seconds) {
            if let report = try? await recover(open) { reports.append(report) }
        }
        return reports
    }

    /// Repairs and closes one open session.
    public static func recover(_ open: CrashRecovery.OpenSession) async throws -> Report {
        var outcomes: [String: RecordingSalvage.Outcome] = [:]
        var measured: [String: CrashRecovery.Measured] = [:]
        for recording in open.openRecordings {
            let outcome = await RecordingSalvage.repair(open.folder.appendingPathComponent(recording.file))
            outcomes[recording.file] = outcome
            measured[recording.file] = CrashRecovery.Measured(file: outcome.file.lastPathComponent,
                                                              durationMs: outcome.durationMs)
        }
        let manifest = try CrashRecovery.close(open, measured: measured)
        return Report(folder: open.folder, recordings: outcomes, manifest: manifest)
    }
}
