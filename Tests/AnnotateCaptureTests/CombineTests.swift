import AnnotateCore
import AVFoundation
import XCTest
@testable import AnnotateCapture

/// Combines real recordings of the synthetic source.
final class CombineTests: XCTestCase {
    private var root: URL!
    private var away: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-combine-\(UUID().uuidString)")
        away = root.appendingPathComponent("put-away", isDirectory: true)
        try FileManager.default.createDirectory(at: away, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private final class Box: @unchecked Sendable {
        let store: SessionStore
        init(_ store: SessionStore) { self.store = store }
    }

    /// Records one finished session of about `seconds`.
    private func record(_ title: String, seconds: Double, settings: RecordingSettings = .init()) async throws -> URL {
        let sessions = root.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let box = Box(try SessionStore(root: sessions, anchor: MonotonicClock.anchor(), title: title))
        let recorder = ScreenRecorder(source: SyntheticCaptureSource(), settings: settings) { started in
            try box.store.recordingStarted(atMonotonicMs: started.hostMs, widthPx: started.size.width,
                                           heightPx: started.size.height, codec: started.codec.manifestName,
                                           audioTracks: started.audioTracks)
        }
        try await recorder.start()
        try await Task.sleep(for: .seconds(seconds))
        let result = try await recorder.stop()
        try box.store.finish(atMonotonicMs: result.endedHostMs)
        return box.store.folder
    }

    private func putAway(_ folder: URL) throws -> URL {
        let to = away.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: to)
        return to
    }

    func testTwoRecordingsPlayAsOne() async throws {
        var meeting = RecordingSettings()
        meeting.meetingAudio = true
        let a = try await record("First half", seconds: 2)
        let b = try await record("Second half", seconds: 2, settings: meeting)
        let lengths = try [a, b].map { try XCTUnwrap(SessionStore.load(folder: $0).recordings.first?.durationMs) }

        let out = try await SessionCombine.run([b, a], root: a.deletingLastPathComponent(), putAway: putAway)
        print("combine: copied \(out.copied), \(out.manifest.recordings.first?.parts ?? [])")
        XCTAssertEqual(out.putAway.map(\.original.lastPathComponent), [a, b].map(\.lastPathComponent))
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.path), "the sources are put away")
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.putAway[0].now.path))
        XCTAssertEqual(out.folder.lastPathComponent, a.lastPathComponent, "the combined session takes the oldest name")
        XCTAssertTrue(out.needsTranscript, "no source had a transcript")

        let report = SessionVerifier.verify(folder: out.folder)
        XCTAssertTrue(report.isValid, "\(report.issues)")
        let recording = try XCTUnwrap(out.manifest.recordings.first)
        XCTAssertEqual(out.manifest.recordings.count, 1)
        XCTAssertEqual(recording.parts?.count, 2)
        XCTAssertEqual(recording.audioTracks.map(\.source), [.mix, .system, .microphone, .meeting])

        let media = try await MediaInspector.inspect(out.folder.appendingPathComponent(recording.file))
        XCTAssertTrue(media.playable)
        XCTAssertEqual(media.videoTracks.count, 1)
        XCTAssertEqual(media.audioTracks.count, 4)
        // No gap: the file is as long as the two recordings.
        XCTAssertEqual(media.durationSeconds, Double(lengths.reduce(0, +)) / 1000, accuracy: 0.5)
        XCTAssertEqual(Double(try XCTUnwrap(recording.durationMs)) / 1000, media.durationSeconds, accuracy: 0.1)
        XCTAssertTrue(try Remuxer.isFastStart(out.folder.appendingPathComponent(recording.file)))
        // A picture plays across the seam.
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: out.folder.appendingPathComponent(recording.file)))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let seam = Double(try XCTUnwrap(recording.parts?[1].offsetMs)) / 1000
        _ = try await generator.image(at: CMTime(seconds: seam + 0.3, preferredTimescale: 600))
    }

    func testAnAudioOnlyPartLeavesThePictureEmpty() async throws {
        let a = try await record("With video", seconds: 2)
        let b = try await record("Audio only", seconds: 2)
        // Keep only the audio of the second recording, as a crash salvage does.
        var m = try SessionStore.load(folder: b)
        let mp4 = b.appendingPathComponent(m.recordings[0].file)
        let m4a = mp4.deletingPathExtension().appendingPathExtension("m4a")
        let export = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: mp4), presetName: AVAssetExportPresetAppleM4A))
        try await export.export(to: m4a, as: .m4a)
        try FileManager.default.removeItem(at: mp4)
        m.recordings[0].file = m4a.lastPathComponent
        m.recordings[0].audioTracks = [AudioTrack(index: 1, source: .mix)]
        try AnnotateJSON.encoder().encode(m).write(to: b.appendingPathComponent(SessionStore.manifestName))

        let out = try await SessionCombine.run([a, b], root: a.deletingLastPathComponent(), putAway: putAway)
        let recording = try XCTUnwrap(out.manifest.recordings.first)
        let media = try await MediaInspector.inspect(out.folder.appendingPathComponent(recording.file))
        XCTAssertTrue(media.playable)
        XCTAssertEqual(media.videoTracks.count, 1)
        XCTAssertEqual(recording.audioTracks.map(\.source), [.mix, .system, .microphone])
        XCTAssertEqual(Double(try XCTUnwrap(recording.durationMs)) / 1000, media.durationSeconds, accuracy: 0.1)
    }

    func testAFailedJoinChangesNothing() async throws {
        let a = try await record("Good", seconds: 1)
        let b = try await record("Broken", seconds: 1)
        let file = try SessionStore.load(folder: b).recordings[0].file
        try Data("not a video".utf8).write(to: b.appendingPathComponent(file))

        do {
            _ = try await SessionCombine.run([a, b], root: a.deletingLastPathComponent(), putAway: putAway)
            XCTFail("the join must fail")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
        let left = try FileManager.default.contentsOfDirectory(atPath: a.deletingLastPathComponent().path)
        XCTAssertFalse(left.contains { $0.hasPrefix(SessionCombine.workPrefix) }, "\(left)")
    }
}
