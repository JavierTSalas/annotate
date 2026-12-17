import AnnotateCore
import AVFoundation
import XCTest
@testable import AnnotateCapture

final class RemuxerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-remux-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func record(seconds: Double) async throws -> URL {
        var settings = RecordingSettings()
        settings.fragmentIntervalSeconds = 0.5
        settings.optimizeAfterStop = false
        let folder: URL = root
        let recorder = ScreenRecorder(source: SyntheticCaptureSource(), settings: settings) { _ in
            folder.appendingPathComponent("recording_remux.mp4")
        }
        try await recorder.start()
        try await Task.sleep(for: .seconds(seconds))
        return try await recorder.stop().file
    }

    func testRemuxedFileIsFastStartWithSameTracks() async throws {
        let url = try await record(seconds: 2)
        let boxesBefore = try Remuxer.topLevelBoxes(url)
        print("boxes before remux: \(boxesBefore.prefix(12)) ... \(boxesBefore.count) boxes")
        if !boxesBefore.contains("moof") {
            print("note: the recorder output has no 'moof' box before the remux")
        }
        let before = try await MediaInspector.inspect(url)
        let framesBefore = try await MediaInspector.decodeVideo(url)

        try await Remuxer.optimizeForPlayback(url)

        let boxesAfter = try Remuxer.topLevelBoxes(url)
        print("boxes after remux: \(boxesAfter)")
        XCTAssertTrue(try Remuxer.isFastStart(url), "\(boxesAfter)")
        XCTAssertFalse(boxesAfter.contains("moof"))

        let after = try await MediaInspector.inspect(url)
        print("before: \(before)\nafter: \(after)")
        XCTAssertTrue(after.playable)
        XCTAssertEqual(after.tracks.count, before.tracks.count)
        XCTAssertEqual(after.tracks.map(\.mediaType), before.tracks.map(\.mediaType))
        XCTAssertEqual(after.tracks.map(\.codec), before.tracks.map(\.codec))
        XCTAssertEqual(after.audioTracks.map(\.sampleRate), before.audioTracks.map(\.sampleRate))
        XCTAssertEqual(after.audioTracks.map(\.channels), before.audioTracks.map(\.channels))
        let videoBefore = try XCTUnwrap(before.videoTracks.first?.durationSeconds)
        let videoAfter = try XCTUnwrap(after.videoTracks.first?.durationSeconds)
        XCTAssertEqual(videoAfter, videoBefore, accuracy: 0.1)
        XCTAssertEqual(after.videoTracks.first?.width, before.videoTracks.first?.width)
        XCTAssertEqual(after.videoTracks.first?.height, before.videoTracks.first?.height)

        let framesAfter = try await MediaInspector.decodeVideo(url)
        XCTAssertEqual(framesAfter, framesBefore)
        XCTAssertEqual(try hiddenFiles(), [], "the temporary file must be gone")
    }

    func testFastStartFileStaysFastStart() async throws {
        let url = try await record(seconds: 1)
        try await Remuxer.optimizeForPlayback(url)
        let frames = try await MediaInspector.decodeVideo(url)
        try await Remuxer.optimizeForPlayback(url)
        XCTAssertTrue(try Remuxer.isFastStart(url))
        let again = try await MediaInspector.decodeVideo(url)
        XCTAssertEqual(again, frames)
    }

    func testCorruptFileThrowsAndStaysUnchanged() async throws {
        let url = root.appendingPathComponent("recording_corrupt.mp4")
        let bytes = Data((0..<100).map { _ in UInt8.random(in: 0...255) })
        try bytes.write(to: url)
        do {
            try await Remuxer.optimizeForPlayback(url)
            XCTFail("a corrupt file must throw")
        } catch {
            print("corrupt file: \(error)")
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try hiddenFiles(), [], "the temporary file must be gone")
    }

    func testBoxHeaders() throws {
        func box(_ type: String, _ payload: Int) -> Data {
            var d = Data()
            let size = UInt32(8 + payload)
            d.append(contentsOf: [24, 16, 8, 0].map { UInt8((size >> $0) & 0xFF) })
            d.append(contentsOf: Array(type.utf8))
            d.append(Data(count: payload))
            return d
        }
        func largeBox(_ type: String, _ payload: Int) -> Data {
            var d = Data([0, 0, 0, 1])
            d.append(contentsOf: Array(type.utf8))
            let size = UInt64(16 + payload)
            d.append(contentsOf: [56, 48, 40, 32, 24, 16, 8, 0].map { UInt8((size >> UInt64($0)) & 0xFF) })
            d.append(Data(count: payload))
            return d
        }
        let fast = root.appendingPathComponent("fast.mp4")
        try (box("ftyp", 16) + box("moov", 40) + largeBox("mdat", 100)).write(to: fast)
        XCTAssertEqual(try Remuxer.topLevelBoxes(fast), ["ftyp", "moov", "mdat"])
        XCTAssertTrue(try Remuxer.isFastStart(fast))

        let slow = root.appendingPathComponent("slow.mp4")
        try (box("ftyp", 16) + largeBox("mdat", 100) + box("moov", 40)).write(to: slow)
        XCTAssertFalse(try Remuxer.isFastStart(slow))

        let fragmented = root.appendingPathComponent("fragmented.mp4")
        try (box("ftyp", 16) + box("moov", 40) + box("moof", 20) + box("mdat", 50)).write(to: fragmented)
        XCTAssertFalse(try Remuxer.isFastStart(fragmented))
    }

    private func hiddenFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".") }
    }
}
